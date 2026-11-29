## OIDC / SSO integration over `Arvo.Oidc` and `Arvo.Keyring` with JIT user role mapping.
module Auth.Oidc
expose OidcSettings(..),
load_oidc_settings,
oidc_configured?,
provider_display_name,
resolve_jit_role,
start_sso_login,
complete_sso_callback,
clear_state_cookie

use Api
use Arvo.Cookie
use Arvo.Keyring
use Arvo.Oidc
use Auth.Rbac
use Crypto
use Http
use Json

## Environment-configured OIDC/OAuth2 client settings for DanaFlow SSO.
struct OidcSettings
  provider: Text
  client_id: Text
  client_secret: Text
  redirect_uri: Text
  issuer: Option(Text)
  tenant: Text
  domain: Text
  allowed_domains: List(Text)
  default_role: Text
  admin_emails: List(Text)
  secure_cookie?: Bool
end

fn split_csv_lower(raw: Text) : List(Text)
  raw.split(",").map(fn(s) s.trim.ascii_lowercase end).filter(fn(s) not s.empty? end).unique
end

## Loads OIDC settings from `DANAFLOW_OIDC_*` env vars, returning `None` when unconfigured/incomplete.
fn load_oidc_settings(env: Env) : Option(OidcSettings)
  cid = (env.get("DANAFLOW_OIDC_CLIENT_ID") or "").trim
  csec = (env.get("DANAFLOW_OIDC_CLIENT_SECRET") or "").trim
  redir = (env.get("DANAFLOW_OIDC_REDIRECT_URI") or "").trim
  return None if cid.empty? or csec.empty? or redir.empty?

  iss_raw = (env.get("DANAFLOW_OIDC_ISSUER") or "").trim
  iss_opt = if iss_raw.empty?: None else: Some(iss_raw)
  raw_prov = (env.get("DANAFLOW_OIDC_PROVIDER") or "").trim.ascii_lowercase
  prov = if raw_prov.empty?
    if iss_opt is Some(_): "custom" else: "google"
  else
    raw_prov
  end
  if not ["google", "github", "microsoft", "okta", "custom"].contains?(prov)
    return None
  end
  tenant = (env.get("DANAFLOW_OIDC_TENANT") or "common").trim
  domain = (env.get("DANAFLOW_OIDC_DOMAIN") or "").trim
  return None if prov == "okta" and domain.empty?
  return None if prov == "custom" and iss_opt is None

  secure? = not (
    redir.starts_with?("http://127.0.0.1:") or
      redir.starts_with?("http://127.0.0.1/") or
      redir.starts_with?("http://localhost:") or
      redir.starts_with?("http://localhost/")
  )
  def_role = Rbac.normalize_role(env.get("DANAFLOW_OIDC_DEFAULT_ROLE") or "viewer")
  Some(
    OidcSettings(
      provider: prov,
      client_id: cid,
      client_secret: csec,
      redirect_uri: redir,
      issuer: iss_opt,
      tenant: if tenant.empty?: "common" else: tenant,
      domain: domain,
      allowed_domains: split_csv_lower(env.get("DANAFLOW_OIDC_ALLOWED_DOMAINS") or ""),
      default_role: def_role,
      admin_emails: split_csv_lower(env.get("DANAFLOW_OIDC_ADMIN_EMAILS") or ""),
      secure_cookie?: secure?
    )
  )
end

## Returns `true` iff a valid `DANAFLOW_OIDC_*` configuration is active in `env`.
fn oidc_configured?(env: Env) : Bool
  load_oidc_settings(env) is Some(_)
end

## Human-readable provider label shown on the login SSO button.
fn provider_display_name(provider: Text) : Text
  p = provider.trim.ascii_lowercase
  if p == "google"
    "Google"
  else if p == "github"
    "GitHub"
  else if p == "microsoft"
    "Microsoft"
  else if p == "okta"
    "Okta"
  else
    "SSO"
  end
end

## Assigns `"admin"` if `email` matches `DANAFLOW_OIDC_ADMIN_EMAILS`, else `default_role`.
fn resolve_jit_role(settings: OidcSettings, email: Text) : Text
  clean = email.trim.ascii_lowercase
  if settings.admin_emails.contains?(clean)
    "admin"
  else
    settings.default_role
  end
end

fn resolve_oidc_config(st: OidcSettings, net: Network) : Result(Oidc.OidcConfig, Text)
  endpoints = if st.provider == "google"
    Oidc.google_endpoints()
  else if st.provider == "github"
    Oidc.github_oauth_endpoints()
  else if st.provider == "microsoft"
    Oidc.microsoft_endpoints(st.tenant)
  else if st.provider == "okta"
    Oidc.okta_endpoints(st.domain)
  else
    iss = st.issuer or ""
    try Oidc.discover(iss, net).map_error(fn(e) Oidc.to_text(e) end)
  end
  scopes = if st.provider == "github"
    ["openid", "read:user", "user:email"]
  else
    Oidc.default_scopes()
  end
  Ok(
    Oidc.OidcConfig(
      provider_id: st.provider,
      client_id: st.client_id,
      client_secret: st.client_secret,
      redirect_uri: st.redirect_uri,
      scopes: scopes,
      endpoints: endpoints,
      allowed_domains: st.allowed_domains,
      require_verified_email?: true,
      cookie_name: "df_oidc_state",
      state_ttl_seconds: 600,
      secure_cookie?: st.secure_cookie?
    )
  )
end

fn gh_state_aad(cookie_name: Text) : Bytes
  "danaflow-gh-oauth:#{cookie_name}".bytes
end

fn start_github_login(
  cfg: Oidc.OidcConfig,
  kr: Keyring.Keyring,
  rng: SecureRandom,
  clock: Clock,
  return_to: Option(Text)
) : Result(Api.Response, Oidc.OidcError)
  _ = try Oidc.validate_config(cfg)
  state = rng.bytes(32).to_base64url
  nonce = rng.bytes(32).to_base64url
  code_verifier = rng.bytes(32).to_base64url
  now = clock.now
  auth_st = Oidc.AuthState(
    provider_id: cfg.provider_id,
    state: state,
    nonce: nonce,
    code_verifier: code_verifier,
    return_to: Oidc.safe_return_to(return_to),
    issued_at: now,
    expires_at: now + cfg.state_ttl_seconds.seconds
  )
  cookie_val = try Keyring.seal(
    rng,
    kr,
    Json.encode(auth_st).bytes,
    gh_state_aad(cfg.cookie_name)
  ).map_error(fn(_e) Oidc.InvalidKey end)
  auth_req = Http.get(cfg.endpoints.authorization_endpoint).query("response_type", "code").query(
    "client_id",
    cfg.client_id
  ).query("redirect_uri", cfg.redirect_uri).query("scope", "read:user user:email").query(
    "state",
    state
  ).query("code_challenge", Oidc.pkce_challenge_s256(code_verifier)).query(
    "code_challenge_method",
    "S256"
  )
  opts = Cookie.CookieOptions(
    path: "/",
    max_age: Some(cfg.state_ttl_seconds),
    http_only?: true,
    secure?: cfg.secure_cookie?,
    same_site: Cookie.Lax
  )
  Ok(Cookie.set(Api.redirect(auth_req.url), cfg.cookie_name, cookie_val, opts))
end

## Initiates OIDC / OAuth2 authorization code + PKCE redirect with sealed state cookie.
fn start_sso_login(
  env: Env,
  key: Bytes,
  rng: SecureRandom,
  clock: Clock,
  net: Network,
  return_to: Option(Text)
) : Result(Api.Response, Text)
  st = try load_oidc_settings(env).or_fail("OIDC is not configured")
  kr = try Keyring.single("df1", key).map_error(fn(e) Keyring.to_text(e) end)
  cfg = try resolve_oidc_config(st, net)
  if st.provider == "github"
    start_github_login(cfg, kr, rng, clock, return_to).map_error(fn(e) Oidc.to_text(e) end)
  else
    Oidc.start_login_with_keyring(cfg, kr, rng, clock, return_to).map_error(fn(e) Oidc.to_text(e) end)
  end
end

fn complete_github_callback(
  cfg: Oidc.OidcConfig,
  req: Api.Request,
  kr: Keyring.Keyring,
  clock: Clock,
  net: Network
) : Result(Oidc.OidcIdentity, Oidc.OidcError)
  if Api.query_param(req, "error") is Some(err_code)
    return Error(
      Oidc.ProviderError(code: err_code, description: Api.query_param(req, "error_description"))
    )
  end
  raw_cookie = try Cookie.get(req, cfg.cookie_name).or_fail(Oidc.MissingStateCookie)
  opened = try Keyring.open(kr, raw_cookie, gh_state_aad(cfg.cookie_name)).or_fail(
    Oidc.InvalidStateCookie
  )
  auth_st = case Json.decode_strict[Oidc.AuthState](opened.plaintext)
    Ok(s) if s.provider_id == cfg.provider_id: s
    Ok(_) | Error(_): return Error(Oidc.InvalidStateCookie)
  end
  return Error(Oidc.StateExpired) if clock.now >= auth_st.expires_at
  got_state = Api.query_param(req, "state") or ""
  if got_state.empty? or not Crypto.constant_time_eq?(got_state.bytes, auth_st.state.bytes)
    return Error(Oidc.StateMismatch)
  end
  code = Api.query_param(req, "code") or ""
  return Error(Oidc.MissingCode) if code.empty?

  tok_req = Oidc.token_exchange_request(cfg, code, auth_st.code_verifier).header(
    "Accept",
    "application/json"
  )
  tok_res = case tok_req.send(net)
    Ok(r): r
    Error(e): return Error(Oidc.HttpFailed(e))
  end
  if tok_res.status != 200
    return Error(Oidc.UnexpectedStatus(status: tok_res.status, body: tok_res.text or ""))
  end
  tok_doc = case Json.parse(tok_res.text or "")
    Ok(j): j
    Error(_): return Error(Oidc.BadPayload(reason: "GitHub token response is not valid JSON"))
  end
  access_tok = (tok_doc.text_at("access_token") or "").trim
  if access_tok.empty?
    return Error(Oidc.BadPayload(reason: "GitHub token response missing access_token"))
  end

  user_req = Http.get("https://api.github.com/user").header(
    "Authorization",
    "Bearer #{access_tok}"
  ).header("Accept", "application/vnd.github+json").header("User-Agent", "DanaFlow-OAuth")
  user_res = case user_req.send(net)
    Ok(r): r
    Error(e): return Error(Oidc.HttpFailed(e))
  end
  if user_res.status != 200
    return Error(Oidc.UnexpectedStatus(status: user_res.status, body: user_res.text or ""))
  end
  udoc = case Json.parse(user_res.text or "")
    Ok(j): j
    Error(_): return Error(Oidc.BadPayload(reason: "GitHub /user response is not valid JSON"))
  end
  sub = case udoc.int_at("id")
    Some(n): "#{n}"
    None: (udoc.text_at("id") or (udoc.text_at("login") or "")).trim
  end
  if sub.empty?
    return Error(Oidc.BadPayload(reason: "GitHub /user response missing id"))
  end
  email = try Oidc.github_fetch_verified_primary_email(access_tok, net)
  if not Oidc.email_domain_allowed?(email, cfg.allowed_domains)
    return Error(Oidc.EmailDomainNotAllowed(email: email))
  end
  display_name = case udoc.text_at("name")
    Some(n) if not n.trim.empty?: Some(n.trim)
    Some(_) | None: udoc.text_at("login")
  end
  Ok(
    Oidc.OidcIdentity(
      provider_id: cfg.provider_id,
      issuer: cfg.endpoints.issuer,
      subject: sub,
      email: email,
      email_verified?: true,
      name: display_name,
      picture: udoc.text_at("avatar_url"),
      return_to: auth_st.return_to
    )
  )
end

## Completes the OIDC/OAuth2 callback, verifying cryptographic signatures/claims and domain allowlist.
fn complete_sso_callback(
  env: Env,
  req: Api.Request,
  key: Bytes,
  clock: Clock,
  net: Network
) : Result((OidcSettings, Oidc.OidcConfig, Oidc.OidcIdentity), Text)
  st = try load_oidc_settings(env).or_fail("OIDC is not configured")
  kr = try Keyring.single("df1", key).map_error(fn(e) Keyring.to_text(e) end)
  cfg = try resolve_oidc_config(st, net)
  ident = if st.provider == "github"
    try complete_github_callback(cfg, req, kr, clock, net).map_error(fn(e) Oidc.to_text(e) end)
  else
    try Oidc.complete_callback_verified(cfg, req, kr, clock, net).map_error(fn(e) Oidc.to_text(e) end)
  end
  Ok((st, cfg, ident))
end

## Clears the temporary OIDC PKCE/state cookie after callback completion.
fn clear_state_cookie(res: Api.Response, cfg: Oidc.OidcConfig) : Api.Response
  Oidc.clear_state_cookie(res, cfg)
end

test "Auth.Oidc handles Google OIDC PKCE flow and GitHub verified email OAuth flow with fake network"
  now = Time.parse("2026-11-28T20:00:00Z") or stop "time"
  clk = Clock.fixed(now)
  rng_g = SecureRandom.seeded(4242)
  key = "0123456789abcdef0123456789abcdef".bytes

  # 1) Google OIDC flow via UserInfo verification & domain restriction + admin promotion
  env_g = Env.of({
    "DANAFLOW_OIDC_PROVIDER": "google",
    "DANAFLOW_OIDC_CLIENT_ID": "cid_google",
    "DANAFLOW_OIDC_CLIENT_SECRET": "csec_google",
    "DANAFLOW_OIDC_REDIRECT_URI": "http://127.0.0.1:8095/auth/oidc/callback",
    "DANAFLOW_OIDC_ALLOWED_DOMAINS": "acme.io",
    "DANAFLOW_OIDC_DEFAULT_ROLE": "analyst",
    "DANAFLOW_OIDC_ADMIN_EMAILS": "lead@acme.io"
  })
  redir_g = case start_sso_login(env_g, key, rng_g, clk, Network.fake(Http.replies([])), Some("/metrics"))
    Ok(r): r
    Error(_): stop "google start failed"
  end
  assert redir_g.status == 302
  loc_g = redir_g.header("Location") or ""
  assert loc_g.starts_with?("https://accounts.google.com/o/oauth2/v2/auth?")
  cpair_g = (redir_g.header("Set-Cookie") or "").split(";").first or ""
  st_val_g = Api.request("GET", loc_g).query.find(fn(p) p.0 == "state" end).map(fn(p) p.1 end) or
    stop "state g"
  rng_g_copy = SecureRandom.seeded(4242)
  _sg = rng_g_copy.bytes(32)
  _ng = rng_g_copy.bytes(32)
  cv_g = rng_g_copy.bytes(32).to_base64url
  cfg_g = case resolve_oidc_config(load_oidc_settings(env_g) or stop "st", Network.fake(Http.replies([])))
    Ok(c): c
    Error(_): stop "cfg g"
  end
  tok_req_g = Oidc.token_exchange_request(cfg_g, "code_g", cv_g)
  ui_req_g = Oidc.userinfo_request("https://openidconnect.googleapis.com/v1/userinfo", "at_g")
  net_g = Network.fake(
    Http.replies([
      (tok_req_g, Http.reply(200, "{\"access_token\":\"at_g\",\"token_type\":\"Bearer\"}")),
      (ui_req_g, Http.reply(200, "{\"sub\":\"g_101\",\"email\":\"Lead@ACME.IO\",\"email_verified\":true,\"name\":\"Lead Ops\"}"))
    ])
  )
  cb_req_g = Api.get("/auth/oidc/callback?code=code_g&state=#{st_val_g}").with_header(
    "Cookie",
    cpair_g
  )
  (st_g, _cfg2_g, id_g) = case complete_sso_callback(env_g, cb_req_g, key, clk, net_g)
    Ok(res): res
    Error(_): stop "google callback failed"
  end
  assert id_g.email == "lead@acme.io"
  assert id_g.return_to == "/metrics"
  assert resolve_jit_role(st_g, id_g.email) == "admin"
  assert resolve_jit_role(st_g, "member@acme.io") == "analyst"

  # 2) GitHub OAuth flow via /user + /user/emails
  env_gh = Env.of({
    "DANAFLOW_OIDC_PROVIDER": "github",
    "DANAFLOW_OIDC_CLIENT_ID": "cid_gh",
    "DANAFLOW_OIDC_CLIENT_SECRET": "csec_gh",
    "DANAFLOW_OIDC_REDIRECT_URI": "http://127.0.0.1:8095/auth/oidc/callback",
    "DANAFLOW_OIDC_ALLOWED_DOMAINS": "acme.io"
  })
  rng_gh = SecureRandom.seeded(9191)
  redir_gh = case start_sso_login(env_gh, key, rng_gh, clk, Network.fake(Http.replies([])), Some("/"))
    Ok(r): r
    Error(_): stop "gh start failed"
  end
  cpair_gh = (redir_gh.header("Set-Cookie") or "").split(";").first or ""
  loc_gh = redir_gh.header("Location") or ""
  st_val_gh = Api.request("GET", loc_gh).query.find(fn(p) p.0 == "state" end).map(fn(p) p.1 end) or
    stop "state gh"
  rng_gh_copy = SecureRandom.seeded(9191)
  _sgh = rng_gh_copy.bytes(32)
  _ngh = rng_gh_copy.bytes(32)
  cv_gh = rng_gh_copy.bytes(32).to_base64url
  cfg_gh = case resolve_oidc_config(load_oidc_settings(env_gh) or stop "st gh", Network.fake(Http.replies([])))
    Ok(c): c
    Error(_): stop "cfg gh"
  end
  tok_req_gh = Oidc.token_exchange_request(cfg_gh, "code_gh", cv_gh).header(
    "Accept",
    "application/json"
  )
  user_req_gh = Http.get("https://api.github.com/user").header(
    "Authorization",
    "Bearer gh_at"
  ).header("Accept", "application/vnd.github+json").header("User-Agent", "DanaFlow-OAuth")
  emails_req_gh = Http.get("https://api.github.com/user/emails").header(
    "Authorization",
    "Bearer gh_at"
  ).header("Accept", "application/vnd.github+json").header("User-Agent", "Arvo-OAuth")
  net_gh = Network.fake(
    Http.replies([
      (tok_req_gh, Http.reply(200, "{\"access_token\":\"gh_at\"}")),
      (user_req_gh, Http.reply(200, "{\"id\":7788,\"login\":\"octoadmin\",\"name\":\"Octo Analyst\"}")),
      (emails_req_gh, Http.reply(200, "[{\"email\":\"dev@acme.io\",\"primary\":true,\"verified\":true}]"))
    ])
  )
  cb_req_gh = Api.get("/auth/oidc/callback?code=code_gh&state=#{st_val_gh}").with_header(
    "Cookie",
    cpair_gh
  )
  (st_gh, _cfg2_gh, id_gh) = case complete_sso_callback(env_gh, cb_req_gh, key, clk, net_gh)
    Ok(res): res
    Error(_): stop "gh callback failed"
  end
  assert id_gh.email == "dev@acme.io" and id_gh.subject == "7788"
  assert resolve_jit_role(st_gh, id_gh.email) == "viewer"
end
