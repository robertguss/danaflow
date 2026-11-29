## Dual-mode authentication guard: zero-login on local loopback (`127.0.0.1`), mandatory
## `Arvo.Auth` session + constant-time `DANAFLOW_API_TOKEN` Bearer verification when bound to
## `0.0.0.0` (Render production) or `DANAFLOW_AUTH=required`.
module Auth.Guard
expose OperatorPrincipal(..),
GuardError(..),
auth_required?,
secure_cookies?,
app_secret_key,
validate_startup_security,
ensure_seeded_admin,
session_cfg,
authenticate_session,
authorize_request,
authorize_action

use Api
use Arvo.ApiTokens
use Arvo.Modb.Sessions
use Arvo.Session
use Auth.Oidc
use Auth.Rbac
use Crypto
use Store.ControlPlane
use Store.Schema{db_path, sessions_db_path}

struct OperatorPrincipal
  id: Text
  email: Text
  display_name: Text
  role: Text
  mode: Text
  scopes: List(Text)
  token_id: Option(Text)
  session: Option(Session.Session)
end

enum GuardError
  AuthUnauthenticated
  AuthForbidden(reason: Text)
  AuthMisconfigured(reason: Text)
end

fn is_loopback_bind?(bind_host: Text) : Bool
  b = bind_host.trim.ascii_lowercase
  b.empty? or b == "127.0.0.1" or b == "localhost" or b == "::1" or b == "[::1]"
end

## Returns `true` when `DANAFLOW_AUTH=required` or server binds outside loopback.
fn auth_required?(env: Env) : Bool
  flag = (env.get("DANAFLOW_AUTH") or "").trim.ascii_lowercase
  return true if flag == "required" or flag == "1" or flag == "true" or flag == "on"
  return false if flag == "off" or flag == "0" or flag == "false"
  bind_host = env.get("MO_SERVE_BIND") or (env.get("DANAFLOW_BIND") or "127.0.0.1")
  not is_loopback_bind?(bind_host)
end

fn secure_cookies?(env: Env) : Bool
  (env.get("ARVO_INSECURE_COOKIES") or "0") != "1"
end

fn session_cfg(env: Env) : Session.SessionConfig
  Session.SessionConfig(
    cookie_name: "danaflow_session",
    ttl_seconds: 1209600,
    secure?: secure_cookies?(env)
  )
end

fn app_secret_key(env: Env) : Result(Bytes, GuardError)
  raw = (env.get("ARVO_SECRET_KEY") or "").trim
  return Error(AuthMisconfigured(reason: "ARVO_SECRET_KEY is required when auth is enabled")) if raw.empty?
  case Bytes.from_hex(raw)
    Some(k) if k.size == 32: Ok(k)
    Some(_) | None:
      # Render `generateValue: true` generates URL-safe high-entropy secrets (~32-44 chars, non-hex).
      # Derive a fixed 32-byte key via SHA-256 whenever >= 32 bytes are provided; reject shorter keys.
      if raw.byte_count >= 32
        Ok(Crypto.sha256(raw.bytes))
      else
        Error(
          AuthMisconfigured(
            reason: "ARVO_SECRET_KEY must be 64 hex chars or a secret of at least 32 characters"
          )
        )
      end
  end
end

## Fails closed on startup if non-loopback/Render auth is active without strong key & credentials.
fn validate_startup_security(env: Env) : Result(Bool, Text)
  req = auth_required?(env)
  return Ok(false) if not req
  _k = try app_secret_key(env).map_error(
    fn(e)
      case e
        AuthMisconfigured(reason: r): r
        AuthUnauthenticated | AuthForbidden(reason: _): "auth error"
      end
    end
  )
  pw = (env.get("DANAFLOW_ADMIN_PASSWORD") or "").trim
  tok = (env.get("DANAFLOW_API_TOKEN") or "").trim
  if pw.empty? and tok.empty? and not Oidc.oidc_configured?(env)
    return Error(
      "refusing to start authenticated / non-loopback DanaFlow without DANAFLOW_ADMIN_PASSWORD, DANAFLOW_API_TOKEN, or DANAFLOW_OIDC_*"
    )
  end
  Ok(true)
end

## Seeds the Render/production admin user into MoDB when `DANAFLOW_ADMIN_PASSWORD` is present.
fn ensure_seeded_admin(files: Files, env: Env, clock: Clock, rng: SecureRandom) : Result(Bool, Text)
  pw = (env.get("DANAFLOW_ADMIN_PASSWORD") or "").trim
  return Ok(false) if pw.empty?
  email = (env.get("DANAFLOW_ADMIN_EMAIL") or "admin@danaflow.local").trim
  salt = rng.bytes(16)
  phash = try Crypto.hash_password(pw, salt).map_error(fn(e) "password hash failed: #{e}" end)
  _u = try ControlPlane.ensure_admin_user(files, db_path(env), clock, email, "DanaFlow Admin", phash)
    .map_error(fn(e) Schema.store_err_text(e) end)
  Ok(true)
end

fn loopback_principal() : OperatorPrincipal
  OperatorPrincipal(
    id: "local",
    email: "local@127.0.0.1",
    display_name: "Local Operator",
    role: "admin",
    mode: "loopback",
    scopes: ["*"],
    token_id: None,
    session: None
  )
end

## Loads an active MoDB session cookie strictly read-only.
fn authenticate_session(
  req: Api.Request,
  rf: ReadFiles,
  clock: Clock,
  env: Env
) : Result(OperatorPrincipal, GuardError)
  return Ok(loopback_principal()) if not auth_required?(env)

  key = try app_secret_key(env)
  sp = sessions_db_path(env)
  maybe_sess = try Sessions.load_read_only(req, rf, sp, clock, key, session_cfg(env)).map_error(
    fn(e) AuthMisconfigured(reason: "session error: #{e}") end
  )
  sess = try maybe_sess.or_fail(AuthUnauthenticated)
  dbp = db_path(env)
  user_opt = try ControlPlane.find_user_by_id(rf, dbp, sess.member_id).map_error(
    fn(e) AuthMisconfigured(reason: Schema.store_err_text(e)) end
  )
  u = try user_opt.or_fail(AuthUnauthenticated)
  active? = try ControlPlane.check_user_active(rf, dbp, u.id).map_error(
    fn(e) AuthMisconfigured(reason: Schema.store_err_text(e)) end
  )
  return Error(AuthForbidden(reason: "user account '#{u.email}' is disabled")) if not active?
  norm_role = Rbac.normalize_role(u.role)
  Ok(
    OperatorPrincipal(
      id: u.id,
      email: u.email,
      display_name: u.display_name,
      role: norm_role,
      mode: "session",
      scopes: Rbac.default_scopes_for_role(norm_role),
      token_id: None,
      session: Some(sess)
    )
  )
end

fn authorize_bearer_token(
  tok: Text,
  rf: ReadFiles,
  clock: Clock,
  env: Env
) : Result(OperatorPrincipal, GuardError)
  clean_tok = tok.trim
  expected_tok = (env.get("DANAFLOW_API_TOKEN") or "").trim
  if not expected_tok.empty? and Crypto.constant_time_eq?(clean_tok.bytes, expected_tok.bytes)
    return Ok(
      OperatorPrincipal(
        id: "api_token",
        email: "token@danaflow.api",
        display_name: "API Token",
        role: "admin",
        mode: "bearer",
        scopes: ["*"],
        token_id: None,
        session: None
      )
    )
  end

  parsed = case ApiTokens.parse_raw_token(clean_tok)
    Some(p): p
    None: return Error(AuthUnauthenticated)
  end
  dbp = db_path(env)
  rec_opt = try ControlPlane.find_api_token_by_id(rf, dbp, parsed.token_id).map_error(
    fn(e) AuthMisconfigured(reason: Schema.store_err_text(e)) end
  )
  rec = try rec_opt.or_fail(AuthUnauthenticated)
  return Error(AuthUnauthenticated) if not ApiTokens.verify_token(rec, parsed, clock.now)

  tok_role = ControlPlane.token_role(rec)
  user_opt = try ControlPlane.find_user_by_id(rf, dbp, rec.user_id).map_error(
    fn(e) AuthMisconfigured(reason: Schema.store_err_text(e)) end
  )
  (email, dname, eff_role) = case user_opt
    Some(u):
      active? = try ControlPlane.check_user_active(rf, dbp, u.id).map_error(
        fn(e) AuthMisconfigured(reason: Schema.store_err_text(e)) end
      )
      return Error(AuthForbidden(reason: "token owner '#{u.email}' is disabled")) if not active?
      u_role = Rbac.normalize_role(u.role)
      capped = if Rbac.role_level(u_role) < Rbac.role_level(tok_role): u_role else: tok_role
      (u.email, "#{u.display_name} (#{rec.name})", capped)
    None: ("#{rec.user_id}@token.danaflow", rec.name, tok_role)
  end
  Ok(
    OperatorPrincipal(
      id: rec.user_id,
      email: email,
      display_name: dname,
      role: eff_role,
      mode: "token",
      scopes: rec.scopes,
      token_id: Some(rec.id),
      session: None
    )
  )
end

## Authorizes HTTP API and MCP callers via loopback bypass, env/MoDB Bearer token, or session.
fn authorize_request(
  req: Api.Request,
  rf: ReadFiles,
  clock: Clock,
  env: Env
) : Result(OperatorPrincipal, GuardError)
  return Ok(loopback_principal()) if not auth_required?(env)
  case req.bearer_token
    Some(tok): authorize_bearer_token(tok, rf, clock, env)
    None: authenticate_session(req, rf, clock, env)
  end
end

## Authorizes a request and enforces minimum RBAC role and scoped permission.
fn authorize_action(
  req: Api.Request,
  rf: ReadFiles,
  clock: Clock,
  env: Env,
  min_role: Text,
  required_scope: Text
) : Result(OperatorPrincipal, GuardError)
  p = try authorize_request(req, rf, clock, env)
  if not Rbac.role_at_least?(p.role, min_role)
    return Error(
      AuthForbidden(reason: "action requires role '#{min_role}' or higher (principal is '#{p.role}')")
    )
  end
  if not Rbac.principal_has_scope?(p.scopes, required_scope)
    return Error(
      AuthForbidden(reason: "principal lacks required scope '#{required_scope}'")
    )
  end
  Ok(p)
end

test "Auth.Guard allows local loopback and enforces token/session on non-loopback"
  local_env = Env.of({"MO_SERVE_BIND": "127.0.0.1"})
  assert not auth_required?(local_env)
  assert validate_startup_security(local_env) == Ok(false)

  render_bad = Env.of({"MO_SERVE_BIND": "0.0.0.0"})
  assert auth_required?(render_bad)
  assert validate_startup_security(render_bad) is Error(_)

  key_hex = "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"
  render_ok = Env.of({
    "MO_SERVE_BIND": "0.0.0.0",
    "ARVO_SECRET_KEY": key_hex,
    "DANAFLOW_API_TOKEN": "tok_prod_secret"
  })
  assert validate_startup_security(render_ok) == Ok(true)
  files = Files.in_memory({})
  ok_res = authorize_request(Api.get("/api/assets").with_bearer("tok_prod_secret"), files.read_only, Clock.fixed(Time.parse("2026-11-28T20:00:00Z") or stop "t"), render_ok)
  assert ok_res is Ok(_)
  bad_res = authorize_request(Api.get("/api/assets").with_bearer("wrong"), files.read_only, Clock.fixed(Time.parse("2026-11-28T20:00:00Z") or stop "t"), render_ok)
  assert bad_res is Error(AuthUnauthenticated)

  # Render-style high-entropy base64/alphanumeric generated secret (>= 32 chars) is accepted cleanly
  render_gen_env = Env.of({
    "MO_SERVE_BIND": "0.0.0.0",
    "ARVO_SECRET_KEY": "rNd_92KlmPqR7xYz48AbCdEfGhIjKlMnOpQrStUvWxYz",
    "DANAFLOW_ADMIN_PASSWORD": "render-admin-password-123"
  })
  assert validate_startup_security(render_gen_env) == Ok(true)
  assert app_secret_key(render_gen_env) is Ok(_)

  short_env = Env.of({"ARVO_SECRET_KEY": "short-key"})
  assert app_secret_key(short_env) is Error(AuthMisconfigured(reason: _))

  # OIDC satisfies startup security check without static password or token
  oidc_env = Env.of({
    "MO_SERVE_BIND": "0.0.0.0",
    "ARVO_SECRET_KEY": key_hex,
    "DANAFLOW_OIDC_PROVIDER": "google",
    "DANAFLOW_OIDC_CLIENT_ID": "cid_1",
    "DANAFLOW_OIDC_CLIENT_SECRET": "csec_1",
    "DANAFLOW_OIDC_REDIRECT_URI": "https://danaflow.example.com/auth/oidc/callback"
  })
  assert validate_startup_security(oidc_env) == Ok(true)

  # Scoped revocable analyst token: passes read/query, denied operator writes (403), fails after revoke (401)
  now = Time.parse("2026-11-28T20:00:00Z") or stop "t"
  clk = Clock.fixed(now)
  rng = SecureRandom.seeded(77)
  tok_files = Files.in_memory({})
  case tok_files.make_folder(".danaflow")
    Ok(_): Unit
    Error(_): stop "mkdir"
  end
  dbp = db_path(render_ok)
  u_an = case ControlPlane.create_user(
    tok_files,
    dbp,
    clk,
    rng,
    "an@acme.io",
    "Ada Analyst",
    "analyst",
    "",
    "local",
    None,
    "admin"
  )
    Ok(u): u
    Error(_): stop "create user"
  end
  issued = case ApiTokens.mint_token(
    rng,
    clk,
    u_an.id,
    None,
    "analyst-ci",
    "df_live",
    ["assets:read", "metrics:query"],
    None,
    Some("role:analyst"),
    None
  )
    Ok(i): i
    Error(_): stop "mint"
  end
  _tv = case ControlPlane.store_api_token(tok_files, dbp, clk, issued.record, "admin")
    Ok(v): v
    Error(_): stop "store tok"
  end
  an_req = Api.get("/api/metrics/query").with_bearer(issued.plaintext_token)
  assert authorize_action(an_req, tok_files.read_only, clk, render_ok, "analyst", "metrics:query") is
    Ok(_)
  assert authorize_action(an_req, tok_files.read_only, clk, render_ok, "analyst", "copilot:use") is
    Error(AuthForbidden(reason: _))
  assert authorize_action(an_req, tok_files.read_only, clk, render_ok, "operator", "runs:write") is
    Error(AuthForbidden(reason: _))

  _rev = case ControlPlane.revoke_api_token(tok_files, dbp, clk, issued.record.id, "admin")
    Ok(r): r
    Error(_): stop "revoke"
  end
  assert authorize_action(an_req, tok_files.read_only, clk, render_ok, "viewer", "assets:read") is
    Error(AuthUnauthenticated)
end
