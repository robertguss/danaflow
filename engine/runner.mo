## Shared orchestration runner unifying HTTP UI, background jobs, MCP server, and CLI.
module Engine.Runner
expose LiveRunResult(..),
manifest_path,
env_name_from_env,
pid_epoch,
resolve_db_uri_and_dialect,
load_and_sync,
preview_plan,
run_pipeline_in_venv,
run_pipeline_sync,
queue_and_broadcast,
promote_world_live,
rollback_env_live,
preview_asset_data,
trigger_sensor_if_due,
run_cron_scheduler_tick,
run_worker_tick,
build_lineage_payload,
is_safe_lakehouse_path?,
export_asset_parquet,
inspect_parquet_path

use Arvo.Live
use Command
use Engine.Contracts
use Engine.Cron
use Engine.Dag{ExecutionPlan}
use Engine.Diff
use Engine.Executor
use Engine.Introspect
use Engine.Metrics
use Engine.Proc
use Engine.Scrub
use Engine.Venv{EnvBinding}
use Http
use Json
use Manifest.Config{
  AssetKind,
  Manifest,
  active_env_profile,
  resolve_db_bindings,
  resolve_wrapper
}
use Store.ControlPlane
use Store.Schema{
  AssetRecord,
  RunRecord,
  ScheduleRuntimeRecord,
  StageWorldMeta,
  StepRunRecord,
  VirtualEnvSnapshot,
  db_path
}

struct LiveRunResult
  run_rec: RunRecord
  steps: List(StepRunRecord)
  world_opt: Option(StageWorldMeta)
  diffs: List(Diff.AssetDiffSummary)
end

## Resolves active manifest path (`DANAFLOW_MANIFEST` or `"danaflow.toml"`).
fn manifest_path(env: Env) : Text
  raw = (env.get("DANAFLOW_MANIFEST") or "").trim
  if raw.empty?: "danaflow.toml" else: raw
end

## Resolves active environment name (`DANAFLOW_ENV` or `"local"`).
fn env_name_from_env(env: Env) : Text
  raw = (env.get("DANAFLOW_ENV") or "").trim
  if raw.empty?: "local" else: raw
end

## Identifies the active process/container epoch for Render restart reconciliation.
fn pid_epoch(env: Env) : Text
  raw = (env.get("DANAFLOW_PID_EPOCH") or (env.get("RENDER_INSTANCE_ID") or "local_epoch")).trim
  if raw.empty?: "local_epoch" else: raw
end

## Returns primary DB `(uri, dialect)` for Virtual Environment DDL execution.
fn resolve_db_uri_and_dialect(m: Manifest, env_name: Text) : (Text, Text)
  dbs = resolve_db_bindings(m, env_name)
  uri = case dbs.entries.first
    Some((_, u)): u
    None: "sqlite://.danaflow/warehouse.sqlite"
  end
  (uri, Venv.dialect_from_uri(uri))
end

fn ensure_dot_danaflow(files: Files) : Unit
  _mk = files.make_folder(".danaflow")
  _mk2 = files.make_folder(".danaflow/runs")
  Unit
end

## Loads manifest, builds/plans DAG + column/privacy introspection, and syncs MoDB ledger.
fn load_and_sync(
  files: Files,
  cmd: Command,
  net: Network,
  clock: Clock,
  env: Env,
  introspect?: Bool,
  principal: Text
) : Result((Manifest, ExecutionPlan, List(AssetRecord), Introspect.ColumnLineageGraph), Text)
  ensure_dot_danaflow(files)
  mpath = manifest_path(env)
  dbp = db_path(env)
  m = try Config.load_manifest(files.read_only, mpath, env).map_error(
    fn(e) Config.config_err_text(e) end
  )
  prev_state = try ControlPlane.last_state_map(files.read_only, dbp).map_error(
    fn(e) Schema.store_err_text(e) end
  )
  plan = try Dag.plan_execution(files.read_only, m, prev_state, [], None, false).map_error(
    fn(e) Dag.dag_err_text(e) end
  )
  (intr_map, graph) = if introspect?
    Introspect.build_lineage_graph(files.read_only, cmd, net, env, m, plan.topo_order)
  else
    ({}, Introspect.ColumnLineageGraph(edges: [], assets_columns: {}))
  end
  synced = try ControlPlane.sync_manifest(files, dbp, clock, m, plan, intr_map, principal).map_error(
    fn(e) Schema.store_err_text(e) end
  )
  Ok((m, plan, synced, graph))
end

## Computes an offline execution plan without mutating assets or running commands.
fn preview_plan(
  rf: ReadFiles,
  env: Env,
  selectors: List(Text),
  from_asset: Option(Text),
  stale_only?: Bool
) : Result((Manifest, ExecutionPlan), Text)
  mpath = manifest_path(env)
  dbp = db_path(env)
  m = try Config.load_manifest(rf, mpath, env).map_error(fn(e) Config.config_err_text(e) end)
  prev_state = try ControlPlane.last_state_map(rf, dbp).map_error(
    fn(e) Schema.store_err_text(e) end
  )
  plan = try Dag.plan_execution(rf, m, prev_state, selectors, from_asset, stale_only?).map_error(
    fn(e) Dag.dag_err_text(e) end
  )
  Ok((m, plan))
end

fn publish_reload(net: Network, env: Env, only_props: List(Text)) : Unit
  port = (env.get("MO_SERVE_PORT") or "").trim
  return Unit if port.empty?
  pinned = net.allow_hosts(["127.0.0.1:#{port}"])
  payload = Live.reload_signal_json(only_props, Some("worker"))
  _r = Http.post("http://127.0.0.1:#{port}/internal/sse-publish")
    .json(payload)
    .within(2.seconds)
    .send(pinned)
  Unit
end

## Synchronously executes all selected topological waves with an optional named Stage
## Virtual Environment (e.g. `pr_42` for CI PR impact checks).
fn run_pipeline_in_venv(
  files: Files,
  cmd: Command,
  net: Network,
  clock: Clock,
  rng: SecureRandom,
  env: Env,
  selectors: List(Text),
  from_asset: Option(Text),
  stale_only?: Bool,
  partition_opt: Option(Text),
  stage?: Bool,
  stage_label: Text,
  stage_venv_opt: Option(Text),
  trigger: Text,
  principal: Text
) : Result(LiveRunResult, Text)
  ensure_dot_danaflow(files)
  mpath = manifest_path(env)
  dbp = db_path(env)
  env_name = env_name_from_env(env)
  m = try Config.load_manifest(files.read_only, mpath, env).map_error(
    fn(e) Config.config_err_text(e) end
  )
  prev_state = try ControlPlane.last_state_map(files.read_only, dbp).map_error(
    fn(e) Schema.store_err_text(e) end
  )
  plan = try Dag.plan_execution(
    files.read_only,
    m,
    prev_state,
    selectors,
    from_asset,
    stale_only?
  ).map_error(fn(e) Dag.dag_err_text(e) end)

  full_plan = try Dag.plan_execution(files.read_only, m, prev_state, [], None, false).map_error(
    fn(e) Dag.dag_err_text(e) end
  )
  (intr_map, _) = Introspect.build_lineage_graph(files.read_only, cmd, net, env, m, full_plan.topo_order)
  _synced = try ControlPlane.sync_manifest(files, dbp, clock, m, full_plan, intr_map, principal)
    .map_error(fn(e) Schema.store_err_text(e) end)

  if plan.selected.empty?
    return Error("no assets matched selection (everything may already be fresh)")
  end

  prof = active_env_profile(m, env_name)
  venv_name = if stage?
    case stage_venv_opt
      Some(hv) if not hv.trim.empty?: hv.trim
      Some(_) | None: "stage"
    end
  else
    prof.virtual_env
  end
  run_mode = if stage?: "stage" else: "live"

  # Queue run first so stage world knows its run_id
  (q_run, _q_steps) = try ControlPlane.queue_run(
    files,
    dbp,
    clock,
    rng,
    m,
    plan,
    trigger,
    env_name,
    venv_name,
    run_mode,
    None,
    partition_opt,
    pid_epoch(env),
    principal
  ).map_error(fn(e) Schema.store_err_text(e) end)

  world_opt = if stage?
    wm = try ControlPlane.fork_stage_world(
      files,
      dbp,
      clock,
      rng,
      if stage_label.trim.empty?: "Stage #{q_run.id}" else: stage_label.trim,
      venv_name,
      q_run.id,
      principal
    ).map_error(fn(e) Schema.store_err_text(e) end)
    Some(wm)
  else
    None
  end

  var diffs = []
  var bindings = []
  var last_run = q_run

  while true
    claimed = try ControlPlane.claim_next_ready_steps(files, dbp, clock, m.project.max_parallel)
      .map_error(fn(e) Schema.store_err_text(e) end)
    # Filter to steps belonging to q_run so sync call stays scoped cleanly
    mine = claimed.filter(fn(pair) pair.0.id == q_run.id end)
    break if mine.empty?
    for (r_item, s_item) in mine
      exec_sum = try Executor.execute_step(files, cmd, net, clock, env, dbp, m, r_item, s_item)
        .map_error(fn(e) Schema.store_err_text(e) end)
      last_run = exec_sum.run_rec
      case exec_sum.diff_opt
        Some(df): diffs = diffs.append(df)
        None: Unit
      end
      case exec_sum.binding_opt
        Some(bnd): bindings = bindings.append(bnd)
        None: Unit
      end
    end
  end

  case world_opt
    Some(wm):
      diff_json = diffs.to_json.to_text
      bnd_json = bindings.to_json.to_text
      _rec = try ControlPlane.stage_record_diff(
        files,
        dbp,
        clock,
        wm.world_id,
        wm.label,
        diff_json,
        bnd_json
      ).map_error(fn(e) Schema.store_err_text(e) end)
    None: Unit
  end

  final_steps = try ControlPlane.list_step_runs(files.read_only, dbp, last_run.id).map_error(
    fn(e) Schema.store_err_text(e) end
  )
  final_world = case world_opt
    Some(wm):
      case ControlPlane.get_world_meta(files.read_only, dbp, wm.world_id)
        Ok(Some(got)): Some(got)
        Ok(None) | Error(_): Some(wm)
      end
    None: None
  end
  publish_reload(net, env, [])
  Ok(LiveRunResult(run_rec: last_run, steps: final_steps, world_opt: final_world, diffs: diffs))
end

## Synchronously executes all selected topological waves (used by CLI `materialize`, `backfill`,
## and synchronous `--stage` / MCP stage testing).
fn run_pipeline_sync(
  files: Files,
  cmd: Command,
  net: Network,
  clock: Clock,
  rng: SecureRandom,
  env: Env,
  selectors: List(Text),
  from_asset: Option(Text),
  stale_only?: Bool,
  partition_opt: Option(Text),
  stage?: Bool,
  stage_label: Text,
  trigger: Text,
  principal: Text
) : Result(LiveRunResult, Text)
  run_pipeline_in_venv(
    files,
    cmd,
    net,
    clock,
    rng,
    env,
    selectors,
    from_asset,
    stale_only?,
    partition_opt,
    stage?,
    stage_label,
    None,
    trigger,
    principal
  )
end

## Queues an asynchronous background run executed by `job "worker"` and notifies SSE clients.
fn queue_and_broadcast(
  files: Files,
  cmd: Command,
  net: Network,
  clock: Clock,
  rng: SecureRandom,
  env: Env,
  selectors: List(Text),
  from_asset: Option(Text),
  stale_only?: Bool,
  partition_opt: Option(Text),
  trigger: Text,
  principal: Text
) : Result(RunRecord, Text)
  ensure_dot_danaflow(files)
  dbp = db_path(env)
  env_name = env_name_from_env(env)
  (m, _, _, _) = try load_and_sync(files, cmd, net, clock, env, false, principal)
  prev_state = try ControlPlane.last_state_map(files.read_only, dbp).map_error(
    fn(e) Schema.store_err_text(e) end
  )
  plan = try Dag.plan_execution(
    files.read_only,
    m,
    prev_state,
    selectors,
    from_asset,
    stale_only?
  ).map_error(fn(e) Dag.dag_err_text(e) end)
  return Error("no assets matched selection") if plan.selected.empty?
  prof = active_env_profile(m, env_name)
  (r, _steps) = try ControlPlane.queue_run(
    files,
    dbp,
    clock,
    rng,
    m,
    plan,
    trigger,
    env_name,
    prof.virtual_env,
    "live",
    None,
    partition_opt,
    pid_epoch(env),
    principal
  ).map_error(fn(e) Schema.store_err_text(e) end)
  publish_reload(net, env, [])
  Ok(r)
end

fn execute_promote_sql(
  cmd: Command,
  net: Network,
  env: Env,
  m: Manifest,
  env_name: Text,
  target_env: Text,
  bindings: List(EnvBinding)
) : Result(Unit, Text)
  return Ok(Unit) if bindings.empty?
  wrapper = resolve_wrapper(m, env_name)
  (uri, dialect) = resolve_db_uri_and_dialect(m, env_name)
  stmts = Venv.build_promote_sql(target_env, bindings, dialect)
  sql_txt = stmts.join("\n")
  res = if dialect == "sqlite"
    sq_path = Venv.sqlite_path_from_uri(uri) or ".danaflow/warehouse.sqlite"
    Proc.run_proc(cmd, net, env, wrapper, "sqlite3", [sq_path, sql_txt], 30)
  else if dialect == "duckdb"
    Proc.run_proc(
      cmd,
      net,
      env,
      wrapper,
      "python3",
      [Executor.duckdb_helper_path(env), "exec", "--uri", uri, "--sql", sql_txt],
      30
    )
  else
    Proc.run_proc(
      cmd,
      net,
      env,
      wrapper,
      "python3",
      [Executor.pg_helper_path(env), "exec", "--uri", uri, "--sql", sql_txt],
      30
    )
  end
  case res
    Ok(out):
      if out.status == 0: Ok(Unit) else: Error("SQL view promotion failed: #{out.stderr}")
    Error(ce): Error("failed executing view swap: #{ce}")
  end
end

## Atomically promotes a Speculative Stage World into `target_env` (`prod`) in both DB views & MoDB.
fn promote_world_live(
  files: Files,
  cmd: Command,
  net: Network,
  clock: Clock,
  env: Env,
  world_id: Text,
  target_env: Text,
  principal: Text
) : Result(VirtualEnvSnapshot, Text)
  dbp = db_path(env)
  env_name = env_name_from_env(env)
  m = try Config.load_manifest(files.read_only, manifest_path(env), env).map_error(
    fn(e) Config.config_err_text(e) end
  )
  wm = try (try ControlPlane.get_world_meta(files.read_only, dbp, world_id).map_error(
    fn(e) Schema.store_err_text(e) end
  )).or_fail("world '#{world_id}' not found")
  bindings = case Json.decode[List(EnvBinding)](wm.bindings_json.bytes)
    Ok(bs): bs
    Error(_): []
  end
  try execute_promote_sql(cmd, net, env, m, env_name, target_env, bindings)
  (snap, _lres) = try ControlPlane.land_and_promote_world(
    files,
    dbp,
    clock,
    world_id,
    target_env,
    wm.bindings_json,
    principal
  ).map_error(fn(e) Schema.store_err_text(e) end)
  publish_reload(net, env, [])
  Ok(snap)
end

## Atomically rolls `env_name_target` (`prod`) views back to historical snapshot `version`.
fn rollback_env_live(
  files: Files,
  cmd: Command,
  net: Network,
  clock: Clock,
  env: Env,
  env_name_target: Text,
  target_version: Int,
  principal: Text
) : Result(VirtualEnvSnapshot, Text)
  dbp = db_path(env)
  env_name = env_name_from_env(env)
  m = try Config.load_manifest(files.read_only, manifest_path(env), env).map_error(
    fn(e) Config.config_err_text(e) end
  )
  snaps = try ControlPlane.list_virtual_envs(files.read_only, dbp).map_error(
    fn(e) Schema.store_err_text(e) end
  )
  chosen = try snaps.find(
    fn(v) v.env_name == env_name_target and v.version == target_version end
  ).or_fail("virtual env #{env_name_target} v#{target_version} not found")
  bindings = case Json.decode[List(EnvBinding)](chosen.bindings_json.bytes)
    Ok(bs): bs
    Error(_): []
  end
  try execute_promote_sql(cmd, net, env, m, env_name, env_name_target, bindings)
  rb = try ControlPlane.rollback_virtual_env(
    files,
    dbp,
    clock,
    env_name_target,
    target_version,
    principal
  ).map_error(fn(e) Schema.store_err_text(e) end)
  publish_reload(net, env, [])
  Ok(rb)
end

fn preview_sql_relation(
  cmd: Command,
  net: Network,
  env: Env,
  uri: Text,
  dialect: Text,
  vname: Text
) : Result(Json, Text)
  q = "SELECT * FROM #{vname} LIMIT 25;"
  eff_dial = Venv.dialect_from_uri(uri)
  proc_res = if eff_dial == "sqlite"
    sq_path = Venv.sqlite_path_from_uri(uri) or ".danaflow/warehouse.sqlite"
    Proc.run_proc(cmd, net, env, [], "sqlite3", ["-json", sq_path, q], 10)
  else if eff_dial == "duckdb"
    Proc.run_proc(
      cmd,
      net,
      env,
      [],
      "python3",
      [Executor.duckdb_helper_path(env), "query-json", "--uri", uri, "--sql", q],
      20
    )
  else
    Proc.run_proc(
      cmd,
      net,
      env,
      [],
      "python3",
      [Executor.pg_helper_path(env), "query-json", "--uri", uri, "--sql", q],
      15
    )
  end
  case proc_res
    Ok(out) if out.status == 0:
      rows_j = case Json.parse(out.stdout)
        Ok(j): j
        Error(_): Json.Array([])
      end
      Ok(Json.Object({"view": Json.String(vname), "dialect": Json.String(dialect), "rows": rows_j}))
    Ok(out):
      Ok(
        Json.Object({
          "view": Json.String(vname),
          "dialect": Json.String(dialect),
          "rows": Json.Array([]),
          "note": Json.String(out.stderr)
        })
      )
    Error(ce):
      Ok(
        Json.Object({
          "view": Json.String(vname),
          "dialect": Json.String(dialect),
          "rows": Json.Array([]),
          "note": Json.String("#{ce}")
        })
      )
  end
end

## Returns bounded, read-only SQL preview rows (or CSV artifact sample) for an asset.
fn preview_asset_data(
  rf: ReadFiles,
  cmd: Command,
  net: Network,
  env: Env,
  asset_key: Text
) : Result(Json, Text)
  m = try Config.load_manifest(rf, manifest_path(env), env).map_error(
    fn(e) Config.config_err_text(e) end
  )
  asset = try m.assets.find(fn(a) a.key == asset_key end).or_fail("asset '#{asset_key}' not found")
  env_name = env_name_from_env(env)
  prof = active_env_profile(m, env_name)
  (uri, dialect) = Metrics.resolve_asset_db(m, asset, env_name)

  case asset.kind
    SqlAsset(file: _, dialect: _, db: _):
      tbl = asset.target_table or asset.key
      vname = Venv.env_view_name(prof.virtual_env, tbl, dialect)
      preview_sql_relation(cmd, net, env, uri, dialect, vname)
    SourceAsset(source_key: _, connector: _):
      tbl = asset.target_table or asset.key
      vname = if dialect == "postgres" and tbl.contains?(".") and prof.virtual_env == "prod"
        tbl
      else
        Venv.env_view_name(prof.virtual_env, tbl, dialect)
      end
      preview_sql_relation(cmd, net, env, uri, dialect, vname)
    DanaAsset(file: _, allow_export: _, dialect: _, args: _) | KeelAsset(tool: _, args: _) | CommandAsset(cmd: _):
      Ok(Json.Object({
        "asset": Json.String(asset.key),
        "artifacts": asset.artifacts.to_json,
        "rows": Json.Array([]),
        "note": Json.String("Inspect structured observations, explain plan, or open in DanaBook")
      }))
  end
end

## Evaluates whether a sensor has new files/trigger changes and queues targets when due.
fn trigger_sensor_if_due(
  files: Files,
  cmd: Command,
  net: Network,
  clock: Clock,
  rng: SecureRandom,
  env: Env,
  srec: ScheduleRuntimeRecord
) : Result(Option(RunRecord), Text)
  return Ok(None) if not srec.enabled
  m = try Config.load_manifest(files.read_only, manifest_path(env), env).map_error(
    fn(e) Config.config_err_text(e) end
  )
  dbp = db_path(env)
  sdef_opt = m.sensors.find(fn(s) s.name == srec.name end)
  sdef = case sdef_opt
    Some(sd): sd
    None: return Ok(None)
  end
  if sdef.kind == "file_drop" and not sdef.target.empty?
    case files.read_only.list(sdef.target)
      Ok(names):
        sig = names.sort.join("|")
        prev_sig = srec.watermark or ""
        if not names.empty? and sig != prev_sig
          r = try queue_and_broadcast(
            files,
            cmd,
            net,
            clock,
            rng,
            env,
            sdef.target_assets,
            None,
            false,
            None,
            "sensor:#{sdef.name}",
            "sensor:#{sdef.name}"
          )
          _u = ControlPlane.mark_schedule_fired(
            files,
            dbp,
            clock,
            srec.key,
            None,
            Some(sig),
            "triggered:#{r.id}"
          )
          return Ok(Some(r))
        end
      Error(_): Unit
    end
  end
  Ok(None)
end

## Periodic `scheduler` job handler: checks enabled cron schedules and file sensors.
fn run_cron_scheduler_tick(
  files: Files,
  cmd: Command,
  net: Network,
  clock: Clock,
  rng: SecureRandom,
  env: Env
) : Result(Unit, Text)
  dbp = db_path(env)
  return Ok(Unit) if not files.read_only.exists?(manifest_path(env))
  m_for_sla = if not files.read_only.exists?(dbp)
    (m0, _p, _a, _g) = try load_and_sync(files, cmd, net, clock, env, false, "danaflow-scheduler")
    m0
  else
    try Config.load_manifest(files.read_only, manifest_path(env), env).map_error(
      fn(e) Config.config_err_text(e) end
    )
  end
  scheds = try ControlPlane.list_schedules(files.read_only, dbp).map_error(
    fn(e) Schema.store_err_text(e) end
  )
  now = clock.now
  for s in scheds
    continue if not s.enabled
    if s.kind == "cron"
      case Cron.parse(s.expr_or_kind)
        Ok(cspec):
          if Cron.is_due?(cspec, s.last_fired_at, now)
            case queue_and_broadcast(
              files,
              cmd,
              net,
              clock,
              rng,
              env,
              s.target_assets,
              None,
              false,
              None,
              "cron:#{s.name}",
              "danaflow-scheduler"
            )
              Ok(r):
                nxt = case Cron.next_fire_after(cspec, now)
                  Some(nt): Some(nt.to_text)
                  None: None
                end
                _mk = ControlPlane.mark_schedule_fired(
                  files,
                  dbp,
                  clock,
                  s.key,
                  nxt,
                  None,
                  "queued:#{r.id}"
                )
              Error(_): Unit
            end
          end
        Error(_): Unit
      end
    else if s.kind == "sensor"
      _tr = trigger_sensor_if_due(files, cmd, net, clock, rng, env, s)
    end
  end
  _sla = Contracts.check_freshness_slas(files, cmd, net, clock, env, m_for_sla)
  Ok(Unit)
end

## Periodic `worker` job handler: claims ready wave steps up to `max_parallel` and executes them.
fn run_worker_tick(
  files: Files,
  cmd: Command,
  net: Network,
  clock: Clock,
  env: Env
) : Result(Int, Text)
  dbp = db_path(env)
  return Ok(0) if not files.read_only.exists?(dbp) or not files.read_only.exists?(manifest_path(env))
  recent = try ControlPlane.list_runs(files.read_only, dbp, 15).map_error(
    fn(e) Schema.store_err_text(e) end
  )
  has_active = recent.any?(fn(r) r.status == "queued" or r.status == "running" end)
  return Ok(0) if not has_active
  m = try Config.load_manifest(files.read_only, manifest_path(env), env).map_error(
    fn(e) Config.config_err_text(e) end
  )
  claimed = try ControlPlane.claim_next_ready_steps(files, dbp, clock, m.project.max_parallel)
    .map_error(fn(e) Schema.store_err_text(e) end)
  return Ok(0) if claimed.empty?
  var ran = 0
  for (r_item, s_item) in claimed
    _res = Executor.execute_step(files, cmd, net, clock, env, dbp, m, r_item, s_item)
    ran += 1
  end
  publish_reload(net, env, [])
  Ok(ran)
end

## Returns JSON payload of unified column edges + blast-radius filter.
fn build_lineage_payload(
  rf: ReadFiles,
  cmd: Command,
  net: Network,
  env: Env,
  asset_opt: Option(Text),
  column_opt: Option(Text)
) : Result(Json, Text)
  stored = case ControlPlane.list_assets(rf, db_path(env))
    Ok(xs): xs
    Error(_): []
  end
  graph = if not stored.empty?
    Introspect.graph_from_cached_columns(
      stored.map(fn(a) (a.key, a.deps, a.columns_json) end)
    )
  else
    m = try Config.load_manifest(rf, manifest_path(env), env).map_error(
      fn(e) Config.config_err_text(e) end
    )
    plan = try Dag.plan_execution(rf, m, {}, [], None, false).map_error(
      fn(e) Dag.dag_err_text(e) end
    )
    (_, g) = Introspect.build_lineage_graph(rf, cmd, net, env, m, plan.topo_order)
    g
  end
  blast = case (asset_opt, column_opt)
    (Some(ak), Some(ck)) if not ak.trim.empty? and not ck.trim.empty?:
      br = Introspect.column_blast_radius(graph, ak.trim, ck.trim)
      imp_assets = [br.asset]
        .concat(br.upstream.map(fn(e) e.from_asset end))
        .concat(br.downstream.map(fn(e) e.to_asset end))
        .unique
      imp_cols = ["#{br.asset}.#{br.column}"]
        .concat(br.upstream.map(fn(e) "#{e.from_asset}.#{e.from_column}" end))
        .concat(br.downstream.map(fn(e) "#{e.to_asset}.#{e.to_column}" end))
        .unique
      Some(
        Json.Object({
          "asset": Json.String(br.asset),
          "column": Json.String(br.column),
          "upstream": br.upstream.to_json,
          "downstream": br.downstream.to_json,
          "tags": br.tags.to_json,
          "impacted_assets": imp_assets.to_json,
          "impacted_columns": imp_cols.to_json
        })
      )
    _: None
  end
  Ok(
    Json.Object({
      "edges": graph.edges.to_json,
      "columns_by_asset": graph.assets_columns.to_json,
      "blast_radius": blast.to_json
    })
  )
end

fn has_remote_lake_scheme?(raw: Text) : Bool
  low = raw.trim.ascii_lowercase
  [
    "s3://",
    "r2://",
    "gs://",
    "az://",
    "abfs://",
    "hf://",
    "https://",
    "http://"
  ].any?(fn(s) low.starts_with?(s) end)
end

## Validates relative workspace paths and remote object-store URIs without traversal or quotes.
fn is_safe_lakehouse_path?(raw: Text) : Bool
  s = raw.trim
  return false if s.empty?
  return false if s.contains?("\n") or s.contains?("\r") or s.contains?("'") or s.contains?("\"") or s.contains?(";")
  return false if s.contains?("..")
  if has_remote_lake_scheme?(s)
    parts = s.split("://")
    tail = parts.get(1) or ""
    return not tail.trim.empty?
  end
  return false if s.starts_with?("/") or s.starts_with?("~")
  true
end

## Exports a materialized SQLite or DuckDB asset relation to ZSTD Parquet (local or S3/R2).
fn export_asset_parquet(
  rf: ReadFiles,
  cmd: Command,
  net: Network,
  env: Env,
  asset_key: Text,
  output_opt: Option(Text),
  partition_by: List(Text),
  compression_opt: Option(Text),
  venv_opt: Option(Text)
) : Result(Json, Text)
  m = try Config.load_manifest(rf, manifest_path(env), env).map_error(
    fn(e) Config.config_err_text(e) end
  )
  clean_k = asset_key.trim
  asset = try m.assets.find(fn(a) a.key == clean_k end).or_fail("asset '#{clean_k}' not found")
  env_name = env_name_from_env(env)
  prof = active_env_profile(m, env_name)
  wrapper = resolve_wrapper(m, env_name)
  secrets = Scrub.collect_env_secrets(env, m.discovered_secret_vars)

  target_venv = case venv_opt
    Some(v) if not v.trim.empty?: v.trim
    Some(_) | None: prof.virtual_env
  end
  out_path = case output_opt
    Some(o) if not o.trim.empty?: o.trim
    Some(_) | None: ".danaflow/exports/#{asset.key}.parquet"
  end
  return Error("unsafe parquet output path '#{out_path}'") if not is_safe_lakehouse_path?(out_path)

  comp = (compression_opt or "zstd").trim.ascii_lowercase
  if not ["zstd", "snappy", "gzip", "uncompressed"].contains?(comp)
    return Error("unsupported compression '#{comp}' (allowed: zstd, snappy, gzip, uncompressed)")
  end
  var clean_parts = []
  for pcol in partition_by
    pc = pcol.trim
    continue if pc.empty?
    return Error("invalid partition_by column '#{pc}'") if not Metrics.is_safe_ident?(pc)
    clean_parts = clean_parts.append(pc)
  end

  (uri, dialect) = Metrics.resolve_asset_db(m, asset, env_name)
  if dialect == "postgres"
    return Error("direct parquet export currently supports sqlite:// and duckdb:// relations (asset '#{asset.key}' is postgres)")
  end
  tbl = asset.target_table or asset.key
  relation = Venv.env_view_name(target_venv, tbl, dialect)

  var args = [
    Executor.duckdb_helper_path(env),
    "export",
    "--uri",
    uri,
    "--target",
    relation,
    "--output",
    out_path,
    "--compression",
    comp
  ]
  if not clean_parts.empty?
    args = args.concat(["--partition-by", clean_parts.join(",")])
  end

  case Proc.run_proc(cmd, net, env, wrapper, "python3", args, 120)
    Error(ce): Error(Scrub.redact_secrets("parquet export failed: #{ce}", secrets))
    Ok(out):
      if out.status != 0
        raw_err = if out.stderr.trim.empty?: out.stdout.trim else: out.stderr.trim
        return Error(Scrub.redact_secrets("parquet export failed: #{raw_err}", secrets))
      end
      case Json.parse(out.stdout.trim)
        Ok(Json.Object(obj)):
          Ok(
            Json.Object(
              obj
                .set("asset", Json.String(asset.key))
                .set("virtual_env", Json.String(target_venv))
            )
          )
        Ok(_): Error("expected JSON object from DuckDB export")
        Error(je): Error("invalid JSON returned by DuckDB export: #{je}")
      end
  end
end

## Zero-copy inspects local, glob, Hive-partitioned, or S3/R2 Parquet schema, stats, and sample rows.
fn inspect_parquet_path(
  rf: ReadFiles,
  cmd: Command,
  net: Network,
  env: Env,
  raw_path: Text,
  limit: Int
) : Result(Json, Text)
  clean_p = raw_path.trim
  return Error("unsafe or empty parquet path '#{raw_path}'") if not is_safe_lakehouse_path?(clean_p)
  lim = if limit <= 0
    10
  else if limit > 100
    100
  else
    limit
  end
  secrets = case Config.load_manifest(rf, manifest_path(env), env)
    Ok(m): Scrub.collect_env_secrets(env, m.discovered_secret_vars)
    Error(_): Scrub.collect_env_secrets(env, [])
  end
  res = Proc.run_proc(
    cmd,
    net,
    env,
    [],
    "python3",
    [Executor.duckdb_helper_path(env), "inspect-parquet", "--path", clean_p, "--limit", "#{lim}"],
    60
  )
  case res
    Error(ce): Error(Scrub.redact_secrets("parquet inspect failed: #{ce}", secrets))
    Ok(out):
      if out.status != 0
        raw_err = if out.stderr.trim.empty?: out.stdout.trim else: out.stderr.trim
        return Error(Scrub.redact_secrets("parquet inspect failed: #{raw_err}", secrets))
      end
      case Json.parse(out.stdout.trim)
        Ok(j): Ok(j)
        Error(je): Error("invalid JSON returned by DuckDB inspect-parquet: #{je}")
      end
  end
end
