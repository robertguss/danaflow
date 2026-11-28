## HTTP, Inertia v2 typed contracts, SSE live updates, background Mo jobs,
## Control-Plane API, Speculative World diffs, and Auth routes for DanaFlow.
module Routes
expose FlashProps(..),
SharedProps(..),
AuthInfo(..),
AssetGraphProps(..),
AssetDetailProps(..),
RunsTimelineProps(..),
SchedulesProps(..),
GovernanceProps(..),
LoginProps(..),
AppError(..),
contracts,
health,
live_stream,
internal_sse_publish,
show_login,
post_login,
post_logout,
show_asset_graph,
show_asset_detail,
show_runs_timeline,
show_schedules_sensors,
show_governance_audit,
api_list_assets,
api_asset_preview,
api_column_lineage,
api_plan,
api_doctor,
api_materialize,
api_stage,
api_backfill,
api_get_run,
api_resume_run,
api_cancel_run,
api_run_proof,
api_list_worlds,
api_world_diff,
api_propose_world,
api_promote_world,
api_drop_world,
api_rollback_env,
api_toggle_schedule,
api_search,
api_verify_ledger,
api_reload_manifest,
webhook_sensor,
post_mcp,
job_scheduler_tick,
job_worker_tick,
job_recovery_tick

use Api
use Arvo.Auth
use Arvo.Changeset
use Arvo.Flash
use Arvo.Form
use Arvo.Inertia
use Arvo.Live
use Arvo.Modb.Sessions
use Arvo.Session
use Auth.Guard
use Command
use Date
use Engine.Dag
use Engine.Executor
use Engine.Introspect{ColumnEdge, ColumnMeta}
use Engine.Runner
use Json
use Manifest.Config
use Mcp.Server
use Store.ControlPlane
use Store.Schema{
  AlertReceipt,
  AssetRecord,
  AuditItem,
  CheckRecord,
  ObservationRecord,
  PartitionStateRecord,
  RunRecord,
  ScheduleRuntimeRecord,
  SearchHitView,
  StageWorldMeta,
  StepRunRecord,
  StoreError,
  VirtualEnvSnapshot,
  db_path,
  sessions_db_path,
  store_err_text
}

struct FlashProps
  notice: Option(Text)
  alert: Option(Text)
end

struct AuthInfo
  id: Text
  email: Text
  display_name: Text
  role: Text
  mode: Text
end

struct SharedProps
  app_name: Text
  version: Text
  mcp_url: Text
  auth_required: Bool
  authenticated: Bool
  user: Option(AuthInfo)
  project_name: Text
  env_name: Text
  flash: FlashProps
  errors: Map(Text, Text)
end

struct AssetGraphProps
  project_name: Text
  env_name: Text
  virtual_env: Text
  mermaid: Text
  assets: List(AssetRecord)
  edges: List(ColumnEdge)
  columns_by_asset: Map(Text, List(ColumnMeta))
  active_envs: List(VirtualEnvSnapshot)
  recent_runs: List(RunRecord)
  open_worlds: List(StageWorldMeta)
end

struct AssetDetailProps
  asset: AssetRecord
  columns: List(ColumnMeta)
  edges: List(ColumnEdge)
  observations: List(ObservationRecord)
  checks: List(CheckRecord)
  partitions: List(PartitionStateRecord)
  partition_keys_defined: List(Text)
  recent_steps: List(StepRunRecord)
  danabook_url: Option(Text)
end

struct RunsTimelineProps
  runs: List(RunRecord)
  selected_run: Option(RunRecord)
  steps: List(StepRunRecord)
  checks: List(CheckRecord)
  worlds: List(StageWorldMeta)
  virtual_envs: List(VirtualEnvSnapshot)
end

struct SchedulesProps
  schedules: List(ScheduleRuntimeRecord)
  alerts: List(AlertReceipt)
end

struct GovernanceProps
  ledger_verified: Bool
  ledger_tip_hash: Text
  ledger_entries: Int
  policy_text: Text
  virtual_envs: List(VirtualEnvSnapshot)
  audit_feed: List(AuditItem)
  search_query: Text
  search_hits: List(SearchHitView)
  doctor_json: Json
end

struct LoginProps
  auth_required: Bool
  default_email: Text
end

enum AppError
  AppUnauthenticated
  AppForbidden(reason: Text)
  AppBadRequest(reason: Text)
  AppNotFound(reason: Text)
  AppServerFailed(reason: Text)
end

## Typed Inertia v2 contracts exported for `arvo contracts`.
fn contracts() : List(Inertia.PageContract)
  [
    Inertia.page_contract[AssetGraphProps, SharedProps]("AssetGraph", ["/"], Inertia.Of, Inertia.Of),
    Inertia.page_contract[AssetDetailProps, SharedProps](
      "AssetDetail",
      ["/assets/:key"],
      Inertia.Of,
      Inertia.Of
    ),
    Inertia.page_contract[RunsTimelineProps, SharedProps](
      "RunsTimeline",
      ["/runs"],
      Inertia.Of,
      Inertia.Of
    ),
    Inertia.page_contract[SchedulesProps, SharedProps](
      "SchedulesSensors",
      ["/schedules"],
      Inertia.Of,
      Inertia.Of
    ),
    Inertia.page_contract[GovernanceProps, SharedProps](
      "GovernanceAudit",
      ["/governance"],
      Inertia.Of,
      Inertia.Of
    ),
    Inertia.page_contract[LoginProps, SharedProps]("Login", ["/login"], Inertia.Of, Inertia.Of)
  ]
end

fn map_store(e: StoreError) : AppError
  case e
    Schema.RecordNotFound(kind: k, id: id): AppNotFound(reason: "#{k} '#{id}' not found")
    Schema.StoreBadInput(reason: r): AppBadRequest(reason: r)
    Schema.StoreLedgerFailure(_) | Schema.StoreTableFailure(_) | Schema.StoreSearchFailure(
      _
    ) | Schema.StoreWorldFailure(_) | Schema.StoreGrantFailure(_):
      AppServerFailed(reason: store_err_text(e))
  end
end

fn map_guard(g: Guard.GuardError) : AppError
  case g
    Guard.AuthUnauthenticated: AppUnauthenticated
    Guard.AuthForbidden(reason: r): AppForbidden(reason: r)
    Guard.AuthMisconfigured(reason: r): AppServerFailed(reason: r)
  end
end

fn load_inertia_config(rf: ReadFiles, env: Env) : Result(Inertia.InertiaConfig, AppError)
  title = "DanaFlow — Asset Orchestrator & Governance Control Plane"
  head = "<meta name=\"theme-color\" content=\"#0b1120\">"
  if env.get("VITE_DEV_URL") is Some(dev_url)
    if not dev_url.trim.empty?
      return Ok(Inertia.dev_config(title, dev_url.trim, "src/main.tsx", head))
    end
  end
  for cand in [".danaflow/public/manifest.json", "public/manifest.json"]
    if rf.read_bytes(cand) is Ok(manifest_bytes)
      return Inertia.config_from_manifest(title, manifest_bytes, "src/main.tsx", head).map_error(
        fn(reason) AppServerFailed(reason: reason) end
      )
    end
  end
  Ok(Inertia.dev_config(title, "http://127.0.0.1:5173", "src/main.tsx", head))
end

fn flash_key(env: Env) : Bytes
  case Guard.app_secret_key(env)
    Ok(k): k
    Error(_): Bytes.zeroed(32)
  end
end

fn json_to_obj(v: Json) : Map(Text, Json)
  case v
    Json.Object(m): m
    Json.Null | Json.Boolean(_) | Json.Number(_) | Json.String(_) | Json.Array(_): {}
  end
end

fn parse_body(req: Api.Request) : Result(Json, AppError)
  txt = (req.text or "").trim
  return Ok(Json.Object({})) if txt.empty?
  Json.parse(txt).map_error(fn(e) AppBadRequest(reason: "invalid JSON body: #{e}") end)
end

fn str_list_field(body: Json, key: Text) : List(Text)
  case body.list_at(key)
    None: []
    Some(xs):
      xs.filter_map(
        fn(it)
          case it
            Json.String(s) if not s.trim.empty?: Some(s.trim)
            Json.Null | Json.Boolean(_) | Json.Number(_) | Json.String(_) | Json.Array(_) | Json.Object(
              _
            ): None
          end
        end
      )
  end
end

fn make_shared(
  principal_opt: Option(Guard.OperatorPrincipal),
  flash: Flash.FlashData,
  project_name: Text,
  env: Env
) : Map(Text, Json)
  port = (env.get("DANAFLOW_PORT") or (env.get("PORT") or "8095")).trim
  mcp_url = "http://127.0.0.1:#{port}/mcp"
  u_json = case principal_opt
    Some(p):
      AuthInfo(id: p.id, email: p.email, display_name: p.display_name, role: p.role, mode: p.mode)
        .to_json
    None: Json.Null
  end
  {
    "app_name": Json.String("DanaFlow"),
    "version": Json.String("0.1.0"),
    "mcp_url": Json.String(mcp_url),
    "auth_required": Json.Boolean(Guard.auth_required?(env)),
    "authenticated": Json.Boolean(principal_opt is Some(_)),
    "user": u_json,
    "project_name": Json.String(project_name),
    "env_name": Json.String(Runner.env_name_from_env(env)),
    "flash": FlashProps(notice: flash.notice, alert: flash.alert).to_json,
    "errors": Changeset.inertia_error_map_json(flash.errors)
  }
end

fn project_name_ro(rf: ReadFiles, env: Env) : Text
  case Config.load_manifest(rf, Runner.manifest_path(env), env)
    Ok(m): m.project.name
    Error(_): "danaflow"
  end
end

fn require_auth_for_mutation(
  req: Api.Request,
  rf: ReadFiles,
  clock: Clock,
  env: Env
) : Result(Guard.OperatorPrincipal, AppError)
  p = try Guard.authorize_request(req, rf, clock, env).map_error(map_guard)
  case p.session
    Some(sess):
      if not Auth.require_csrf(req, sess)
        return Error(AppForbidden(reason: "CSRF token mismatch"))
      end
    None: Unit
  end
  Ok(p)
end

fn publish_ws(res: Api.Response, reason: Text) : Api.Response
  r1 = Live.invalidate_inertia(res, ["workspace:danaflow"], [], Some(reason))
  Live.publish(r1, "workspace:danaflow", "danaflow.event", Json.Object({"reason": Json.String(reason)}))
end

## Synthesizes read-only AssetRecords directly from manifest when `.danaflow.modb` hasn't synced yet.
fn fallback_assets_ro(_rf: ReadFiles, m: Config.Manifest, plan: Dag.ExecutionPlan) : List(AssetRecord)
  m.assets.map(
    fn(a)
      pn = plan.nodes.get(a.key)
      fp = case pn
        Some(n): n.plan_fingerprint
        None: ""
      end
      fp8 = case pn
        Some(n): n.fp8
        None: "pending"
      end
      ch = case pn
        Some(n): n.code_hash
        None: ""
      end
      stale = case pn
        Some(n): Dag.staleness_text(n.staleness)
        None: "never_materialized"
      end
      why = case pn
        Some(n): n.reason
        None: "not yet materialized"
      end
      src_p = case a.kind
        Config.DanaAsset(file: f, allow_export: _, dialect: _): f
        Config.SqlAsset(file: f, dialect: _, db: _): f
        Config.KeelAsset(tool: t, args: args): "#{t} #{args.join(" ")}".trim
        Config.CommandAsset(cmd: c): c
      end
      AssetRecord(
        key: a.key,
        group: a.group,
        description: a.description,
        owner: a.owner,
        kind_tag: Config.asset_kind_tag(a.kind),
        source_path: src_p,
        deps: a.deps,
        partitions: a.partitions,
        schedule: a.schedule,
        materialization: Config.materialization_tag(a.materialization),
        target_table: a.target_table,
        code_hash: ch,
        plan_fingerprint: fp,
        fp8: fp8,
        staleness: stale,
        staleness_reason: why,
        policy_ok: true,
        diagnostics: [],
        columns_json: "[]",
        privacy_tags: a.tags,
        k_anonymity_cleared: true,
        pushdown_summary: Config.asset_kind_tag(a.kind),
        explain_text: "",
        last_run_id: None,
        last_materialized_at: None,
        updated_at: ""
      )
    end
  )
end

## `GET /health`
fn health(rf: ReadFiles, env: Env) : Api.Response
  dbp = db_path(env)
  pname = project_name_ro(rf, env)
  Api.json_response(
    200,
    Json.Object({
      "ok": Json.Boolean(true),
      "service": Json.String("danaflow"),
      "version": Json.String("0.1.0"),
      "project": Json.String(pname),
      "ledger_initialized": Json.Boolean(rf.exists?(dbp)),
      "auth_required": Json.Boolean(Guard.auth_required?(env))
    })
  )
end

## `GET /live` — Cross-worker SSE event stream.
fn live_stream(req: Api.Request) : Api.Response
  Live.stream(req, ["workspace:danaflow"], [], Live.default_config())
end

## `POST /internal/sse-publish` — Loopback relay allowing background jobs to trigger browser reload.
fn internal_sse_publish(req: Api.Request) : Result(Api.Response, AppError)
  body = try parse_body(req)
  only = str_list_field(body, "only")
  reason = body.text_at("reason") or "worker"
  res = Api.json_response(200, Json.Object({"ok": Json.Boolean(true)}))
  Ok(Live.invalidate_inertia(res, ["workspace:danaflow"], only, Some(reason)))
end

## `GET /login`
fn show_login(req: Api.Request, rf: ReadFiles, clock: Clock, env: Env) : Result(
  Api.Response,
  AppError
)
  if Guard.authenticate_session(req, rf, clock, env) is Ok(p)
    if not Guard.auth_required?(env) or p.mode != "loopback"
      return Ok(Inertia.redirect("/"))
    end
  end
  cfg = try load_inertia_config(rf, env)
  if Inertia.check_version(req, cfg) is Some(c)
    return Ok(c)
  end
  fk = flash_key(env)
  (flash, had_f) = Flash.take(req, fk)
  props = LoginProps(
    auth_required: Guard.auth_required?(env),
    default_email: (env.get("DANAFLOW_ADMIN_EMAIL") or "admin@danaflow.local").trim
  )
  res = Inertia.render(
    req,
    cfg,
    "Login",
    json_to_obj(props.to_json),
    make_shared(None, flash, project_name_ro(rf, env), env)
  )
  Ok(Flash.clear_if_present(res, had_f, Guard.secure_cookies?(env)))
end

## `POST /login`
fn post_login(req: Api.Request, files: Files, rng: SecureRandom, clock: Clock, env: Env) : Result(
  Api.Response,
  AppError
)
  key = try Guard.app_secret_key(env).map_error(
    fn(e)
      case e
        Guard.AuthMisconfigured(reason: r): AppServerFailed(reason: r)
        Guard.AuthUnauthenticated | Guard.AuthForbidden(reason: _): AppUnauthenticated
      end
    end
  )
  _seed = Guard.ensure_seeded_admin(files, env, clock, rng)
  sec? = Guard.secure_cookies?(env)
  fields = try Form.parse_urlencoded(req).map_error(
    fn(e) AppBadRequest(reason: "invalid login form: #{e}") end
  )
  email = Auth.normalize_email(Form.field(fields, "email") or "")
  pw = Form.field(fields, "password") or ""
  dbp = db_path(env)
  u_opt = try ControlPlane.find_user_by_email(files.read_only, dbp, email).map_error(map_store)
  user = case u_opt
    Some(u) if Auth.verify_password(pw, u.password_hash): u
    Some(_) | None:
      return Ok(
        Inertia.validation_error(req, rng, key, "/login", {"email": ["Invalid credentials"]}, sec?)
      )
  end
  scfg = Session.SessionConfig(cookie_name: "danaflow_session", ttl_seconds: 1209600, secure?: sec?)
  (sess, cookie_val) = try Sessions.create(
    files,
    sessions_db_path(env),
    rng,
    clock,
    key,
    user.id,
    scfg
  ).map_error(fn(e) AppServerFailed(reason: "session create failed: #{e}") end)
  redir = Flash.attach(
    Inertia.redirect("/"),
    rng,
    key,
    Flash.with_notice("Signed in as #{user.email}"),
    sec?
  )
  Ok(Auth.login_response(redir, sess, cookie_val, scfg))
end

## `POST /logout`
fn post_logout(req: Api.Request, files: Files, clock: Clock, env: Env) : Result(
  Api.Response,
  AppError
)
  case Guard.authenticate_session(req, files.read_only, clock, env)
    Ok(p):
      case p.session
        Some(sess):
          if not Auth.require_csrf(req, sess)
            return Error(AppForbidden(reason: "CSRF mismatch"))
          end
          _rev = Sessions.revoke(files, sessions_db_path(env), sess.id)
          scfg = Session.SessionConfig(
            cookie_name: "danaflow_session",
            ttl_seconds: 1209600,
            secure?: Guard.secure_cookies?(env)
          )
          Ok(Auth.logout_response(Inertia.redirect("/login"), scfg))
        None: Ok(Inertia.redirect("/"))
      end
    Error(_): Ok(Inertia.redirect("/login"))
  end
end

## `GET /` — Asset Graph & Column/Privacy Lineage Control Plane (`ReadFiles`-only).
fn show_asset_graph(
  req: Api.Request,
  rf: ReadFiles,
  cmd: Command,
  clock: Clock,
  env: Env
) : Result(Api.Response, AppError)
  principal = case Guard.authenticate_session(req, rf, clock, env)
    Ok(p): p
    Error(_): return Ok(Inertia.redirect("/login"))
  end
  cfg = try load_inertia_config(rf, env)
  if Inertia.check_version(req, cfg) is Some(c)
    return Ok(c)
  end
  mpath = Runner.manifest_path(env)
  dbp = db_path(env)
  env_name = Runner.env_name_from_env(env)
  m = try Config.load_manifest(rf, mpath, env).map_error(
    fn(e) AppServerFailed(reason: Config.config_err_text(e)) end
  )
  prev_state = try ControlPlane.last_state_map(rf, dbp).map_error(map_store)
  plan = try Dag.plan_execution(rf, m, prev_state, [], None, false).map_error(
    fn(e) AppBadRequest(reason: Dag.dag_err_text(e)) end
  )
  (_, graph) = Introspect.build_lineage_graph(rf, cmd, m, plan.topo_order)
  stored_assets = try ControlPlane.list_assets(rf, dbp).map_error(map_store)
  assets = if stored_assets.empty?: fallback_assets_ro(rf, m, plan) else: stored_assets
  active_envs = try ControlPlane.list_virtual_envs(rf, dbp).map_error(map_store)
  runs = try ControlPlane.list_runs(rf, dbp, 15).map_error(map_store)
  worlds = try ControlPlane.list_worlds(rf, dbp).map_error(map_store)
  open_worlds = worlds.filter(fn(w) w.status == "open" or w.status == "staged" or w.status == "proposed" end)
  prof = Config.active_env_profile(m, env_name)

  fk = flash_key(env)
  (flash, had_f) = Flash.take(req, fk)
  props = AssetGraphProps(
    project_name: m.project.name,
    env_name: env_name,
    virtual_env: prof.virtual_env,
    mermaid: Dag.to_mermaid(m, plan),
    assets: assets,
    edges: graph.edges,
    columns_by_asset: graph.assets_columns,
    active_envs: active_envs,
    recent_runs: runs,
    open_worlds: open_worlds
  )
  res = Inertia.render(
    req,
    cfg,
    "AssetGraph",
    json_to_obj(props.to_json),
    make_shared(Some(principal), flash, m.project.name, env)
  )
  Ok(Flash.clear_if_present(res, had_f, Guard.secure_cookies?(env)))
end

## `GET /assets/:key` — Deep Asset Inspector (`ReadFiles`-only).
fn show_asset_detail(
  req: Api.Request,
  rf: ReadFiles,
  cmd: Command,
  clock: Clock,
  env: Env,
  key: Text
) : Result(Api.Response, AppError)
  principal = case Guard.authenticate_session(req, rf, clock, env)
    Ok(p): p
    Error(_): return Ok(Inertia.redirect("/login"))
  end
  cfg = try load_inertia_config(rf, env)
  if Inertia.check_version(req, cfg) is Some(c)
    return Ok(c)
  end
  m = try Config.load_manifest(rf, Runner.manifest_path(env), env).map_error(
    fn(e) AppServerFailed(reason: Config.config_err_text(e)) end
  )
  dbp = db_path(env)
  prev_state = try ControlPlane.last_state_map(rf, dbp).map_error(map_store)
  plan = try Dag.plan_execution(rf, m, prev_state, [], None, false).map_error(
    fn(e) AppBadRequest(reason: Dag.dag_err_text(e)) end
  )
  (_, graph) = Introspect.build_lineage_graph(rf, cmd, m, plan.topo_order)
  asset_rec = case try ControlPlane.get_asset(rf, dbp, key).map_error(map_store)
    Some(a): a
    None:
      fb = fallback_assets_ro(rf, m, plan).find(fn(x) x.key == key end)
      try fb.or_fail(AppNotFound(reason: "asset '#{key}' not found"))
  end
  cols = graph.assets_columns.get(key) or []
  edges = graph.edges.filter(fn(e) e.from_asset == key or e.to_asset == key end)
  obs = try ControlPlane.list_observations(rf, dbp, key, 30).map_error(map_store)
  chks = try ControlPlane.list_checks_for_asset(rf, dbp, key, 20).map_error(map_store)
  parts = try ControlPlane.list_partitions(rf, dbp, key).map_error(map_store)

  def_part_keys = case m.assets.find(fn(a) a.key == key end)
    Some(ad):
      case ad.partitions
        Some(pname):
          case m.partitions.get(pname)
            Some(pdef): Config.partition_keys(pdef, Date.from_time_utc(clock.now))
            None: []
          end
        None: []
      end
    None: []
  end

  runs = try ControlPlane.list_runs(rf, dbp, 15).map_error(map_store)
  var recent_steps = []
  for r in runs
    rsteps = case ControlPlane.list_step_runs(rf, dbp, r.id)
      Ok(xs): xs
      Error(_): []
    end
    for sr in rsteps
      if sr.asset_key == key
        recent_steps = recent_steps.append(sr)
      end
    end
  end

  fk = flash_key(env)
  (flash, had_f) = Flash.take(req, fk)
  props = AssetDetailProps(
    asset: asset_rec,
    columns: cols,
    edges: edges,
    observations: obs,
    checks: chks,
    partitions: parts,
    partition_keys_defined: def_part_keys,
    recent_steps: recent_steps,
    danabook_url: env.get("DANABOOK_URL")
  )
  res = Inertia.render(
    req,
    cfg,
    "AssetDetail",
    json_to_obj(props.to_json),
    make_shared(Some(principal), flash, m.project.name, env)
  )
  Ok(Flash.clear_if_present(res, had_f, Guard.secure_cookies?(env)))
end

## `GET /runs` — Live Runs, Gantt Waterfall & Speculative Diff Drawer (`ReadFiles`-only).
fn show_runs_timeline(
  req: Api.Request,
  rf: ReadFiles,
  clock: Clock,
  env: Env,
  run_id: Option(Text)
) : Result(Api.Response, AppError)
  principal = case Guard.authenticate_session(req, rf, clock, env)
    Ok(p): p
    Error(_): return Ok(Inertia.redirect("/login"))
  end
  cfg = try load_inertia_config(rf, env)
  if Inertia.check_version(req, cfg) is Some(c)
    return Ok(c)
  end
  dbp = db_path(env)
  runs = try ControlPlane.list_runs(rf, dbp, 40).map_error(map_store)
  sel = case run_id
    Some(rid) if not rid.trim.empty?: runs.find(fn(r) r.id == rid.trim end)
    Some(_) | None: runs.first
  end
  steps = case sel
    Some(r): try ControlPlane.list_step_runs(rf, dbp, r.id).map_error(map_store)
    None: []
  end
  checks = case sel
    Some(r): try ControlPlane.list_checks_for_run(rf, dbp, r.id).map_error(map_store)
    None: []
  end
  worlds = try ControlPlane.list_worlds(rf, dbp).map_error(map_store)
  venvs = try ControlPlane.list_virtual_envs(rf, dbp).map_error(map_store)

  fk = flash_key(env)
  (flash, had_f) = Flash.take(req, fk)
  props = RunsTimelineProps(
    runs: runs,
    selected_run: sel,
    steps: steps,
    checks: checks,
    worlds: worlds,
    virtual_envs: venvs
  )
  res = Inertia.render(
    req,
    cfg,
    "RunsTimeline",
    json_to_obj(props.to_json),
    make_shared(Some(principal), flash, project_name_ro(rf, env), env)
  )
  Ok(Flash.clear_if_present(res, had_f, Guard.secure_cookies?(env)))
end

## `GET /schedules` — Cron Schedules, Sensors & Alert Receipts (`ReadFiles`-only).
fn show_schedules_sensors(
  req: Api.Request,
  rf: ReadFiles,
  clock: Clock,
  env: Env
) : Result(Api.Response, AppError)
  principal = case Guard.authenticate_session(req, rf, clock, env)
    Ok(p): p
    Error(_): return Ok(Inertia.redirect("/login"))
  end
  cfg = try load_inertia_config(rf, env)
  if Inertia.check_version(req, cfg) is Some(c)
    return Ok(c)
  end
  dbp = db_path(env)
  scheds = try ControlPlane.list_schedules(rf, dbp).map_error(map_store)
  alerts = try ControlPlane.list_alerts(rf, dbp, 30).map_error(map_store)
  fk = flash_key(env)
  (flash, had_f) = Flash.take(req, fk)
  props = SchedulesProps(schedules: scheds, alerts: alerts)
  res = Inertia.render(
    req,
    cfg,
    "SchedulesSensors",
    json_to_obj(props.to_json),
    make_shared(Some(principal), flash, project_name_ro(rf, env), env)
  )
  Ok(Flash.clear_if_present(res, had_f, Guard.secure_cookies?(env)))
end

## `GET /governance` — Cryptographic Ledger Proof, Policy, Search & Doctor (`ReadFiles`-only).
fn show_governance_audit(
  req: Api.Request,
  rf: ReadFiles,
  cmd: Command,
  clock: Clock,
  env: Env,
  q: Option(Text)
) : Result(Api.Response, AppError)
  principal = case Guard.authenticate_session(req, rf, clock, env)
    Ok(p): p
    Error(_): return Ok(Inertia.redirect("/login"))
  end
  cfg = try load_inertia_config(rf, env)
  if Inertia.check_version(req, cfg) is Some(c)
    return Ok(c)
  end
  dbp = db_path(env)
  (led_ok, tip, cnt) = case ControlPlane.verify_ledger(rf, dbp)
    Ok(rep): (true, rep.audit.last_hash, rep.audit.entry_count)
    Error(_): (false, "", 0)
  end
  man_res = Config.load_manifest(rf, Runner.manifest_path(env), env)
  (pol_txt, doc_j) = case man_res
    Ok(m):
      pt = case m.project.policy
        Some(pp):
          case rf.read_text(pp)
            Ok(t): t
            Error(e): "# failed reading #{pp}: #{e}"
          end
        None: "# No project.policy configured in danaflow.toml"
      end
      (pt, Executor.doctor_report(rf, cmd, m))
    Error(ce): ("# manifest error: #{Config.config_err_text(ce)}", Json.Object({"ok": Json.Boolean(false)}))
  end
  venvs = try ControlPlane.list_virtual_envs(rf, dbp).map_error(map_store)
  audit = try ControlPlane.audit_history(rf, dbp, 40).map_error(map_store)
  clean_q = (q or "").trim
  hits = if clean_q.empty?
    []
  else
    try ControlPlane.search_control_plane(rf, dbp, clean_q, 25).map_error(map_store)
  end

  fk = flash_key(env)
  (flash, had_f) = Flash.take(req, fk)
  props = GovernanceProps(
    ledger_verified: led_ok,
    ledger_tip_hash: tip,
    ledger_entries: cnt,
    policy_text: pol_txt,
    virtual_envs: venvs,
    audit_feed: audit,
    search_query: clean_q,
    search_hits: hits,
    doctor_json: doc_j
  )
  res = Inertia.render(
    req,
    cfg,
    "GovernanceAudit",
    json_to_obj(props.to_json),
    make_shared(Some(principal), flash, project_name_ro(rf, env), env)
  )
  Ok(Flash.clear_if_present(res, had_f, Guard.secure_cookies?(env)))
end

## `GET /api/assets`
fn api_list_assets(req: Api.Request, rf: ReadFiles, clock: Clock, env: Env) : Result(
  Api.Response,
  AppError
)
  _p = try Guard.authorize_request(req, rf, clock, env).map_error(map_guard)
  assets = try ControlPlane.list_assets(rf, db_path(env)).map_error(map_store)
  Ok(Api.json_response(200, Json.Object({"assets": assets.to_json})))
end

## `GET /api/assets/:key/preview`
fn api_asset_preview(
  req: Api.Request,
  rf: ReadFiles,
  cmd: Command,
  clock: Clock,
  env: Env,
  key: Text
) : Result(Api.Response, AppError)
  _p = try Guard.authorize_request(req, rf, clock, env).map_error(map_guard)
  j = try Runner.preview_asset_data(rf, cmd, env, key).map_error(
    fn(e) AppNotFound(reason: e) end
  )
  Ok(Api.json_response(200, j))
end

## `GET /api/lineage/column`
fn api_column_lineage(
  req: Api.Request,
  rf: ReadFiles,
  cmd: Command,
  clock: Clock,
  env: Env,
  asset_key: Option(Text),
  column: Option(Text)
) : Result(Api.Response, AppError)
  _p = try Guard.authorize_request(req, rf, clock, env).map_error(map_guard)
  j = try Runner.build_lineage_payload(rf, cmd, env, asset_key, column).map_error(
    fn(e) AppBadRequest(reason: e) end
  )
  Ok(Api.json_response(200, j))
end

## `POST /api/plan`
fn api_plan(req: Api.Request, rf: ReadFiles, clock: Clock, env: Env) : Result(
  Api.Response,
  AppError
)
  _p = try Guard.authorize_request(req, rf, clock, env).map_error(map_guard)
  body = try parse_body(req)
  sels = str_list_field(body, "selectors")
  fa = body.text_at("from_asset")
  stale = body.bool_at("stale_only") or false
  (m, plan) = try Runner.preview_plan(rf, env, sels, fa, stale).map_error(
    fn(e) AppBadRequest(reason: e) end
  )
  Ok(
    Api.json_response(
      200,
      Json.Object({
        "selected": plan.selected.to_json,
        "waves": plan.waves.to_json,
        "mermaid": Json.String(Dag.to_mermaid(m, plan))
      })
    )
  )
end

## `GET /api/doctor`
fn api_doctor(req: Api.Request, rf: ReadFiles, cmd: Command, clock: Clock, env: Env) : Result(
  Api.Response,
  AppError
)
  _p = try Guard.authorize_request(req, rf, clock, env).map_error(map_guard)
  m = try Config.load_manifest(rf, Runner.manifest_path(env), env).map_error(
    fn(e) AppServerFailed(reason: Config.config_err_text(e)) end
  )
  Ok(Api.json_response(200, Executor.doctor_report(rf, cmd, m)))
end

## `POST /api/materialize`
fn api_materialize(
  req: Api.Request,
  files: Files,
  cmd: Command,
  net: Network,
  clock: Clock,
  rng: SecureRandom,
  env: Env
) : Result(Api.Response, AppError)
  p = try require_auth_for_mutation(req, files.read_only, clock, env)
  body = try parse_body(req)
  sels = str_list_field(body, "selectors")
  fa = body.text_at("from_asset")
  stale = body.bool_at("stale_only") or false
  part = body.text_at("partition")
  sync? = body.bool_at("sync") or false

  if sync?
    res = try Runner.run_pipeline_sync(
      files,
      cmd,
      net,
      clock,
      rng,
      env,
      sels,
      fa,
      stale,
      part,
      false,
      "",
      "ui",
      p.email
    ).map_error(fn(e) AppBadRequest(reason: e) end)
    return Ok(
      publish_ws(
        Api.json_response(200, Json.Object({"run": res.run_rec.to_json, "steps": res.steps.to_json})),
        "materialize.sync"
      )
    )
  end

  r = try Runner.queue_and_broadcast(
    files,
    cmd,
    net,
    clock,
    rng,
    env,
    sels,
    fa,
    stale,
    part,
    "ui",
    p.email
  ).map_error(fn(e) AppBadRequest(reason: e) end)
  Ok(publish_ws(Api.json_response(202, Json.Object({"run": r.to_json})), "materialize.queued"))
end

## `POST /api/stage` — Speculative Stage Preview run + Before/After Data Diff inside a MoDB World.
fn api_stage(
  req: Api.Request,
  files: Files,
  cmd: Command,
  net: Network,
  clock: Clock,
  rng: SecureRandom,
  env: Env
) : Result(Api.Response, AppError)
  p = try require_auth_for_mutation(req, files.read_only, clock, env)
  body = try parse_body(req)
  sels = str_list_field(body, "selectors")
  label = body.text_at("label") or "UI Stage Preview"
  part = body.text_at("partition")
  res = try Runner.run_pipeline_sync(
    files,
    cmd,
    net,
    clock,
    rng,
    env,
    sels,
    None,
    false,
    part,
    true,
    label,
    "stage",
    p.email
  ).map_error(fn(e) AppBadRequest(reason: e) end)
  Ok(
    publish_ws(
      Api.json_response(
        200,
        Json.Object({
          "run": res.run_rec.to_json,
          "world": res.world_opt.to_json,
          "diffs": res.diffs.to_json,
          "steps": res.steps.to_json
        })
      ),
      "stage.complete"
    )
  )
end

## `POST /api/backfill`
fn api_backfill(
  req: Api.Request,
  files: Files,
  cmd: Command,
  net: Network,
  clock: Clock,
  rng: SecureRandom,
  env: Env
) : Result(Api.Response, AppError)
  p = try require_auth_for_mutation(req, files.read_only, clock, env)
  body = try parse_body(req)
  ak = (body.text_at("asset_key") or "").trim
  return Error(AppBadRequest(reason: "asset_key is required")) if ak.empty?
  pkeys = str_list_field(body, "partition_keys")
  return Error(AppBadRequest(reason: "partition_keys must be non-empty")) if pkeys.empty?

  var runs = []
  for pk in pkeys
    res = try Runner.run_pipeline_sync(
      files,
      cmd,
      net,
      clock,
      rng,
      env,
      [ak],
      None,
      false,
      Some(pk),
      false,
      "",
      "backfill",
      p.email
    ).map_error(fn(e) AppBadRequest(reason: e) end)
    runs = runs.append(res.run_rec)
  end
  Ok(publish_ws(Api.json_response(200, Json.Object({"runs": runs.to_json})), "backfill.complete"))
end

## `GET /api/runs/:id`
fn api_get_run(req: Api.Request, rf: ReadFiles, clock: Clock, env: Env, id: Text) : Result(
  Api.Response,
  AppError
)
  _p = try Guard.authorize_request(req, rf, clock, env).map_error(map_guard)
  dbp = db_path(env)
  r = try (try ControlPlane.get_run(rf, dbp, id).map_error(map_store)).or_fail(
    AppNotFound(reason: "run '#{id}' not found")
  )
  steps = try ControlPlane.list_step_runs(rf, dbp, id).map_error(map_store)
  checks = try ControlPlane.list_checks_for_run(rf, dbp, id).map_error(map_store)
  Ok(
    Api.json_response(
      200,
      Json.Object({"run": r.to_json, "steps": steps.to_json, "checks": checks.to_json})
    )
  )
end

## `POST /api/runs/:id/resume` — Resumes from first incomplete/failed wave.
fn api_resume_run(
  req: Api.Request,
  files: Files,
  cmd: Command,
  net: Network,
  clock: Clock,
  rng: SecureRandom,
  env: Env,
  id: Text
) : Result(Api.Response, AppError)
  p = try require_auth_for_mutation(req, files.read_only, clock, env)
  dbp = db_path(env)
  steps = try ControlPlane.list_step_runs(files.read_only, dbp, id).map_error(map_store)
  resume_step = steps.find(fn(s) s.status == "failed" or s.status == "skipped" or s.status == "pending" end)
  target = try resume_step.or_fail(AppBadRequest(reason: "run '#{id}' has no incomplete step to resume from"))
  r = try Runner.queue_and_broadcast(
    files,
    cmd,
    net,
    clock,
    rng,
    env,
    [],
    Some(target.asset_key),
    false,
    target.partition_key,
    "resume:#{id}",
    p.email
  ).map_error(fn(e) AppBadRequest(reason: e) end)
  Ok(publish_ws(Api.json_response(202, Json.Object({"run": r.to_json})), "run.resumed"))
end

## `POST /api/runs/:id/cancel`
fn api_cancel_run(
  req: Api.Request,
  files: Files,
  clock: Clock,
  env: Env,
  id: Text
) : Result(Api.Response, AppError)
  p = try require_auth_for_mutation(req, files.read_only, clock, env)
  r = try ControlPlane.cancel_run(files, db_path(env), clock, id, p.email).map_error(map_store)
  Ok(publish_ws(Api.json_response(200, Json.Object({"run": r.to_json})), "run.cancelled"))
end

## `GET /api/runs/:id/proof` — Cryptographic Run Proof Receipt (`_modb_audit` verified).
fn api_run_proof(req: Api.Request, rf: ReadFiles, clock: Clock, env: Env, id: Text) : Result(
  Api.Response,
  AppError
)
  _p = try Guard.authorize_request(req, rf, clock, env).map_error(map_guard)
  receipt = try ControlPlane.build_proof_receipt(rf, db_path(env), id).map_error(map_store)
  Ok(Api.json_response(200, receipt))
end

## `GET /api/worlds`
fn api_list_worlds(req: Api.Request, rf: ReadFiles, clock: Clock, env: Env) : Result(
  Api.Response,
  AppError
)
  _p = try Guard.authorize_request(req, rf, clock, env).map_error(map_guard)
  ws = try ControlPlane.list_worlds(rf, db_path(env)).map_error(map_store)
  Ok(Api.json_response(200, Json.Object({"worlds": ws.to_json})))
end

## `GET /api/worlds/:wid/diff`
fn api_world_diff(req: Api.Request, rf: ReadFiles, clock: Clock, env: Env, wid: Text) : Result(
  Api.Response,
  AppError
)
  _p = try Guard.authorize_request(req, rf, clock, env).map_error(map_guard)
  wm = try (try ControlPlane.get_world_meta(rf, db_path(env), wid).map_error(map_store)).or_fail(
    AppNotFound(reason: "world '#{wid}' not found")
  )
  diff_j = case Json.parse(wm.diff_json)
    Ok(j): j
    Error(_): Json.Array([])
  end
  Ok(Api.json_response(200, Json.Object({"world": wm.to_json, "diffs": diff_j})))
end

## `POST /api/worlds/:wid/propose`
fn api_propose_world(
  req: Api.Request,
  files: Files,
  clock: Clock,
  env: Env,
  wid: Text
) : Result(Api.Response, AppError)
  _p = try require_auth_for_mutation(req, files.read_only, clock, env)
  body = try parse_body(req)
  sum = body.text_at("summary") or "Stage checks verified"
  res_j = try ControlPlane.stage_propose_promotion(files, db_path(env), clock, wid, sum).map_error(
    map_store
  )
  Ok(publish_ws(Api.json_response(200, Json.Object({"world": res_j})), "world.proposed"))
end

## `POST /api/worlds/:wid/promote`
fn api_promote_world(
  req: Api.Request,
  files: Files,
  cmd: Command,
  net: Network,
  clock: Clock,
  env: Env,
  wid: Text
) : Result(Api.Response, AppError)
  p = try require_auth_for_mutation(req, files.read_only, clock, env)
  body = try parse_body(req)
  target_env = body.text_at("target_env") or "prod"
  snap = try Runner.promote_world_live(files, cmd, net, clock, env, wid, target_env, p.email).map_error(
    fn(e) AppBadRequest(reason: e) end
  )
  Ok(publish_ws(Api.json_response(200, Json.Object({"snapshot": snap.to_json})), "world.promoted"))
end

## `POST /api/worlds/:wid/drop`
fn api_drop_world(
  req: Api.Request,
  files: Files,
  clock: Clock,
  env: Env,
  wid: Text
) : Result(Api.Response, AppError)
  p = try require_auth_for_mutation(req, files.read_only, clock, env)
  wm = try ControlPlane.drop_stage_world(files, db_path(env), clock, wid, p.email).map_error(
    map_store
  )
  Ok(publish_ws(Api.json_response(200, Json.Object({"world": wm.to_json})), "world.dropped"))
end

## `POST /api/virtual-envs/rollback`
fn api_rollback_env(
  req: Api.Request,
  files: Files,
  cmd: Command,
  net: Network,
  clock: Clock,
  env: Env
) : Result(Api.Response, AppError)
  p = try require_auth_for_mutation(req, files.read_only, clock, env)
  body = try parse_body(req)
  ver = case body.int_at("version")
    Some(v): v
    None: return Error(AppBadRequest(reason: "integer 'version' is required"))
  end
  env_t = body.text_at("env_name") or "prod"
  snap = try Runner.rollback_env_live(files, cmd, net, clock, env, env_t, ver, p.email).map_error(
    fn(e) AppBadRequest(reason: e) end
  )
  Ok(publish_ws(Api.json_response(200, Json.Object({"snapshot": snap.to_json})), "venv.rollback"))
end

## `POST /api/schedules/:key/toggle`
fn api_toggle_schedule(
  req: Api.Request,
  files: Files,
  clock: Clock,
  env: Env,
  key: Text
) : Result(Api.Response, AppError)
  p = try require_auth_for_mutation(req, files.read_only, clock, env)
  body = try parse_body(req)
  en = body.bool_at("enabled") or false
  rec = try ControlPlane.toggle_schedule(files, db_path(env), clock, key, en, p.email).map_error(
    map_store
  )
  Ok(publish_ws(Api.json_response(200, Json.Object({"schedule": rec.to_json})), "schedule.toggle"))
end

## `GET /api/search`
fn api_search(
  req: Api.Request,
  rf: ReadFiles,
  clock: Clock,
  env: Env,
  q: Option(Text)
) : Result(Api.Response, AppError)
  _p = try Guard.authorize_request(req, rf, clock, env).map_error(map_guard)
  clean_q = (q or "").trim
  hits = try ControlPlane.search_control_plane(rf, db_path(env), clean_q, 25).map_error(map_store)
  Ok(Api.json_response(200, Json.Object({"query": Json.String(clean_q), "hits": hits.to_json})))
end

## `POST /api/governance/verify-ledger`
fn api_verify_ledger(req: Api.Request, rf: ReadFiles, clock: Clock, env: Env) : Result(
  Api.Response,
  AppError
)
  _p = try Guard.authorize_request(req, rf, clock, env).map_error(map_guard)
  rep = try ControlPlane.verify_ledger(rf, db_path(env)).map_error(map_store)
  Ok(
    Api.json_response(
      200,
      Json.Object({
        "verified": Json.Boolean(true),
        "entry_count": Json.int(rep.audit.entry_count),
        "tip_hash": Json.String(rep.audit.last_hash),
        "invariants_checked": Json.int(rep.invariants_checked)
      })
    )
  )
end

## `POST /api/reload`
fn api_reload_manifest(
  req: Api.Request,
  files: Files,
  cmd: Command,
  clock: Clock,
  env: Env
) : Result(Api.Response, AppError)
  p = try require_auth_for_mutation(req, files.read_only, clock, env)
  (_m, _pl, synced, _g) = try Runner.load_and_sync(files, cmd, clock, env, true, p.email).map_error(
    fn(e) AppServerFailed(reason: e) end
  )
  Ok(
    publish_ws(
      Api.json_response(200, Json.Object({"reloaded": Json.Boolean(true), "assets": Json.int(synced.size)})),
      "manifest.reload"
    )
  )
end

## `POST /webhooks/sensor/:name` — Webhook sensor trigger endpoint.
fn webhook_sensor(
  req: Api.Request,
  files: Files,
  cmd: Command,
  net: Network,
  clock: Clock,
  rng: SecureRandom,
  env: Env,
  name: Text
) : Result(Api.Response, AppError)
  _p = try Guard.authorize_request(req, files.read_only, clock, env).map_error(map_guard)
  m = try Config.load_manifest(files.read_only, Runner.manifest_path(env), env).map_error(
    fn(e) AppServerFailed(reason: Config.config_err_text(e)) end
  )
  sens = try m.sensors.find(fn(s) s.name == name end).or_fail(
    AppNotFound(reason: "sensor '#{name}' not found")
  )
  r = try Runner.queue_and_broadcast(
    files,
    cmd,
    net,
    clock,
    rng,
    env,
    sens.target_assets,
    None,
    false,
    None,
    "webhook:#{name}",
    "webhook:#{name}"
  ).map_error(fn(e) AppBadRequest(reason: e) end)
  _mk = ControlPlane.mark_schedule_fired(
    files,
    db_path(env),
    clock,
    Schema.schedule_key("sensor", name),
    None,
    Some(clock.now.to_text),
    "webhook:#{r.id}"
  )
  Ok(publish_ws(Api.json_response(202, Json.Object({"run": r.to_json})), "sensor.webhook"))
end

## `POST /mcp`
fn post_mcp(
  req: Api.Request,
  files: Files,
  cmd: Command,
  net: Network,
  clock: Clock,
  rng: SecureRandom,
  env: Env
) : Api.Response
  Server.handle_mcp(req, files, cmd, net, clock, rng, env)
end

## Background Mo `job "scheduler"`: syncs manifest, checks cron due & file sensors.
fn job_scheduler_tick(
  _payload: Json,
  files: Files,
  cmd: Command,
  net: Network,
  clock: Clock,
  rng: SecureRandom,
  env: Env
) : Result(Unit, Text)
  _r = try Runner.run_cron_scheduler_tick(files, cmd, net, clock, rng, env)
  Ok(Unit)
end

## Background Mo `job "worker"`: claims ready wave steps & executes them with checks/scrubbing.
fn job_worker_tick(
  _payload: Json,
  files: Files,
  cmd: Command,
  net: Network,
  clock: Clock,
  env: Env
) : Result(Unit, Text)
  _ran = try Runner.run_worker_tick(files, cmd, net, clock, env)
  Ok(Unit)
end

## Background Mo `job "recovery"`: reconciles orphaned runs from prior process epochs.
fn job_recovery_tick(
  _payload: Json,
  files: Files,
  clock: Clock,
  env: Env
) : Result(Unit, Text)
  dbp = db_path(env)
  return Ok(Unit) if not files.read_only.exists?(dbp)
  _reconciled = try ControlPlane.reconcile_orphaned_runs(files, dbp, clock, Runner.pid_epoch(env))
    .map_error(fn(e) store_err_text(e) end)
  Ok(Unit)
end
