## Declarative Ingestion Engine (`[source.*]`): orchestrates `bin/danaflow-ingest.py`
## across `rest`, `file`, and `sql` connectors, tracks incremental watermarks &
## evolved schemas in MoDB, and queries `__quarantine` drift tables.
module Engine.Ingest
expose SourceSyncResult(..),
ingest_helper_path,
resolve_source_target_db,
resolve_relation_name,
sync_source,
preview_quarantine

use Command
use Engine.Proc
use Engine.Scrub
use Engine.Venv
use Http
use Json
use Manifest.Config{
  Manifest,
  SourceDef,
  active_env_profile,
  parse_manifest_text,
  resolve_db_bindings,
  resolve_wrapper
}
use Store.ControlPlane
use Store.Schema{SourceStateRecord, db_path}

struct SourceSyncResult
  ok: Bool
  source_key: Text
  connector: Text
  relation: Text
  quarantine_relation: Text
  dialect: Text
  write_mode: Text
  drift_policy: Text
  pages_fetched: Int
  rows_fetched: Int
  rows_loaded: Int
  row_count: Int
  quarantine_rows: Int
  new_watermark: Option(Text)
  schema_json: Text
  drift_events_json: Text
  before_row_count: Option(Int)
  after_row_count: Int
  before_columns: List(Text)
  after_columns: List(Text)
  error_opt: Option(Text)
  state_opt: Option(SourceStateRecord)
end

fn root_script_path(env: Env, rel: Text) : Text
  root = (env.get("DANAFLOW_ROOT") or ".").trim
  if root.empty? or root == "."
    rel
  else
    "#{root}/#{rel}"
  end
end

fn ingest_helper_path(env: Env) : Text
  root_script_path(env, "bin/danaflow-ingest.py")
end

fn pg_helper_path(env: Env) : Text
  root_script_path(env, "bin/danaflow-pg.py")
end

fn duckdb_helper_path(env: Env) : Text
  root_script_path(env, "bin/danaflow-duckdb.py")
end

fn sqlite_path_from_uri(uri: Text) : Option(Text)
  Venv.sqlite_path_from_uri(uri)
end

fn resolve_source_target_db(m: Manifest, s: SourceDef, env_name: Text) : (Text, Text)
  dbs = resolve_db_bindings(m, env_name)
  uri = case s.db
    Some(dn):
      case dbs.get(dn)
        Some(u): u
        None:
          case dbs.entries.first
            Some((_, u2)): u2
            None: "sqlite://.danaflow/warehouse.sqlite"
          end
      end
    None:
      case dbs.entries.first
        Some((_, u2)): u2
        None: "sqlite://.danaflow/warehouse.sqlite"
      end
  end
  dialect = Venv.dialect_from_uri(uri)
  (uri, dialect)
end

fn resolve_relation_name(venv: Text, raw_target: Text, dialect: Text) : Text
  if (dialect == "postgres" or dialect == "duckdb") and raw_target.contains?(".") and venv == "prod"
    raw_target
  else
    Venv.env_view_name(venv, raw_target, dialect)
  end
end

fn opt_str_json(opt: Option(Text)) : Json
  case opt
    Some(s): Json.String(s)
    None: Json.Null
  end
end

fn json_text_list(j: Json, key: Text) : List(Text)
  var out = []
  for item in j.list_at(key) or []
    case item
      Json.String(s): out = out.append(s)
      Json.Null | Json.Boolean(_) | Json.Number(_) | Json.Array(_) | Json.Object(_): Unit
    end
  end
  out
end

fn json_field_text(j: Json, key: Text, fallback: Text) : Text
  case j
    Json.Object(m):
      case m.get(key)
        Some(v): v.to_text
        None: fallback
      end
    Json.Null | Json.Boolean(_) | Json.Number(_) | Json.String(_) | Json.Array(_): fallback
  end
end

fn parse_last_json_object(stdout: Text) : Option(Json)
  trimmed = stdout.trim
  return None if trimmed.empty?
  case Json.parse(trimmed)
    Ok(j): return Some(j)
    Error(_): Unit
  end
  for raw_l in trimmed.lines.reverse
    line = raw_l.trim
    if line.starts_with?("{")
      case Json.parse(line)
        Ok(j2): return Some(j2)
        Error(_): Unit
      end
    end
  end
  None
end

## Syncs one `[source.*]` definition, updating incremental watermarks and drift state in MoDB.
## When `stage_env_opt` is `Some(venv)`, writes target/quarantine tables into the isolated Stage
## schema without advancing live watermarks or live state.
fn sync_source(
  files: Files,
  cmd: Command,
  net: Network,
  clock: Clock,
  env: Env,
  m: Manifest,
  source_key: Text,
  full_refresh?: Bool,
  stage_env_opt: Option(Text),
  run_id: Text,
  principal: Text
) : Result(SourceSyncResult, Text)
  clean_k = source_key.trim
  s = try (m.sources.find(fn(src) src.key == clean_k end)).or_fail(
    "unknown source '#{clean_k}'"
  )
  env_name = case env.get("DANAFLOW_ENV")
    Some(v) if not v.trim.empty?: v.trim
    Some(_) | None: m.project.default_env
  end
  prof = active_env_profile(m, env_name)
  wrapper = resolve_wrapper(m, env_name)
  target_venv = stage_env_opt or prof.virtual_env
  is_stage? = stage_env_opt is Some(_)
  (target_uri, dialect) = resolve_source_target_db(m, s, env_name)

  dbs = resolve_db_bindings(m, env_name)
  src_uri_opt = case s.source_uri
    Some(u): Some(u)
    None:
      case s.source_db
        Some(sdb):
          case dbs.get(sdb)
            Some(du): Some(du)
            None: return Error("sql source '#{s.key}' references missing env.db '#{sdb}'")
          end
        None: None
      end
  end

  dbp = db_path(env)
  prev_opt = case ControlPlane.get_source_state(files.read_only, dbp, s.key)
    Ok(st): st
    Error(_): None
  end
  prior_wm = if full_refresh?
    None
  else
    case prev_opt
      Some(st): st.watermark
      None: None
    end
  end
  prev_schema_j = case prev_opt
    Some(st) if not st.schema_json.trim.empty?:
      case Json.parse(st.schema_json)
        Ok(Json.Object(obj)): Json.Object(obj)
        Ok(_) | Error(_): Json.Object({})
      end
    Some(_) | None: Json.Object({})
  end

  var hdr_obj = {}
  for (hk, hv) in s.headers.entries
    hdr_obj = hdr_obj.set(hk, Json.String(hv))
  end
  var sch_obj = {}
  for (ck, cv) in s.schema.entries
    sch_obj = sch_obj.set(ck, Json.String(cv))
  end

  clean_rid = if run_id.trim.empty?: "manual" else: run_id.trim
  spec_j = Json.Object({
    "source_key": Json.String(s.key),
    "connector": Json.String(s.connector),
    "url": opt_str_json(s.url),
    "path": opt_str_json(s.path),
    "format": Json.String(s.format),
    "records_path": opt_str_json(s.records_path),
    "headers": Json.Object(hdr_obj),
    "pagination": Json.String(s.pagination),
    "page_param": Json.String(s.page_param),
    "next_cursor_path": opt_str_json(s.next_cursor_path),
    "cursor_param": opt_str_json(s.cursor_param),
    "max_pages": Json.int(s.max_pages),
    "source_uri": opt_str_json(src_uri_opt),
    "source_table": opt_str_json(s.source_table),
    "source_query": opt_str_json(s.source_query),
    "target_uri": Json.String(target_uri),
    "virtual_env": Json.String(target_venv),
    "target_table": Json.String(s.target_table),
    "quarantine_table": Json.String(s.quarantine_table),
    "write_mode": Json.String(s.write_mode),
    "primary_key": opt_str_json(s.primary_key),
    "cursor_field": opt_str_json(s.cursor_field),
    "drift_policy": Json.String(s.drift_policy),
    "schema": Json.Object(sch_obj),
    "previous_schema": prev_schema_j,
    "watermark": opt_str_json(prior_wm),
    "full_refresh": Json.Boolean(full_refresh?),
    "run_id": Json.String(clean_rid),
    "ingested_at": Json.String(clock.now.to_text),
    "timeout_sec": Json.int(s.timeout_sec)
  })

  _mk = files.make_folder(".danaflow/runs")
  spec_path = ".danaflow/runs/ingest_spec_#{s.key}_#{clean_rid}.json"
  _wr = try files.write_text(spec_path, spec_j.to_text).map_error(
    fn(e) "failed writing ingest spec file: #{e}" end
  )

  t_sec = if s.timeout_sec > 30: s.timeout_sec else: 60
  proc_res = Proc.run_proc(
    cmd,
    net,
    env,
    wrapper,
    "python3",
    [ingest_helper_path(env), "sync", "--spec-file", spec_path, "--delete-spec"],
    t_sec
  )
  secrets = Scrub.collect_env_secrets(env, m.discovered_secret_vars)

  default_rel = resolve_relation_name(target_venv, s.target_table, dialect)
  default_qrel = resolve_relation_name(target_venv, s.quarantine_table, dialect)

  case proc_res
    Error(ce):
      clean_e = Scrub.redact_secrets("#{ce}", secrets)
      if not is_stage?
        _st = ControlPlane.record_source_sync(
          files,
          dbp,
          clock,
          s.key,
          s.connector,
          default_rel,
          default_qrel,
          None,
          "{}",
          "[]",
          0,
          0,
          false,
          Some(clean_e),
          Some(clean_rid),
          principal
        )
      end
      Error("source '#{s.key}' execution error: #{clean_e}")
    Ok(out):
      parsed_opt = parse_last_json_object(out.stdout)
      raw_err = case parsed_opt
        Some(j): j.text_at("error")
        None: None
      end
      ok? = out.status == 0 and (
        case parsed_opt
          Some(j): j.bool_at("ok") == Some(true)
          None: false
        end
      )
      rel = case parsed_opt
        Some(j): j.text_at("relation") or default_rel
        None: default_rel
      end
      qrel = case parsed_opt
        Some(j): j.text_at("quarantine_relation") or default_qrel
        None: default_qrel
      end
      loaded = case parsed_opt
        Some(j): j.int_at("rows_loaded") or 0
        None: 0
      end
      rc_tot = case parsed_opt
        Some(j): j.int_at("row_count") or loaded
        None: 0
      end
      q_rows = case parsed_opt
        Some(j): j.int_at("quarantine_rows") or 0
        None: 0
      end
      pages = case parsed_opt
        Some(j): j.int_at("pages_fetched") or 0
        None: 0
      end
      fetched = case parsed_opt
        Some(j): j.int_at("rows_fetched") or 0
        None: 0
      end
      new_wm = case parsed_opt
        Some(j): j.text_at("new_watermark")
        None: None
      end
      sch_txt = case parsed_opt
        Some(j): json_field_text(j, "schema", "{}")
        None: "{}"
      end
      drift_txt = case parsed_opt
        Some(j): json_field_text(j, "drift_events", "[]")
        None: "[]"
      end
      before_rc = case parsed_opt
        Some(j): j.int_at("before_row_count")
        None: None
      end
      after_rc = case parsed_opt
        Some(j): j.int_at("after_row_count") or rc_tot
        None: rc_tot
      end
      before_cols = case parsed_opt
        Some(j): json_text_list(j, "before_columns")
        None: []
      end
      after_cols = case parsed_opt
        Some(j): json_text_list(j, "after_columns")
        None: []
      end

      err_msg_raw = case raw_err
        Some(re) if not re.trim.empty?: re.trim
        Some(_) | None:
          if out.stderr.trim.empty?: "sync exited #{out.status}" else: out.stderr.trim
      end
      clean_err_opt = if ok?
        None
      else
        Some(Scrub.redact_secrets(err_msg_raw, secrets))
      end

      saved_state = if not is_stage?
        case ControlPlane.record_source_sync(
          files,
          dbp,
          clock,
          s.key,
          s.connector,
          rel,
          qrel,
          new_wm,
          sch_txt,
          drift_txt,
          loaded,
          q_rows,
          ok?,
          clean_err_opt,
          Some(clean_rid),
          principal
        )
          Ok(st): Some(st)
          Error(_): None
        end
      else
        prev_opt
      end

      if not ok?
        return Error(clean_err_opt or "source sync failed")
      end

      Ok(
        SourceSyncResult(
          ok: true,
          source_key: s.key,
          connector: s.connector,
          relation: rel,
          quarantine_relation: qrel,
          dialect: dialect,
          write_mode: s.write_mode,
          drift_policy: s.drift_policy,
          pages_fetched: pages,
          rows_fetched: fetched,
          rows_loaded: loaded,
          row_count: rc_tot,
          quarantine_rows: q_rows,
          new_watermark: new_wm,
          schema_json: sch_txt,
          drift_events_json: drift_txt,
          before_row_count: before_rc,
          after_row_count: after_rc,
          before_columns: before_cols,
          after_columns: after_cols,
          error_opt: None,
          state_opt: saved_state
        )
      )
  end
end

## Queries quarantined rows from `<quarantine_table>` safely; returns `[]` when table does not exist yet.
fn preview_quarantine(
  rf: ReadFiles,
  cmd: Command,
  net: Network,
  env: Env,
  m: Manifest,
  source_key: Text,
  limit: Int
) : Result(Json, Text)
  _rf_used = rf
  clean_k = source_key.trim
  s = try (m.sources.find(fn(src) src.key == clean_k end)).or_fail(
    "unknown source '#{clean_k}'"
  )
  env_name = case env.get("DANAFLOW_ENV")
    Some(v) if not v.trim.empty?: v.trim
    Some(_) | None: m.project.default_env
  end
  prof = active_env_profile(m, env_name)
  wrapper = resolve_wrapper(m, env_name)
  (uri, dialect) = resolve_source_target_db(m, s, env_name)
  qrel = resolve_relation_name(prof.virtual_env, s.quarantine_table, dialect)
  lim = if limit <= 0
    50
  else if limit > 500
    500
  else
    limit
  end
  sql = "SELECT _df_source_key, _df_run_id, _df_ingested_at, _df_quarantine_reason, _df_raw_payload FROM #{qrel} ORDER BY _df_ingested_at DESC LIMIT #{lim};"

  res = if dialect == "sqlite"
    sq_path = sqlite_path_from_uri(uri) or ".danaflow/warehouse.sqlite"
    if not rf.exists?(sq_path)
      return Ok(
        Json.Object({
          "source_key": Json.String(s.key),
          "quarantine_relation": Json.String(qrel),
          "dialect": Json.String(dialect),
          "rows": Json.Array([])
        })
      )
    end
    Proc.run_proc(cmd, net, env, wrapper, "sqlite3", ["-json", sq_path, sql], 15)
  else if dialect == "duckdb"
    case Venv.duckdb_path_from_uri(uri)
      Some(dk_path) if not dk_path.empty? and not dk_path.starts_with?(":memory:") and not dk_path.starts_with?("md:") and not rf.exists?(dk_path):
        return Ok(
          Json.Object({
            "source_key": Json.String(s.key),
            "quarantine_relation": Json.String(qrel),
            "dialect": Json.String(dialect),
            "rows": Json.Array([])
          })
        )
      Some(_) | None: Unit
    end
    Proc.run_proc(
      cmd,
      net,
      env,
      wrapper,
      "python3",
      [duckdb_helper_path(env), "query-json", "--uri", uri, "--sql", sql],
      20
    )
  else
    Proc.run_proc(
      cmd,
      net,
      env,
      wrapper,
      "python3",
      [pg_helper_path(env), "query-json", "--uri", uri, "--sql", sql],
      15
    )
  end

  secrets = Scrub.collect_env_secrets(env, m.discovered_secret_vars)
  case res
    Error(ce): Error(Scrub.redact_secrets("#{ce}", secrets))
    Ok(out):
      if out.status != 0
        msg = Scrub.redact_secrets(
          if out.stderr.trim.empty?: out.stdout.trim else: out.stderr.trim,
          secrets
        )
        low = msg.ascii_lowercase
        if low.contains?("no such table") or low.contains?("does not exist") or low.contains?("catalog error")
          return Ok(
            Json.Object({
              "source_key": Json.String(s.key),
              "quarantine_relation": Json.String(qrel),
              "dialect": Json.String(dialect),
              "rows": Json.Array([])
            })
          )
        end
        return Error("quarantine query failed: #{msg}")
      end
      raw = out.stdout.trim
      rows_j = if raw.empty?
        Json.Array([])
      else
        case Json.parse(raw)
          Ok(Json.Array(items)): Json.Array(items)
          Ok(_) | Error(_): Json.Array([])
        end
      end
      Ok(
        Json.Object({
          "source_key": Json.String(s.key),
          "quarantine_relation": Json.String(qrel),
          "dialect": Json.String(dialect),
          "rows": rows_j
        })
      )
  end
end

test "Ingest Engine syncs incremental watermarks, accumulates quarantine, respects Stage, and preserves watermark on strict failure"
  files = Files.in_memory({})
  _mk = files.make_folder(".danaflow")
  clock = Clock.fixed(Time.parse("2026-11-29T01:00:00Z") or stop "clock")
  env = Env.of({"TEST_TOKEN": "supersecret-tok"})
  m = case parse_manifest_text(
    """
    [project]
    name = "ingest-test"

    [env.local]
    db = { Lake = "postgresql://u:p@127.0.0.1:5432/lake" }
    virtual_env = "prod"

    [source.api_events]
    kind = "rest"
    url = "https://api.example.test/events"
    headers = { Authorization = "Bearer ${TEST_TOKEN}" }
    pagination = "cursor"
    write_mode = "merge"
    primary_key = "id"
    cursor_field = "updated_at"
    drift_policy = "quarantine"
    schema = { id = "text", updated_at = "text", amount = "float" }
    """,
    env
  )
    Ok(v): v
    Error(_): stop "manifest"
  end

  live_out = Json.Object({
    "ok": Json.Boolean(true),
    "source_key": Json.String("api_events"),
    "connector": Json.String("rest"),
    "relation": Json.String("prod.api_events"),
    "quarantine_relation": Json.String("prod.api_events__quarantine"),
    "dialect": Json.String("postgres"),
    "write_mode": Json.String("merge"),
    "drift_policy": Json.String("quarantine"),
    "pages_fetched": Json.int(2),
    "rows_fetched": Json.int(5),
    "rows_loaded": Json.int(4),
    "row_count": Json.int(4),
    "quarantine_rows": Json.int(1),
    "new_watermark": Json.String("2026-11-29T00:50:00Z"),
    "schema": Json.Object({"id": Json.String("text"), "updated_at": Json.String("text"), "amount": Json.String("float")}),
    "drift_events": Json.Array([Json.Object({"kind": Json.String("type_mismatch"), "column": Json.String("amount")})]),
    "before_row_count": Json.Null,
    "after_row_count": Json.int(4),
    "before_columns": Json.Array([]),
    "after_columns": Json.Array([Json.String("id"), Json.String("updated_at"), Json.String("amount")]),
    "error": Json.Null
  }).to_text

  cmd1 = Command.fake(
    Command.replies([
      (
        Command.spec(
          "python3",
          [
            "bin/danaflow-ingest.py",
            "sync",
            "--spec-file",
            ".danaflow/runs/ingest_spec_api_events_run_1.json",
            "--delete-spec"
          ]
        ),
        Command.ok_output(live_out)
      ),
      (
        Command.spec(
          "python3",
          [
            "bin/danaflow-ingest.py",
            "sync",
            "--spec-file",
            ".danaflow/runs/ingest_spec_api_events_run_stage.json",
            "--delete-spec"
          ]
        ),
        Command.ok_output(live_out)
      ),
      (
        Command.spec(
          "python3",
          [
            "bin/danaflow-ingest.py",
            "sync",
            "--spec-file",
            ".danaflow/runs/ingest_spec_api_events_run_2.json",
            "--delete-spec"
          ]
        ),
        Command.Output(
          status: 1,
          stdout: "",
          stderr: "strict drift failed token=supersecret-tok"
        )
      )
    ])
  )

  r1 = case sync_source(
    files,
    cmd1,
    Network.fake(Http.replies([])),
    clock,
    env,
    m,
    "api_events",
    false,
    None,
    "run_1",
    "test"
  )
    Ok(v): v
    Error(_): stop "sync1"
  end
  assert r1.rows_loaded == 4
  assert r1.quarantine_rows == 1
  assert r1.new_watermark == Some("2026-11-29T00:50:00Z")

  st1 = case ControlPlane.get_source_state(files.read_only, db_path(env), "api_events")
    Ok(Some(st)): st
    Ok(None) | Error(_): stop "st1"
  end
  assert st1.watermark == Some("2026-11-29T00:50:00Z")
  assert st1.total_quarantine_rows == 1

  # Stage sync does not mutate live MoDB watermark or totals
  r_stage = case sync_source(
    files,
    cmd1,
    Network.fake(Http.replies([])),
    clock,
    env,
    m,
    "api_events",
    false,
    Some("stage_abc"),
    "run_stage",
    "stage"
  )
    Ok(v): v
    Error(_): stop "stage"
  end
  assert r_stage.rows_loaded == 4
  st_after_stage = case ControlPlane.get_source_state(files.read_only, db_path(env), "api_events")
    Ok(Some(st)): st
    Ok(None) | Error(_): stop "st_stage"
  end
  assert st_after_stage.total_quarantine_rows == 1

  # Failed live sync redacts secrets and preserves stored watermark
  r_fail = sync_source(
    files,
    cmd1,
    Network.fake(Http.replies([])),
    clock,
    env,
    m,
    "api_events",
    false,
    None,
    "run_2",
    "test"
  )
  case r_fail
    Ok(_): stop "expected failure"
    Error(msg): assert not msg.contains?("supersecret-tok")
  end
  st_fail = case ControlPlane.get_source_state(files.read_only, db_path(env), "api_events")
    Ok(Some(st)): st
    Ok(None) | Error(_): stop "st_fail"
  end
  assert st_fail.last_sync_status == "failed"
  assert st_fail.watermark == Some("2026-11-29T00:50:00Z")
end
