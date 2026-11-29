## CLI subcommands for DanaFlow M10 governance (`danaflow user ...`, `danaflow token ...`).
module Cli.Governance
expose run_user_cmd,
run_token_cmd

use Arvo.ApiTokens
use Auth.Rbac
use Crypto
use Json
use Store.ControlPlane
use Store.Schema{db_path, store_err_text}

fn cli_flag(raw_args: List(Text), flag: Text) : Option(Text)
  var i = 0
  while i < raw_args.size
    cur = raw_args.get(i) or ""
    if cur == flag and i + 1 < raw_args.size
      return raw_args.get(i + 1)
    else if cur.starts_with?("#{flag}=")
      return cur.drop_prefix("#{flag}=")
    end
    i += 1
  end
  None
end

fn positional_after(raw_args: List(Text), start_idx: Int, value_flags: List(Text)) : List(Text)
  var out = []
  var i = start_idx
  while i < raw_args.size
    cur = (raw_args.get(i) or "").trim
    if value_flags.contains?(cur)
      i += 2
    else if cur.starts_with?("--") or cur == "-h"
      i += 1
    else if not cur.empty?
      out = out.append(cur)
      i += 1
    else
      i += 1
    end
  end
  out
end

fn resolve_user_id_by_ref(
  rf: ReadFiles,
  dbp: Text,
  user_ref: Text
) : Result(Text, Text)
  clean = user_ref.trim
  return Error("user email or id is required") if clean.empty?
  case try ControlPlane.find_user_by_id(rf, dbp, clean).map_error(store_err_text)
    Some(u): return Ok(u.id)
    None: Unit
  end
  case try ControlPlane.find_user_by_email(rf, dbp, clean).map_error(store_err_text)
    Some(u): return Ok(u.id)
    None: Error("user '#{clean}' not found")
  end
end

## Handles `danaflow user list|create|set-role|disable|enable`.
fn run_user_cmd(
  raw: List(Text),
  files: Files,
  clock: Clock,
  rng: SecureRandom,
  env: Env,
  console: Console
) : Int
  sub = (raw.get(1) or "list").trim.ascii_lowercase
  _mk = files.make_folder(".danaflow")
  dbp = db_path(env)
  vflags = ["--manifest", "--env", "--role", "--name", "--password", "--email"]
  pos = positional_after(raw, 2, vflags)

  if sub == "list"
    case ControlPlane.list_users(files.read_only, dbp)
      Error(se):
        console.error(store_err_text(se))
        return 1
      Ok(us):
        console.print(Json.Object({"users": us.to_json}).pretty)
        return 0
    end
  else if sub == "create"
    email = (cli_flag(raw, "--email") or (pos.get(0) or "")).trim
    if email.empty?
      console.error("usage: danaflow user create <email> [--role viewer|analyst|operator|admin] [--name NAME] [--password PW]")
      return 2
    end
    role = (cli_flag(raw, "--role") or (pos.get(1) or "viewer")).trim.ascii_lowercase
    if not Rbac.valid_role?(role)
      console.error("invalid role '#{role}' (expected viewer, analyst, operator, or admin)")
      return 2
    end
    dname = (cli_flag(raw, "--name") or email).trim
    pw = (cli_flag(raw, "--password") or "").trim
    phash = if pw.empty?
      ""
    else
      case Crypto.hash_password(pw, rng.bytes(16))
        Ok(h): h
        Error(e):
          console.error("password hash failed: #{e}")
          return 1
      end
    end
    prov = if pw.empty?: "sso" else: "local"
    case ControlPlane.create_user(files, dbp, clock, rng, email, dname, role, phash, prov, None, "cli")
      Error(se):
        console.error(store_err_text(se))
        return 1
      Ok(u):
        console.print(Json.Object({"user": u.to_json}).pretty)
        return 0
    end
  else if sub == "set-role"
    uref = (cli_flag(raw, "--email") or (pos.get(0) or "")).trim
    role = (cli_flag(raw, "--role") or (pos.get(1) or "")).trim.ascii_lowercase
    if uref.empty? or role.empty?
      console.error("usage: danaflow user set-role <email|id> <viewer|analyst|operator|admin>")
      return 2
    end
    if not Rbac.valid_role?(role)
      console.error("invalid role '#{role}'")
      return 2
    end
    uid = case resolve_user_id_by_ref(files.read_only, dbp, uref)
      Ok(v): v
      Error(e):
        console.error(e)
        return 1
    end
    case ControlPlane.update_user_role(files, dbp, clock, uid, role, "cli")
      Error(se):
        console.error(store_err_text(se))
        return 1
      Ok(u):
        console.print(Json.Object({"user": u.to_json}).pretty)
        return 0
    end
  else if sub == "disable" or sub == "enable"
    uref = (cli_flag(raw, "--email") or (pos.get(0) or "")).trim
    if uref.empty?
      console.error("usage: danaflow user #{sub} <email|id>")
      return 2
    end
    uid = case resolve_user_id_by_ref(files.read_only, dbp, uref)
      Ok(v): v
      Error(e):
        console.error(e)
        return 1
    end
    active? = sub == "enable"
    case ControlPlane.set_user_active(files, dbp, clock, uid, active?, "cli")
      Error(se):
        console.error(store_err_text(se))
        return 1
      Ok(u):
        console.print(Json.Object({"user": u.to_json}).pretty)
        return 0
    end
  else
    console.error("usage: danaflow user <list|create|set-role|disable|enable> ...")
    2
  end
end

## Handles `danaflow token list|create|revoke`.
fn run_token_cmd(
  raw: List(Text),
  files: Files,
  clock: Clock,
  rng: SecureRandom,
  env: Env,
  console: Console
) : Int
  sub = (raw.get(1) or "list").trim.ascii_lowercase
  _mk = files.make_folder(".danaflow")
  dbp = db_path(env)
  vflags = ["--manifest", "--env", "--name", "--user", "--role", "--prefix", "--scopes", "--expires-days"]
  pos = positional_after(raw, 2, vflags)

  if sub == "list"
    case ControlPlane.list_api_tokens(files.read_only, dbp)
      Error(se):
        console.error(store_err_text(se))
        return 1
      Ok(toks):
        console.print(Json.Object({"tokens": toks.to_json}).pretty)
        return 0
    end
  else if sub == "create"
    tname = (cli_flag(raw, "--name") or (pos.get(0) or "")).trim
    if tname.empty?
      console.error("usage: danaflow token create --name <name> [--user email|id] [--role viewer|analyst|operator|admin] [--prefix df_live|df_agent] [--scopes a,b]")
      return 2
    end
    role = (cli_flag(raw, "--role") or "viewer").trim.ascii_lowercase
    if not Rbac.valid_role?(role)
      console.error("invalid role '#{role}'")
      return 2
    end
    raw_pfx = (cli_flag(raw, "--prefix") or "df_live").trim.ascii_lowercase
    if not ["df_live", "df_agent"].contains?(raw_pfx)
      console.error("prefix must be 'df_live' or 'df_agent'")
      return 2
    end
    user_ref = (cli_flag(raw, "--user") or "").trim
    target_uid = if user_ref.empty?
      "cli"
    else
      case resolve_user_id_by_ref(files.read_only, dbp, user_ref)
        Ok(id): id
        Error(_): user_ref
      end
    end
    scopes_raw = (cli_flag(raw, "--scopes") or "").trim
    scopes = if scopes_raw.empty?
      Rbac.default_scopes_for_role(role)
    else
      scopes_raw.split(",").map(fn(s) s.trim end).filter(fn(s) not s.empty? end).unique
    end
    if not Rbac.scope_subset_of_role?(role, scopes)
      console.error("requested scopes exceed role '#{role}' ceiling")
      return 2
    end
    exp_opt = case cli_flag(raw, "--expires-days")
      Some(ds):
        case ds.trim.to_int
          Some(d) if d > 0: Some(clock.now + (d * 86400).seconds)
          Some(_) | None:
            console.error("invalid --expires-days '#{ds}'")
            return 2
        end
      None: None
    end
    issued = case ApiTokens.mint_token(
      rng,
      clock,
      target_uid,
      None,
      tname,
      raw_pfx,
      scopes,
      None,
      Some("role:#{role}"),
      exp_opt
    )
      Ok(v): v
      Error(e):
        console.error(ApiTokens.to_text(e))
        return 2
    end
    case ControlPlane.store_api_token(files, dbp, clock, issued.record, "cli")
      Error(se):
        console.error(store_err_text(se))
        return 1
      Ok(tv):
        console.print(
          Json.Object({
            "token": tv.to_json,
            "plaintext_token": Json.String(issued.plaintext_token)
          }).pretty
        )
        return 0
    end
  else if sub == "revoke"
    tid = (cli_flag(raw, "--id") or (pos.get(0) or "")).trim
    if tid.empty?
      console.error("usage: danaflow token revoke <token_id>")
      return 2
    end
    case ControlPlane.revoke_api_token(files, dbp, clock, tid, "cli")
      Error(se):
        console.error(store_err_text(se))
        return 1
      Ok(tv):
        console.print(Json.Object({"token": tv.to_json}).pretty)
        return 0
    end
  else
    console.error("usage: danaflow token <list|create|revoke> ...")
    2
  end
end

test "Cli.Governance creates/updates users and mints/revokes scoped tokens"
  files = Files.in_memory({})
  now = Time.parse("2026-11-28T20:00:00Z") or stop "time"
  clk = Clock.fixed(now)
  rng = SecureRandom.seeded(314)
  env = Env.of({})

  c1 = Console.fake()
  assert run_user_cmd(
    ["user", "create", "ada@acme.io", "--role", "analyst", "--name", "Ada"],
    files,
    clk,
    rng,
    env,
    c1
  ) == 0
  assert (c1.printed.first or "").contains?("\"role\": \"analyst\"")

  c2 = Console.fake()
  assert run_token_cmd(
    ["token", "create", "--name", "cli-ci", "--user", "ada@acme.io", "--role", "analyst", "--prefix", "df_live"],
    files,
    clk,
    rng,
    env,
    c2
  ) == 0
  tok_out = c2.printed.first or ""
  assert tok_out.contains?("df_live_tok")
  j = case Json.parse(tok_out)
    Ok(v): v
    Error(_): stop "json"
  end
  tid = j.text_at("token.id") or stop "tid"

  c3 = Console.fake()
  assert run_token_cmd(["token", "revoke", tid], files, clk, rng, env, c3) == 0
  assert (c3.printed.first or "").contains?("\"revoked_at\": \"2026-11-28T20:00:00Z\"")
end
