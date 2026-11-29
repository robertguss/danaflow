## Subprocess execution bridge routing through the loopback host runner sidecar
## when `DANAFLOW_RUNNER_URL` (strictly loopback `http://`) + `DANAFLOW_RUNNER_TOKEN`
## are present, or falling back cleanly to confined `Command.run`.
module Engine.Proc
expose ProcOutput(..),
is_loopback_url?,
runner_available?,
run_proc

use Command
use Http
use Json

struct ProcOutput
  status: Int
  stdout: Text
  stderr: Text
end

fn url_authority(raw_url: Text) : Option(Text)
  clean = raw_url.trim
  return None if not clean.starts_with?("http://")
  after = (clean.drop_prefix("http://") or "").trim
  auth = (after.split("/").first or "").trim
  return None if auth.empty? or auth.contains?("@") or auth.contains?("?") or auth.contains?(" ")
  Some(auth)
end

## Validates that `raw_url` targets strictly loopback `http://` (`127.0.0.1`, `localhost`, or `[::1]`).
fn is_loopback_url?(raw_url: Text) : Bool
  examples
    is_loopback_url?("http://127.0.0.1:45123")
    is_loopback_url?("http://localhost:8095/")
    is_loopback_url?("http://[::1]:8095")
    not is_loopback_url?("https://example.com")
    not is_loopback_url?("http://10.0.0.2:8080")
    not is_loopback_url?("http://127.0.0.1@evil.com:8080")
  end

  case url_authority(raw_url)
    Some(auth):
      low = auth.ascii_lowercase
      low == "127.0.0.1" or
        low.starts_with?("127.0.0.1:") or
        low == "localhost" or
        low.starts_with?("localhost:") or
        low == "[::1]" or
        low.starts_with?("[::1]:")
    None: false
  end
end

fn runner_coords(env: Env) : Option((Text, Text, Text))
  url_raw = (env.get("DANAFLOW_RUNNER_URL") or "").trim
  tok = (env.get("DANAFLOW_RUNNER_TOKEN") or "").trim
  return None if url_raw.empty? or tok.empty?
  return None if not is_loopback_url?(url_raw)
  auth = case url_authority(url_raw)
    Some(a): a
    None: return None
  end
  clean_url = if url_raw.ends_with?("/")
    url_raw.drop_suffix("/") or url_raw
  else
    url_raw
  end
  Some((clean_url, tok, auth))
end

## Whether a valid loopback runner sidecar is configured in `env`.
fn runner_available?(env: Env) : Bool
  runner_coords(env) is Some(_)
end

fn forwarded_env_vars(env: Env) : Json
  # Forward project runtime overrides without leaking DanaFlow runner credentials.
  var entries = {}
  for k in [
    "DATABASE_URL",
    "DANA_BIN",
    "DANAFLOW_ENV",
    "DANAFLOW_MANIFEST",
    "DANAFLOW_DB_PATH",
    "WTS_LAKE_PG_URI",
    "DANAFLOW_DUCKDB_BIN",
    "DANAFLOW_S3_ENDPOINT",
    "DANAFLOW_S3_REGION",
    "DANAFLOW_S3_ACCESS_KEY_ID",
    "DANAFLOW_S3_SECRET_ACCESS_KEY",
    "DANAFLOW_S3_SESSION_TOKEN",
    "DANAFLOW_S3_URL_STYLE",
    "DANAFLOW_S3_USE_SSL",
    "AWS_REGION",
    "AWS_DEFAULT_REGION",
    "AWS_ENDPOINT_URL",
    "AWS_ACCESS_KEY_ID",
    "AWS_SECRET_ACCESS_KEY",
    "AWS_SESSION_TOKEN",
    "R2_ENDPOINT",
    "R2_ACCOUNT_ID",
    "R2_ACCESS_KEY_ID",
    "R2_SECRET_ACCESS_KEY",
    "S3_ENDPOINT",
    "S3_ACCESS_KEY_ID",
    "S3_SECRET_KEY"
  ]
    case env.get(k)
      Some(v) if not v.empty?:
        entries = entries.set(k, Json.String(v))
      Some(_) | None: Unit
    end
  end
  Json.Object(entries)
end

## Executes `program` (optionally prefixed with `wrapper`) via the loopback runner sidecar
## when available, or via confined `Command.run` otherwise.
fn run_proc(
  cmd: Command,
  net: Network,
  env: Env,
  wrapper: List(Text),
  program: Text,
  args: List(Text),
  timeout_sec: Int
) : Result(ProcOutput, Text)
  safe_to = if timeout_sec <= 0: 1800 else: timeout_sec

  case runner_coords(env)
    Some((base_url, token, authority)):
      payload = Json.Object({
        "program": Json.String(program),
        "args": Json.Array(args.map(fn(a) Json.String(a) end)),
        "wrapper": Json.Array(wrapper.map(fn(w) Json.String(w) end)),
        "timeout_sec": Json.int(safe_to),
        "env": forwarded_env_vars(env)
      })
      pinned = net.allow_hosts([authority])
      req = Http.post("#{base_url}/exec")
        .header("Authorization", "Bearer #{token}")
        .json(payload)
        .within((safe_to + 5).seconds)
      case req.send(pinned)
        Ok(resp):
          if not resp.ok?
            return Error("runner HTTP #{resp.status}: #{resp.text or ""}")
          end
          case resp.json
            Ok(j):
              is_ok = j.bool_at("ok") or false
              st = j.int_at("status") or (if is_ok: 0 else: 2)
              out_s = j.text_at("stdout") or ""
              err_s = j.text_at("stderr") or ""
              if is_ok
                Ok(ProcOutput(status: st, stdout: out_s, stderr: err_s))
              else
                Error(if err_s.trim.empty?: "runner error exit #{st}" else: err_s.trim)
              end
            Error(je): Error("runner JSON decode failed: #{je}")
          end
        Error(ne): Error("runner HTTP error: #{ne}")
      end

    None:
      res = if wrapper.empty?
        Command.run(cmd, program, args, safe_to.seconds)
      else
        wprog = wrapper.first or program
        wargs = wrapper.drop(1).append(program).concat(args)
        Command.run(cmd, wprog, wargs, safe_to.seconds)
      end
      case res
        Ok(out): Ok(ProcOutput(status: out.status, stdout: out.stdout, stderr: out.stderr))
        Error(ce): Error("#{ce}")
      end
  end
end

test "routes through authenticated loopback runner and refuses non-loopback runner URLs"
  # 1. Valid loopback runner executes command and forwards Bearer auth
  runner_env = Env.of({
    "DANAFLOW_RUNNER_URL": "http://127.0.0.1:41999",
    "DANAFLOW_RUNNER_TOKEN": "tok-secret-123"
  })
  assert runner_available?(runner_env)
  expected_body = Json.Object({
    "program": Json.String("uv"),
    "args": Json.Array([Json.String("run"), Json.String("pytest")]),
    "wrapper": Json.Array([Json.String("fnox"), Json.String("exec"), Json.String("--")]),
    "timeout_sec": Json.int(60),
    "env": Json.Object({})
  })
  net_ok = Network.fake(
    Http.replies([
      (
        Http.post("http://127.0.0.1:41999/exec")
          .header("Authorization", "Bearer tok-secret-123")
          .json(expected_body),
        Http.reply(200, "{\"ok\":true,\"status\":0,\"stdout\":\"4 passed\",\"stderr\":\"\"}")
      )
    ])
  )
  cmd_unused = Command.fake(Command.replies([]))
  r1 = run_proc(
    cmd_unused,
    net_ok,
    runner_env,
    ["fnox", "exec", "--"],
    "uv",
    ["run", "pytest"],
    60
  )
  assert r1 == Ok(ProcOutput(status: 0, stdout: "4 passed", stderr: ""))

  # 2. Non-loopback runner URL must be refused and fall back to confined Command.run
  bad_env = Env.of({
    "DANAFLOW_RUNNER_URL": "http://evil.example.com:8080",
    "DANAFLOW_RUNNER_TOKEN": "should-never-leak"
  })
  assert not runner_available?(bad_env)
  net_empty = Network.fake(Http.replies([]))
  cmd_fallback = Command.fake(
    Command.replies([
      (Command.spec("dana", ["--version"]), Command.ok_output("dana 0.7.3"))
    ])
  )
  r2 = run_proc(cmd_fallback, net_empty, bad_env, [], "dana", ["--version"], 30)
  assert r2 == Ok(ProcOutput(status: 0, stdout: "dana 0.7.3", stderr: ""))
end
