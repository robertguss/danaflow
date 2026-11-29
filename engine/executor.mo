## Polyglot Wave Step Executor (`dana run/dry-run --json`, pure SQL + Virtual Environments,
## Keel CLIs, and shell/`uv` commands), check runner, anomaly evaluator, and secret scrubber.
module Engine.Executor
expose StepExecSummary(..),
ParsedObservations(..),
pg_helper_path,
duckdb_helper_path,
parse_meta_observations,
execute_step,
doctor_report,
doctor_report_from_cached

use Command
use Date
use Engine.Alerts
use Engine.Anomaly
use Engine.Dag
use Engine.Diff
use Engine.Ingest
use Engine.Introspect
use Engine.Proc
use Engine.Scrub
use Engine.Venv
use Json
use Manifest.Config{
  AssetDef,
  AssetKind,
  Manifest,
  active_env_profile,
  expand_env_vars,
  parse_manifest_text,
  resolve_db_bindings,
  resolve_wrapper
}
use Store.ControlPlane
use Store.Schema{AssetRecord, CheckRecord, RunRecord, StepRunRecord, check_key}

struct StepExecSummary
  run_rec: RunRecord
  step_rec: StepRunRecord
  diff_opt: Option(Diff.AssetDiffSummary)
  binding_opt: Option(Venv.EnvBinding)
end

struct ParsedObservations
  row_count: Option(Int)
  null_rate_pct: Option(Int)
  quarantine_rows: Int
  drift_psi_txt: Option(Text)
  keel_blocking_alerts: List(Text)
  keel_advisory_alerts: List(Text)
  artifacts: List(Text)
  meta_json: Text
end

## Resolves path to `bin/danaflow-pg.py` using `DANAFLOW_ROOT` when present.
fn pg_helper_path(env: Env) : Text
  root = (env.get("DANAFLOW_ROOT") or ".").trim
  if root.empty? or root == "."
    "bin/danaflow-pg.py"
  else
    "#{root}/bin/danaflow-pg.py"
  end
end

## Resolves path to `bin/danaflow-duckdb.py` using `DANAFLOW_ROOT` when present.
fn duckdb_helper_path(env: Env) : Text
  root = (env.get("DANAFLOW_ROOT") or ".").trim
  if root.empty? or root == "."
    "bin/danaflow-duckdb.py"
  else
    "#{root}/bin/danaflow-duckdb.py"
  end
end

fn first_db_uri(dbs: Map(Text, Text), pref_name: Option(Text)) : (Text, Text)
  case pref_name
    Some(pn):
      case dbs.get(pn)
        Some(u): return (pn, u)
        None: Unit
      end
    None: Unit
  end
  case dbs.entries.first
    Some((k, v)): (k, v)
    None: ("primary", "sqlite://.danaflow/warehouse.sqlite")
  end
end

fn first_int_field(j: Json, keys: List(Text)) : Option(Int)
  for k in keys
    case j.int_at(k)
      Some(n): return Some(n)
      None: Unit
    end
  end
  None
end

fn extract_psi_text(j: Json) : Option(Text)
  case j
    Json.Object(m):
      for k in ["max_psi", "psi"]
        case m.get(k)
          Some(v):
            case v
              Json.Number(_): return Some(v.to_text)
              Json.String(s) if not s.trim.empty?: return Some(s.trim)
              Json.Null | Json.Boolean(_) | Json.String(_) | Json.Array(_) | Json.Object(_): Unit
            end
          None: Unit
        end
      end
      None
    Json.Null | Json.Boolean(_) | Json.Number(_) | Json.String(_) | Json.Array(_): None
  end
end

fn apply_meta_json(
  j: Json,
  row_count: Option(Int),
  null_pct: Option(Int),
  quarantine: Int,
  drift_psi: Option(Text),
  blocking_acc: List(Text),
  advisory_acc: List(Text),
  arts: List(Text)
) : (Option(Int), Option(Int), Int, Option(Text), List(Text), List(Text), List(Text))
  var rc = row_count
  var np = null_pct
  var qr = quarantine
  var dpsi = drift_psi
  var blk = blocking_acc
  var adv = advisory_acc
  var out_arts = arts
  if rc is None
    rc = first_int_field(
      j,
      ["row_count", "rows_synced", "rows", "current_rows", "rows_scored", "final_row_count", "n_rows"]
    )
  end
  if np is None
    np = j.int_at("null_rate_pct")
  end
  if dpsi is None
    dpsi = extract_psi_text(j)
  end
  case j.int_at("quarantine_rows")
    Some(q):
      if q > qr
        qr = q
      end
    None: Unit
  end
  tool = (j.text_at("tool") or "").trim.ascii_lowercase
  if tool == "driftkeel"
    verdict = (j.text_at("verdict") or "").trim.ascii_lowercase
    psi_s = dpsi or "n/a"
    drifted_n = j.int_at("features_drifted") or 0
    if verdict == "drift" or verdict == "fail"
      blk = blk.append("driftkeel: verdict=#{verdict}, max_psi=#{psi_s}, features_drifted=#{drifted_n}")
    else if verdict == "warn"
      adv = adv.append("driftkeel: verdict=#{verdict}, max_psi=#{psi_s}")
    end
  else if tool == "auditkeel"
    st = (j.text_at("status") or "").trim.ascii_lowercase
    n_find = (j.list_at("findings") or []).size
    if st == "fail" or st == "error"
      blk = blk.append("auditkeel: status=#{st}, findings=#{n_find}")
    else if st == "warn"
      adv = adv.append("auditkeel: status=#{st}, findings=#{n_find}")
    end
  else if tool == "evalkeel"
    st = (j.text_at("status") or "").trim.ascii_lowercase
    if st == "fail"
      blk = blk.append("evalkeel: status=#{st}")
    else if st == "warn"
      adv = adv.append("evalkeel: status=#{st}")
    end
  end
  for a in j.list_at("artifacts") or []
    case a
      Json.String(s): out_arts = out_arts.append(s)
      Json.Null | Json.Boolean(_) | Json.Number(_) | Json.Array(_) | Json.Object(_): Unit
    end
  end
  (rc, np, qr, dpsi, blk, adv, out_arts)
end

## Extracts optional structured metrics from stdout JSON (`dana run --json`, Keel `--format json`)
## or `.meta.json` (`DANAFLOW_META_FILE`), unwrapping JSON lines embedded inside `dana --json` `stdout`.
fn parse_meta_observations(stdout: Text, meta_text: Text) : ParsedObservations
  var row_count = None
  var null_pct = None
  var quarantine = 0
  var drift_psi = None
  var blk = []
  var adv = []
  var arts = []
  var meta_json_out = "{}"

  for candidate in [meta_text.trim, stdout.trim]
    continue if candidate.empty? or not candidate.starts_with?("{")
    case Json.parse(candidate)
      Ok(j):
        meta_json_out = j.to_text
        r1 = apply_meta_json(j, row_count, null_pct, quarantine, drift_psi, blk, adv, arts)
        row_count = r1.0
        null_pct = r1.1
        quarantine = r1.2
        drift_psi = r1.3
        blk = r1.4
        adv = r1.5
        arts = r1.6
        for line_item in j.list_at("stdout") or []
          case line_item
            Json.String(s):
              sub = s.trim
              if sub.starts_with?("{")
                case Json.parse(sub)
                  Ok(sj):
                    r2 = apply_meta_json(sj, row_count, null_pct, quarantine, drift_psi, blk, adv, arts)
                    row_count = r2.0
                    null_pct = r2.1
                    quarantine = r2.2
                    drift_psi = r2.3
                    blk = r2.4
                    adv = r2.5
                    arts = r2.6
                  Error(_): Unit
                end
              end
            Json.Null | Json.Boolean(_) | Json.Number(_) | Json.Array(_) | Json.Object(_): Unit
          end
        end
      Error(_): Unit
    end
  end
  ParsedObservations(
    row_count: row_count,
    null_rate_pct: null_pct,
    quarantine_rows: quarantine,
    drift_psi_txt: drift_psi,
    keel_blocking_alerts: blk.unique,
    keel_advisory_alerts: adv.unique,
    artifacts: arts.unique,
    meta_json: meta_json_out
  )
end

fn run_wrapped_command(
  cmd: Command,
  net: Network,
  env: Env,
  wrapper: List(Text),
  program: Text,
  args: List(Text),
  timeout_sec: Int
) : Result(Proc.ProcOutput, Text)
  Proc.run_proc(cmd, net, env, wrapper, program, args, timeout_sec)
end

fn parse_last_int_line(txt: Text) : Option(Int)
  lines = txt.lines.map(fn(l) l.trim end).filter(fn(l) not l.empty? end)
  case lines.last
    Some(last_l): last_l.to_int
    None: None
  end
end

fn parse_sqlite_pragma_cols(stdout: Text) : List(Text)
  var cols = []
  for raw_l in stdout.lines
    line = raw_l.trim
    continue if line.empty?
    parts = line.split("|")
    case parts.get(1)
      Some(cname) if not cname.trim.empty?: cols = cols.append(cname.trim)
      Some(_) | None: Unit
    end
  end
  cols
end

fn inspect_relation_stats(
  cmd: Command,
  net: Network,
  env: Env,
  wrapper: List(Text),
  uri: Text,
  _dialect: Text,
  target: Text
) : (Option(Int), List(Text))
  dial = Venv.dialect_from_uri(uri)
  if dial == "sqlite"
    case Venv.sqlite_path_from_uri(uri)
      Some(sq_path):
        cols_res = run_wrapped_command(
          cmd,
          net,
          env,
          wrapper,
          "sqlite3",
          [sq_path, "PRAGMA table_info(#{target});"],
          15
        )
        cols = case cols_res
          Ok(co) if co.status == 0: parse_sqlite_pragma_cols(co.stdout)
          Ok(_) | Error(_): []
        end
        return (None, []) if cols.empty?
        cnt_res = run_wrapped_command(
          cmd,
          net,
          env,
          wrapper,
          "sqlite3",
          [sq_path, "SELECT COUNT(*) FROM #{target};"],
          15
        )
        rc = case cnt_res
          Ok(cr) if cr.status == 0: parse_last_int_line(cr.stdout)
          Ok(_) | Error(_): None
        end
        (rc, cols)
      None: (None, [])
    end
  else
    helper = if dial == "duckdb": duckdb_helper_path(env) else: pg_helper_path(env)
    res = run_wrapped_command(
      cmd,
      net,
      env,
      wrapper,
      "python3",
      [helper, "inspect", "--uri", uri, "--target", target],
      20
    )
    case res
      Ok(out) if out.status == 0:
        case Json.parse(out.stdout.trim)
          Ok(j):
            if j.bool_at("exists") == Some(true)
              rc = j.int_at("row_count")
              var cols = []
              for item in j.list_at("columns") or []
                case item
                  Json.String(s): cols = cols.append(s)
                  Json.Null | Json.Boolean(_) | Json.Number(_) | Json.Array(_) | Json.Object(_): Unit
                end
              end
              (rc, cols)
            else
              (None, [])
            end
          Error(_): (None, [])
        end
      Ok(_) | Error(_): (None, [])
    end
  end
end

fn expand_dana_arg(raw: Text, now: Time, env: Env) : Text
  d_today = Date.from_time_utc(now)
  today_s = d_today.to_iso
  d30_s = case d_today.add_days(-30)
    Some(d): d.to_iso
    None: today_s
  end
  d365_s = case d_today.add_days(-365)
    Some(d): d.to_iso
    None: today_s
  end
  with_dates = raw.replace("$TODAY_MINUS_365D", d365_s).replace("$TODAY_MINUS_30D", d30_s).replace(
    "$TODAY",
    today_s
  )
  (expanded, _vars) = expand_env_vars(with_dates, env)
  expanded
end

fn build_dana_exec_args(
  rf: ReadFiles,
  m: Manifest,
  dbs: Map(Text, Text),
  env: Env,
  now: Time,
  file_path: Text,
  allow_tags: List(Text),
  dana_args: List(Text),
  is_stage?: Bool,
  partition_key: Option(Text)
) : List(Text)
  var args = [if is_stage?: "dry-run" else: "run", "--json"]
  case m.project.policy
    Some(pol): args = args.concat(["--policy", pol])
    None: Unit
  end
  case m.project.schema_lock
    Some(sl) if rf.exists?(sl): args = args.concat(["--schema-lock", sl])
    Some(_) | None: Unit
  end
  for (dn, du) in dbs.entries
    if not du.trim.empty? and not Venv.is_duckdb_uri?(du)
      args = args.concat(["--db", "#{dn}=#{du}"])
    end
  end
  if not allow_tags.empty? and not is_stage?
    args = args.concat(["--allow-export", allow_tags.join(",")])
  end
  args = args.append(file_path)
  var script_args = []
  for raw_a in dana_args
    exp_a = expand_dana_arg(raw_a, now, env).trim
    if not exp_a.empty?
      script_args = script_args.append(exp_a)
    end
  end
  if partition_key is Some(pv)
    script_args = script_args.concat(["--partition", pv])
  end
  if not script_args.empty?
    args = args.append("--").concat(script_args)
  end
  args
end

fn run_attached_checks(
  cmd: Command,
  net: Network,
  env: Env,
  m: Manifest,
  asset: AssetDef,
  wrapper: List(Text),
  run_id: Text,
  now_iso: Text,
  secrets: List(Text)
) : (Bool, List(CheckRecord))
  var all_blocking_ok = true
  var records = []
  for chk in asset.checks
    res = if chk.kind == "dana_test"
      src_file = case asset.kind
        DanaAsset(file: f, allow_export: _, dialect: _, args: _): f
        SqlAsset(file: f, dialect: _, db: _) | KeelAsset(tool: f, args: _) | CommandAsset(cmd: f) | SourceAsset(
          source_key: f,
          connector: _
        ): f
      end
      var targs = ["test"]
      case m.project.policy
        Some(p): targs = targs.concat(["--policy", p])
        None: Unit
      end
      targs = targs.append(src_file)
      run_wrapped_command(cmd, net, env, wrapper, m.project.dana_bin, targs, 120)
    else if chk.kind == "sqlkeel"
      case asset.kind
        SqlAsset(file: f, dialect: dialect, db: _):
          run_wrapped_command(
            cmd,
            net,
            env,
            wrapper,
            "sqlkeel",
            ["check", "--format", "json", "--dialect", dialect, f],
            60
          )
        DanaAsset(file: f, allow_export: _, dialect: _, args: _) | KeelAsset(tool: f, args: _) | CommandAsset(
          cmd: f
        ) | SourceAsset(source_key: f, connector: _):
          run_wrapped_command(cmd, net, env, wrapper, "sqlkeel", ["check", "--format", "json", f], 60)
      end
    else
      raw_cmd = (chk.cmd or "true").trim
      run_wrapped_command(cmd, net, env, wrapper, "sh", ["-c", raw_cmd], 120)
    end

    (passed, code, raw_summary) = case res
      Ok(out):
        if out.status == 0
          (true, 0, if out.stdout.trim.empty?: "passed" else: out.stdout.trim)
        else
          msg = if out.stderr.trim.empty?: out.stdout.trim else: out.stderr.trim
          (false, out.status, if msg.empty?: "exit #{out.status}" else: msg)
        end
      Error(ce): (false, 2, "command error: #{ce}")
    end
    clean_sum = Scrub.redact_secrets(Text.from_chars(raw_summary.chars.take(400)), secrets)
    if chk.blocking and not passed
      all_blocking_ok = false
    end
    records = records.append(
      CheckRecord(
        key: check_key(run_id, asset.key, chk.name),
        run_id: run_id,
        asset_key: asset.key,
        check_name: chk.name,
        kind: chk.kind,
        blocking: chk.blocking,
        passed: passed,
        exit_code: code,
        summary: clean_sum,
        details_json: Json.Object({"summary": Json.String(clean_sum)}).to_text,
        recorded_at: now_iso
      )
    )
  end
  (all_blocking_ok, records)
end

## Executes a single claimed wave step (with retry loop, Virtual Env SQL support,
## attached checks, anomaly guardrails, secret scrubbing, and alert dispatch on failure).
fn execute_step(
  files: Files,
  cmd: Command,
  net: Network,
  clock: Clock,
  env: Env,
  db_path: Text,
  m: Manifest,
  run_rec: RunRecord,
  step_rec: StepRunRecord
) : Result(StepExecSummary, Schema.StoreError)
  start_t = clock.now
  by_key = m.assets.map(fn(a) (a.key, a) end).to_map
  asset = try (by_key.get(step_rec.asset_key)).or_fail(
    Schema.RecordNotFound(kind: "asset", id: step_rec.asset_key)
  )
  profile = active_env_profile(m, run_rec.env_name)
  dbs = resolve_db_bindings(m, run_rec.env_name)
  wrapper = resolve_wrapper(m, run_rec.env_name)
  secrets = Scrub.collect_env_secrets(env, m.discovered_secret_vars)
  is_stage? = run_rec.mode == "stage"
  target_env_for_sql = if is_stage?
    rv = run_rec.virtual_env.trim
    if not rv.empty? and rv != "stage" and rv != profile.virtual_env
      rv
    else
      "stage_#{Text.from_chars(run_rec.id.chars.take(8))}"
    end
  else
    run_rec.virtual_env
  end

  var attempt = 0
  max_attempts = 1 + (if asset.retries > 0: asset.retries else: 0)
  var exec_ok = false
  var exit_code = 1
  var out_stdout = ""
  var out_stderr = ""
  var phys_tbl = None
  var binding_opt = None
  var diff_opt = None
  var parsed_rows = None

  var export_arts = []
  var meta_file = ".danaflow/runs/#{run_rec.id}_#{asset.key}.meta.json"
  _mk = files.make_folder(".danaflow/runs")

  while attempt < max_attempts and not exec_ok
    attempt += 1
    export_arts = []
    case asset.kind
      DanaAsset(file: file_path, allow_export: allow_tags, dialect: _, args: dana_args):
        args = build_dana_exec_args(
          files.read_only,
          m,
          dbs,
          env,
          start_t,
          file_path,
          allow_tags,
          dana_args,
          is_stage?,
          step_rec.partition_key
        )
        case run_wrapped_command(cmd, net, env, wrapper, m.project.dana_bin, args, asset.timeout_sec)
          Ok(out):
            exit_code = out.status
            exec_ok = out.status == 0
            out_stdout = out.stdout
            out_stderr = out.stderr
            if is_stage?
              diff_opt = Some(Diff.parse_dana_dry_run(asset.key, out.stdout))
            end
          Error(ce):
            exit_code = 2
            exec_ok = false
            out_stderr = "dana execution failed: #{ce}"
        end

      SqlAsset(file: file_path, dialect: dialect, db: db_name):
        sql_src = case files.read_only.read_text(file_path)
          Ok(t): t
          Error(fe):
            exit_code = 2
            out_stderr = "failed reading #{file_path}: #{fe}"
            ""
        end
        if not sql_src.empty?
          tbl_name = asset.target_table or asset.key
          fp8 = Text.from_chars(step_rec.fingerprint.chars.take(8))
          (_dname, uri) = first_db_uri(dbs, Some(db_name))
          uri_dial = Venv.dialect_from_uri(uri)
          eff_dial = if Venv.is_duckdb_uri?(uri)
            "duckdb"
          else if uri_dial == "postgres"
            "postgres"
          else if Venv.sqlite_path_from_uri(uri) is Some(_)
            "sqlite"
          else
            dialect.trim.ascii_lowercase
          end

          is_pq_mat = asset.materialization is Config.Parquet(
            path: _,
            partition_by: _,
            compression: _
          )
          if is_pq_mat and eff_dial != "duckdb"
            exit_code = 2
            exec_ok = false
            out_stderr = "asset '#{asset.key}' uses materialization='parquet' which requires a duckdb:// db binding (got '#{eff_dial}')"
          else
            (phys, stmts) = Venv.build_materialization_sql(
              tbl_name,
              fp8,
              target_env_for_sql,
              eff_dial,
              asset.materialization,
              sql_src,
              clock.now.to_text
            )
            target_view = Venv.env_view_name(target_env_for_sql, tbl_name, eff_dial)
            count_target = if is_pq_mat: target_view else: phys
            phys_tbl = Some(phys)
            binding_opt = Some(
              Venv.EnvBinding(
                asset_key: asset.key,
                target_table: tbl_name,
                physical_table: phys,
                fingerprint: step_rec.fingerprint,
                materialization: Config.materialization_tag(asset.materialization)
              )
            )
            sql_res = if eff_dial == "sqlite"
              sq_path = Venv.sqlite_path_from_uri(uri) or ".danaflow/warehouse.sqlite"
              batch = Venv.build_sqlite_runner_sql(stmts, count_target)
              run_wrapped_command(cmd, net, env, wrapper, "sqlite3", [sq_path, batch], asset.timeout_sec)
            else if eff_dial == "duckdb"
              duck_batch = Venv.build_duckdb_runner_sql(stmts, count_target, target_env_for_sql)
              run_wrapped_command(
                cmd,
                net,
                env,
                wrapper,
                "python3",
                [duckdb_helper_path(env), "exec", "--uri", uri, "--sql", duck_batch],
                asset.timeout_sec
              )
            else
              pg_batch = Venv.build_pg_runner_sql(stmts, count_target)
              run_wrapped_command(
                cmd,
                net,
                env,
                wrapper,
                "python3",
                [pg_helper_path(env), "exec", "--uri", uri, "--sql", pg_batch],
                asset.timeout_sec
              )
            end
            case sql_res
              Ok(out):
                exit_code = out.status
                exec_ok = out.status == 0
                out_stdout = out.stdout
                out_stderr = out.stderr
                parsed_rows = parse_last_int_line(out.stdout)
                if exec_ok and not is_stage?
                  case asset.export_parquet
                    Some(exp_path):
                      exp_res = run_wrapped_command(
                        cmd,
                        net,
                        env,
                        wrapper,
                        "python3",
                        [
                          duckdb_helper_path(env),
                          "export",
                          "--uri",
                          uri,
                          "--target",
                          target_view,
                          "--output",
                          exp_path
                        ],
                        asset.timeout_sec
                      )
                      case exp_res
                        Ok(eo) if eo.status == 0:
                          export_arts = export_arts.append(exp_path)
                        Ok(eo):
                          exec_ok = false
                          exit_code = if eo.status == 0: 1 else: eo.status
                          err_t = if eo.stderr.trim.empty?: eo.stdout.trim else: eo.stderr.trim
                          out_stderr = "#{out_stderr}\nexport_parquet failed: #{err_t}".trim
                        Error(ee):
                          exec_ok = false
                          exit_code = 2
                          out_stderr = "#{out_stderr}\nexport_parquet failed: #{ee}".trim
                      end
                    None: Unit
                  end
                end
                if is_stage? and exec_ok
                  prod_view = Venv.env_view_name(profile.virtual_env, tbl_name, eff_dial)
                  (live_before_rc, before_cols) = inspect_relation_stats(
                    cmd,
                    net,
                    env,
                    wrapper,
                    uri,
                    eff_dial,
                    prod_view
                  )
                  (live_after_rc, after_cols) = inspect_relation_stats(
                    cmd,
                    net,
                    env,
                    wrapper,
                    uri,
                    eff_dial,
                    count_target
                  )
                  hist = (try ControlPlane.list_observations(files.read_only, db_path, asset.key, 5)).first
                  before_rc = case live_before_rc
                    Some(_): live_before_rc
                    None:
                      case hist
                        Some(ho): ho.row_count
                        None: None
                      end
                  end
                  after_rc = parsed_rows or (live_after_rc or 0)
                  diff_opt = Some(
                    Diff.build_table_diff_summary(asset.key, before_rc, after_rc, before_cols, after_cols)
                  )
                end
              Error(ce):
                exit_code = 2
                exec_ok = false
                out_stderr = "SQL execution failed: #{ce}"
            end
          end
        end

      KeelAsset(tool: tool, args: kargs):
        full_args = if kargs.contains?("--format"): kargs else: kargs.concat(["--format", "json"])
        case run_wrapped_command(cmd, net, env, wrapper, tool, full_args, asset.timeout_sec)
          Ok(out):
            exit_code = out.status
            exec_ok = out.status == 0
            out_stdout = out.stdout
            out_stderr = out.stderr
          Error(ce):
            exit_code = 2
            exec_ok = false
            out_stderr = "keel tool #{tool} failed: #{ce}"
        end

      CommandAsset(cmd: cmd_str):
        if is_stage?
          exit_code = 0
          exec_ok = true
          out_stdout = "{\"stage\":\"dry_run_command_skipped\",\"cmd\":#{Json.String(cmd_str).to_text}}"
        else
          exports = [
            "export DANAFLOW_ENV=#{run_rec.env_name}",
            "export DANAFLOW_ASSET=#{asset.key}",
            "export DANAFLOW_RUN_ID=#{run_rec.id}",
            "export DANAFLOW_META_FILE=#{meta_file}"
          ].join("; ")
          full_sh = "#{exports}; #{cmd_str}"
          case run_wrapped_command(cmd, net, env, wrapper, "sh", ["-c", full_sh], asset.timeout_sec)
            Ok(out):
              exit_code = out.status
              exec_ok = out.status == 0
              out_stdout = out.stdout
              out_stderr = out.stderr
            Error(ce):
              exit_code = 2
              exec_ok = false
              out_stderr = "shell command failed: #{ce}"
          end
        end

      SourceAsset(source_key: sk, connector: _):
        stage_opt = if is_stage?: Some(target_env_for_sql) else: None
        case Ingest.sync_source(
          files,
          cmd,
          net,
          clock,
          env,
          m,
          sk,
          false,
          stage_opt,
          run_rec.id,
          "executor"
        )
          Ok(sres):
            exit_code = 0
            exec_ok = true
            phys_tbl = Some(sres.relation)
            parsed_rows = Some(sres.row_count)
            binding_opt = Some(
              Venv.EnvBinding(
                asset_key: asset.key,
                target_table: asset.target_table or asset.key,
                physical_table: sres.relation,
                fingerprint: step_rec.fingerprint,
                materialization: "table"
              )
            )
            out_stdout = Json.Object({
              "ok": Json.Boolean(true),
              "source_key": Json.String(sres.source_key),
              "relation": Json.String(sres.relation),
              "row_count": Json.int(sres.row_count),
              "rows_loaded": Json.int(sres.rows_loaded),
              "quarantine_rows": Json.int(sres.quarantine_rows),
              "drift_policy": Json.String(sres.drift_policy)
            }).to_text
            if is_stage?
              diff_opt = Some(
                Diff.build_table_diff_summary(
                  asset.key,
                  sres.before_row_count,
                  sres.after_row_count,
                  sres.before_columns,
                  sres.after_columns
                )
              )
            end
          Error(se):
            exit_code = 1
            exec_ok = false
            out_stderr = se
        end
    end
  end

  meta_file_txt = case files.read_only.read_text(meta_file)
    Ok(t): t
    Error(_): ""
  end
  obs_parsed = parse_meta_observations(out_stdout, meta_file_txt)
  final_row_count = case parsed_rows
    Some(pr): Some(pr)
    None: obs_parsed.row_count
  end

  finish_t = clock.now
  dur_ms_raw = (finish_t - start_t).in_milliseconds
  dur_ms = if dur_ms_raw < 1: 1 else: dur_ms_raw

  (checks_ok, check_recs) = if exec_ok
    run_attached_checks(cmd, net, env, m, asset, wrapper, run_rec.id, finish_t.to_text, secrets)
  else
    (false, [])
  end

  past_obs = try ControlPlane.list_observations(files.read_only, db_path, asset.key, 14)
  hist_rows = past_obs.filter_map(fn(o) o.row_count end)
  hist_durs = past_obs.map(fn(o) o.duration_ms end)
  anom = Anomaly.evaluate_observation(
    asset.guards,
    final_row_count,
    obs_parsed.null_rate_pct,
    dur_ms,
    hist_rows,
    hist_durs
  )

  all_blocking = obs_parsed.keel_blocking_alerts.concat(anom.blocking_alerts).unique
  all_advisory = obs_parsed.keel_advisory_alerts.concat(anom.advisory_alerts).unique
  overall_ok = exec_ok and checks_ok and anom.passed and obs_parsed.keel_blocking_alerts.empty?
  scrubbed_out = Scrub.redact_lines(out_stdout.lines.take(80), secrets)
  scrubbed_err = Scrub.redact_lines(
    out_stderr.lines.concat(all_blocking).concat(all_advisory).take(80),
    secrets
  )

  all_arts = asset.artifacts.concat(obs_parsed.artifacts).concat(export_arts).unique
  (next_run, next_step) = try ControlPlane.complete_step_run(
    files,
    db_path,
    clock,
    step_rec.key,
    overall_ok,
    exit_code,
    dur_ms,
    phys_tbl,
    scrubbed_out,
    scrubbed_err,
    obs_parsed.meta_json,
    final_row_count,
    obs_parsed.null_rate_pct,
    obs_parsed.quarantine_rows,
    obs_parsed.drift_psi_txt,
    all_arts,
    all_blocking,
    all_advisory,
    check_recs
  )

  if not overall_ok
    reason = if not exec_ok
      "step exited with #{exit_code}: #{scrubbed_err.first or "error"}"
    else if not checks_ok
      "blocking asset check failed"
    else
      all_blocking.join("; ")
    end
    _alt = Alerts.dispatch_failure_alert(
      files,
      db_path,
      net,
      clock,
      profile.alert_webhook,
      m.project.name,
      run_rec.id,
      asset.key,
      "FAILED",
      reason,
      secrets
    )
  end

  if overall_ok and not is_stage?
    case binding_opt
      Some(bnd):
        _snap = ControlPlane.record_virtual_env_snapshot(
          files,
          db_path,
          clock,
          run_rec.virtual_env,
          [bnd],
          None,
          "danaflow-worker"
        )
      None: Unit
    end
  end

  Ok(
    StepExecSummary(
      run_rec: next_run,
      step_rec: next_step,
      diff_opt: diff_opt,
      binding_opt: binding_opt
    )
  )
end

fn uses_duckdb?(m: Manifest) : Bool
  env_uses = m.envs.values.any?(
    fn(ep) ep.db_bindings.values.any?(fn(u) Venv.is_duckdb_uri?(u) end) end
  )
  asset_uses = m.assets.any?(fn(a)
    case a.kind
      SqlAsset(file: _, dialect: d, db: _): d.trim.ascii_lowercase == "duckdb"
      DanaAsset(file: _, allow_export: _, dialect: d, args: _): d.trim.ascii_lowercase == "duckdb"
      SourceAsset(source_key: _, connector: c): c.trim.ascii_lowercase == "parquet"
      KeelAsset(tool: _, args: _) | CommandAsset(cmd: _): false
    end or (
      a.materialization is Config.Parquet(path: _, partition_by: _, compression: _)
    )
  end)
  src_uses = m.sources.any?(fn(s)
    s.connector == "parquet" or s.format == "parquet" or Venv.is_duckdb_uri?(s.source_uri or "")
  end)
  env_uses or asset_uses or src_uses
end

## Runs static pre-flight diagnostics (`danaflow doctor`): TOML validation, DAG cycles,
## `dana check --policy`, `sqlkeel check`, and DuckDB runtime health when configured.
fn doctor_report(rf: ReadFiles, cmd: Command, net: Network, env: Env, m: Manifest) : Json
  dag_res = Dag.plan_execution(rf, m, {}, [], None, false)
  (dag_ok, dag_errs, topo) = case dag_res
    Ok(p): (true, [], p.topo_order)
    Error(de): (false, [Dag.dag_err_text(de)], m.assets.map(fn(a) a.key end))
  end
  (intrs, _graph) = Introspect.build_lineage_graph(rf, cmd, net, env, m, topo)
  var issues = dag_errs
  var asset_health = []
  for a in m.assets
    case intrs.get(a.key)
      Some(ir):
        if not ir.policy_ok
          for d in ir.diagnostics
            issues = issues.append("#{a.key}: #{d}")
          end
        end
        asset_health = asset_health.append(
          Json.Object({
            "asset": Json.String(a.key),
            "kind": Json.String(Config.asset_kind_tag(a.kind)),
            "policy_ok": Json.Boolean(ir.policy_ok),
            "privacy_tags": ir.privacy_tags.to_json,
            "diagnostics": ir.diagnostics.to_json
          })
        )
      None: Unit
    end
  end
  duck_info_opt = if uses_duckdb?(m)
    case run_wrapped_command(cmd, net, env, [], "python3", [duckdb_helper_path(env), "health"], 20)
      Ok(ho) if ho.status == 0:
        case Json.parse(ho.stdout.trim)
          Ok(hj): Some(hj)
          Error(_):
            Some(Json.Object({"ok": Json.Boolean(true), "engine": Json.String("duckdb")}))
        end
      Ok(ho):
        msg = if ho.stderr.trim.empty?: ho.stdout.trim else: ho.stderr.trim
        issues = issues.append("duckdb: #{msg}")
        Some(Json.Object({"ok": Json.Boolean(false), "error": Json.String(msg)}))
      Error(he):
        issues = issues.append("duckdb: #{he}")
        Some(Json.Object({"ok": Json.Boolean(false), "error": Json.String("#{he}")}))
    end
  else
    None
  end
  var obj = {
    "ok": Json.Boolean(dag_ok and issues.empty?),
    "project": Json.String(m.project.name),
    "asset_count": Json.int(m.assets.size),
    "issues": issues.to_json,
    "assets": Json.Array(asset_health)
  }
  case duck_info_opt
    Some(di): obj = obj.set("duckdb", di)
    None: Unit
  end
  Json.Object(obj)
end

## Synthesizes the doctor report JSON from cached MoDB `AssetRecord`s + live `Dag.plan_execution`
## without spawning subprocesses for HTTP/MCP dashboard renders.
fn doctor_report_from_cached(rf: ReadFiles, m: Manifest, stored: List(AssetRecord)) : Json
  dag_res = Dag.plan_execution(rf, m, {}, [], None, false)
  (dag_ok, dag_errs) = case dag_res
    Ok(_p): (true, [])
    Error(de): (false, [Dag.dag_err_text(de)])
  end
  by_key = stored.map(fn(a) (a.key, a) end).to_map
  var issues = dag_errs
  var asset_health = []
  for a in m.assets
    case by_key.get(a.key)
      Some(rec):
        if not rec.policy_ok
          for d in rec.diagnostics
            issues = issues.append("#{a.key}: #{d}")
          end
        end
        asset_health = asset_health.append(
          Json.Object({
            "asset": Json.String(a.key),
            "kind": Json.String(Config.asset_kind_tag(a.kind)),
            "policy_ok": Json.Boolean(rec.policy_ok),
            "privacy_tags": rec.privacy_tags.to_json,
            "diagnostics": rec.diagnostics.to_json
          })
        )
      None:
        asset_health = asset_health.append(
          Json.Object({
            "asset": Json.String(a.key),
            "kind": Json.String(Config.asset_kind_tag(a.kind)),
            "policy_ok": Json.Boolean(true),
            "privacy_tags": a.tags.to_json,
            "diagnostics": Json.Array([])
          })
        )
    end
  end
  Json.Object({
    "ok": Json.Boolean(dag_ok and issues.empty?),
    "project": Json.String(m.project.name),
    "asset_count": Json.int(m.assets.size),
    "issues": issues.to_json,
    "assets": Json.Array(asset_health)
  })
end

test "parse_meta_observations captures driftkeel PSI and auditkeel verdicts cleanly"
  drift_json = "{\"tool\":\"driftkeel\",\"version\":\"0.1.0\",\"current_rows\":50,\"verdict\":\"drift\",\"features_drifted\":1,\"max_psi\":12.4339}"
  d_obs = parse_meta_observations(drift_json, "")
  assert d_obs.row_count == Some(50)
  assert d_obs.drift_psi_txt == Some("12.4339")
  assert d_obs.keel_blocking_alerts.size == 1
  assert (d_obs.keel_blocking_alerts.first or "").contains?("max_psi=12.4339")

  audit_fail = "{\"tool\":\"auditkeel\",\"status\":\"fail\",\"findings\":[{\"message\":\"join fanout\"}]}"
  a_fail = parse_meta_observations(audit_fail, "")
  assert a_fail.keel_blocking_alerts == ["auditkeel: status=fail, findings=1"]

  audit_pass = "{\"tool\":\"auditkeel\",\"status\":\"pass\",\"findings\":[]}"
  a_pass = parse_meta_observations(audit_pass, "")
  assert a_pass.keel_blocking_alerts.empty?
  assert a_pass.keel_advisory_alerts.empty?
end

test "build_dana_exec_args skips duckdb bindings, skips missing schema_lock, and expands date args"
  toml_txt = """
  [project]
  name = "dana-exec-test"
  policy = "dana/dana.policy"
  schema_lock = "dana/schema.lock"

  [env.local]
  db = { Lake = "postgresql://127.0.0.1:5432/wts", Analytics = "duckdb://.danaflow/a.duckdb" }

  [asset.ladder]
  dana = "dana/backtest_ladder.dana"
  args = ["$TODAY", "$TODAY_MINUS_30D", "$TODAY_MINUS_365D"]
  """
  m = case parse_manifest_text(toml_txt, Env.of({}))
    Ok(v): v
    Error(_): stop "manifest parse"
  end
  dbs = resolve_db_bindings(m, "local")
  t0 = Time.parse("2026-11-29T12:00:00Z") or stop "t0"

  files_no_lock = Files.in_memory({"dana/dana.policy": "version 1\n"})
  args_no_lock = build_dana_exec_args(
    files_no_lock.read_only,
    m,
    dbs,
    Env.of({}),
    t0,
    "dana/backtest_ladder.dana",
    ["ferpa"],
    ["$TODAY", "$TODAY_MINUS_30D", "$TODAY_MINUS_365D"],
    false,
    None
  )
  assert args_no_lock == [
    "run",
    "--json",
    "--policy",
    "dana/dana.policy",
    "--db",
    "Lake=postgresql://127.0.0.1:5432/wts",
    "--allow-export",
    "ferpa",
    "dana/backtest_ladder.dana",
    "--",
    "2026-11-29",
    "2026-10-30",
    "2025-11-29"
  ]

  files_with_lock = Files.in_memory({"dana/dana.policy": "version 1\n", "dana/schema.lock": "# lock\n"})
  args_with_lock = build_dana_exec_args(
    files_with_lock.read_only,
    m,
    dbs,
    Env.of({}),
    t0,
    "dana/backtest_ladder.dana",
    [],
    ["$TODAY"],
    true,
    Some("2026SP")
  )
  assert args_with_lock == [
    "dry-run",
    "--json",
    "--policy",
    "dana/dana.policy",
    "--schema-lock",
    "dana/schema.lock",
    "--db",
    "Lake=postgresql://127.0.0.1:5432/wts",
    "dana/backtest_ladder.dana",
    "--",
    "2026-11-29",
    "--partition",
    "2026SP"
  ]
end
