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
oidc_login,
oidc_callback,
show_asset_graph,
show_asset_detail,
show_runs_timeline,
show_schedules_sensors,
show_governance_audit,
api_list_assets,
api_asset_preview,
api_export_parquet,
api_inspect_parquet,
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
api_governance_users,
api_governance_create_user,
api_governance_update_user_role,
api_governance_update_user_status,
api_governance_tokens,
api_governance_mint_token,
api_governance_revoke_token,
api_governance_role_policy,
api_bridge_open_in_danabook,
api_bridge_list_proposals,
api_bridge_create_proposal,
api_bridge_accept_proposal,
api_bridge_reject_proposal,
MetricCatalogView(..),
MetricsStudioProps(..),
show_metrics_studio,
api_list_metrics,
api_query_metric,
api_list_dashboards,
api_save_dashboard,
api_delete_dashboard,
SourceCatalogView(..),
SourcesStudioProps(..),
show_sources_studio,
api_list_sources,
api_sync_source,
api_reset_source_watermark,
api_source_quarantine,
api_ci_diff,
ContractsStudioProps(..),
show_contracts_studio,
api_list_contracts,
api_verify_contracts,
api_blast_radius,
CopilotMetricHint(..),
CopilotStudioProps(..),
show_copilot_studio,
api_copilot_ask,
api_copilot_triage,
api_copilot_history,
api_copilot_clear,
webhook_sensor,
post_mcp,
job_scheduler_tick,
job_worker_tick,
job_recovery_tick

use Api
use Arvo.ApiTokens
use Arvo.Auth
use Arvo.Changeset
use Arvo.Flash
use Arvo.Form
use Arvo.Inertia
use Arvo.Live
use Arvo.Modb.Sessions
use Arvo.Session
use Auth.Guard
use Auth.Oidc
use Auth.Rbac
use Command
use Crypto
use Date
use Engine.Bridge
use Engine.CiDiff
use Engine.Contracts
use Engine.Copilot
use Engine.Dag
use Engine.Executor
use Engine.Ingest
use Engine.Introspect{ColumnEdge, ColumnMeta}
use Engine.Metrics
use Engine.Runner
use Json
use Manifest.Config
use Mcp.Server
use Store.ControlPlane
use Store.Schema{
  AlertReceipt,
  ApiTokenView,
  AssetRecord,
  AuditItem,
  BridgeProposalRecord,
  CheckRecord,
  CopilotMessageRecord,
  DashboardCardRecord,
  ObservationRecord,
  PartitionStateRecord,
  RunRecord,
  ScheduleRuntimeRecord,
  SearchHitView,
  SourceStateRecord,
  StageWorldMeta,
  StepRunRecord,
  StoreError,
  UserView,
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
  scopes: List(Text)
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
  users: List(UserView)
  api_tokens: List(ApiTokenView)
  bridge_proposals: List(BridgeProposalRecord)
  role_policies: Json
end

struct MetricCatalogView
  key: Text
  label: Text
  asset: Text
  measure: Text
  format: Text
  dimensions: List(Text)
  time_dimension: Option(Text)
  min_group_size: Int
  effective_min_group_size: Int
  privacy_tags: List(Text)
  certified: Bool
end

struct MetricsStudioProps
  project_name: Text
  active_env: Text
  policy_min_group_size: Int
  metrics: List(MetricCatalogView)
  dashboards: List(DashboardCardRecord)
  virtual_envs: List(VirtualEnvSnapshot)
  danabook_url: Option(Text)
end

struct SourceCatalogView
  key: Text
  connector: Text
  description: Text
  owner: Text
  group: Text
  format: Text
  pagination: Text
  write_mode: Text
  primary_key: Option(Text)
  cursor_field: Option(Text)
  drift_policy: Text
  target_table: Text
  quarantine_table: Text
  schedule: Option(Text)
  tags: List(Text)
  declared_schema_json: Text
  state: Option(SourceStateRecord)
end

struct SourcesStudioProps
  project_name: Text
  active_env: Text
  sources: List(SourceCatalogView)
end

struct ContractsStudioProps
  project_name: Text
  active_env: Text
  ledger_verified: Bool
  ledger_tip_hash: Text
  ledger_entries: Int
  contracts: List(Contracts.ContractCatalogView)
  virtual_envs: List(VirtualEnvSnapshot)
end

struct CopilotMetricHint
  key: Text
  label: Text
  asset: Text
  format: Text
  dimensions: List(Text)
  time_dimension: Option(Text)
  min_group_size: Int
end

struct CopilotStudioProps
  project_name: Text
  active_env: Text
  llm_configured: Bool
  failed_runs: Int
  breached_contracts: Int
  quarantined_sources: Int
  ledger_verified: Bool
  ledger_tip_hash: Text
  metrics: List(CopilotMetricHint)
  history: List(CopilotMessageRecord)
end

struct LoginProps
  auth_required: Bool
  default_email: Text
  oidc_enabled: Bool
  oidc_provider: Option(Text)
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
    Inertia.page_contract[MetricsStudioProps, SharedProps](
      "MetricsStudio",
      ["/metrics"],
      Inertia.Of,
      Inertia.Of
    ),
    Inertia.page_contract[SourcesStudioProps, SharedProps](
      "SourcesStudio",
      ["/sources"],
      Inertia.Of,
      Inertia.Of
    ),
    Inertia.page_contract[ContractsStudioProps, SharedProps](
      "ContractsStudio",
      ["/contracts"],
      Inertia.Of,
      Inertia.Of
    ),
    Inertia.page_contract[CopilotStudioProps, SharedProps](
      "CopilotStudio",
      ["/copilot"],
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
      AuthInfo(
        id: p.id,
        email: p.email,
        display_name: p.display_name,
        role: p.role,
        mode: p.mode,
        scopes: p.scopes
      ).to_json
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

fn require_action(
  req: Api.Request,
  rf: ReadFiles,
  clock: Clock,
  env: Env,
  min_role: Text,
  scope: Text
) : Result(Guard.OperatorPrincipal, AppError)
  Guard.authorize_action(req, rf, clock, env, min_role, scope).map_error(map_guard)
end

fn require_mutation_action(
  req: Api.Request,
  rf: ReadFiles,
  clock: Clock,
  env: Env,
  min_role: Text,
  scope: Text
) : Result(Guard.OperatorPrincipal, AppError)
  p = try require_action(req, rf, clock, env, min_role, scope)
  case p.session
    Some(sess):
      if not Auth.require_csrf(req, sess)
        return Error(AppForbidden(reason: "CSRF token mismatch"))
      end
    None: Unit
  end
  Ok(p)
end

fn require_auth_for_mutation(
  req: Api.Request,
  rf: ReadFiles,
  clock: Clock,
  env: Env
) : Result(Guard.OperatorPrincipal, AppError)
  require_mutation_action(req, rf, clock, env, "operator", "assets:write")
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
        Config.DanaAsset(file: f, allow_export: _, dialect: _, args: _): f
        Config.SqlAsset(file: f, dialect: _, db: _): f
        Config.KeelAsset(tool: t, args: args): "#{t} #{args.join(" ")}".trim
        Config.CommandAsset(cmd: c): c
        Config.SourceAsset(source_key: sk, connector: conn): "source:#{conn}:#{sk}"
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
  oidc_st = Oidc.load_oidc_settings(env)
  props = LoginProps(
    auth_required: Guard.auth_required?(env),
    default_email: (env.get("DANAFLOW_ADMIN_EMAIL") or "admin@danaflow.local").trim,
    oidc_enabled: oidc_st is Some(_),
    oidc_provider: oidc_st.map(fn(s) Oidc.provider_display_name(s.provider) end)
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
  active? = try ControlPlane.check_user_active(files.read_only, dbp, user.id).map_error(map_store)
  if not active?
    return Ok(
      Inertia.validation_error(req, rng, key, "/login", {"email": ["Account is disabled"]}, sec?)
    )
  end
  _touched = ControlPlane.touch_user_login(files, dbp, clock, user.id, user.email)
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

## `GET /auth/oidc/login` — Redirects browser to configured OIDC/OAuth2 provider with PKCE.
fn oidc_login(
  req: Api.Request,
  rng: SecureRandom,
  clock: Clock,
  net: Network,
  env: Env
) : Result(Api.Response, AppError)
  key = try Guard.app_secret_key(env).map_error(map_guard)
  ret = Api.query_param(req, "return_to")
  Oidc.start_sso_login(env, key, rng, clock, net, ret).map_error(
    fn(reason) AppBadRequest(reason: reason) end
  )
end

## `GET /auth/oidc/callback` — Verifies provider token/claims, JIT-provisions user, and creates session.
fn oidc_callback(
  req: Api.Request,
  files: Files,
  rng: SecureRandom,
  clock: Clock,
  net: Network,
  env: Env
) : Result(Api.Response, AppError)
  key = try Guard.app_secret_key(env).map_error(map_guard)
  (st, cfg, ident) = try Oidc.complete_sso_callback(env, req, key, clock, net).map_error(
    fn(reason) AppBadRequest(reason: "OIDC login failed: #{reason}") end
  )
  jit_role = Oidc.resolve_jit_role(st, ident.email)
  uview = try ControlPlane.upsert_oidc_user(
    files,
    db_path(env),
    clock,
    rng,
    ident.email,
    ident.name or ident.email,
    jit_role,
    ident.provider_id,
    ident.subject
  ).map_error(map_store)
  if not uview.active
    return Error(AppForbidden(reason: "user account '#{uview.email}' is disabled"))
  end
  sec? = Guard.secure_cookies?(env)
  scfg = Guard.session_cfg(env)
  (sess, cookie_val) = try Sessions.create(
    files,
    sessions_db_path(env),
    rng,
    clock,
    key,
    uview.id,
    scfg
  ).map_error(fn(e) AppServerFailed(reason: "session create failed: #{e}") end)
  pname = Oidc.provider_display_name(st.provider)
  redir = Flash.attach(
    Inertia.redirect(ident.return_to),
    rng,
    key,
    Flash.with_notice("Signed in via #{pname} as #{uview.email} (#{uview.role})"),
    sec?
  )
  res = Auth.login_response(redir, sess, cookie_val, scfg)
  Ok(Oidc.clear_state_cookie(res, cfg))
end

## `GET /` — Asset Graph & Column/Privacy Lineage Control Plane (`ReadFiles`-only).
fn show_asset_graph(
  req: Api.Request,
  rf: ReadFiles,
  cmd: Command,
  net: Network,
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
  snap = try ControlPlane.read_asset_graph_snapshot(rf, dbp, 15).map_error(map_store)
  prev_state = snap.last_state
  plan = try Dag.plan_execution(rf, m, prev_state, [], None, false).map_error(
    fn(e) AppBadRequest(reason: Dag.dag_err_text(e)) end
  )
  stored_assets = snap.assets
  graph = if not stored_assets.empty?
    Introspect.graph_from_cached_columns(
      stored_assets.map(fn(a) (a.key, a.deps, a.columns_json) end)
    )
  else
    (_, g) = Introspect.build_lineage_graph(rf, cmd, net, env, m, plan.topo_order)
    g
  end
  assets = if stored_assets.empty?: fallback_assets_ro(rf, m, plan) else: stored_assets
  active_envs = snap.virtual_envs
  runs = snap.runs
  worlds = snap.worlds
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
  net: Network,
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
  snap = try ControlPlane.read_asset_detail_snapshot(rf, dbp, key).map_error(map_store)
  prev_state = snap.last_state
  plan = try Dag.plan_execution(rf, m, prev_state, [], None, false).map_error(
    fn(e) AppBadRequest(reason: Dag.dag_err_text(e)) end
  )
  stored_assets = snap.assets
  graph = if not stored_assets.empty?
    Introspect.graph_from_cached_columns(
      stored_assets.map(fn(a) (a.key, a.deps, a.columns_json) end)
    )
  else
    (_, g) = Introspect.build_lineage_graph(rf, cmd, net, env, m, plan.topo_order)
    g
  end
  asset_rec = case stored_assets.find(fn(x) x.key == key end)
    Some(a): a
    None:
      fb = fallback_assets_ro(rf, m, plan).find(fn(x) x.key == key end)
      try fb.or_fail(AppNotFound(reason: "asset '#{key}' not found"))
  end
  cols = graph.assets_columns.get(key) or []
  edges = graph.edges.filter(fn(e) e.from_asset == key or e.to_asset == key end)
  obs = snap.observations
  chks = snap.checks
  parts = snap.partitions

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

  recent_steps = snap.recent_steps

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
  snap = try ControlPlane.read_runs_timeline_snapshot(rf, dbp, run_id, 40).map_error(map_store)
  runs = snap.runs
  sel = snap.selected_run
  steps = snap.steps
  checks = snap.checks
  worlds = snap.worlds
  venvs = snap.virtual_envs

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
  snap = try ControlPlane.read_schedules_snapshot(rf, dbp, 30).map_error(map_store)
  scheds = snap.schedules
  alerts = snap.alerts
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

fn build_metric_catalog(rf: ReadFiles, m: Config.Manifest) : List(MetricCatalogView)
  var out = []
  for mt in m.metrics
    eff_k = case m.assets.find(fn(a) a.key == mt.asset end)
      Some(asset): Metrics.effective_min_group_size(rf, m, mt, asset)
      None: mt.min_group_size
    end
    out = out.append(
      MetricCatalogView(
        key: mt.key,
        label: mt.label,
        asset: mt.asset,
        measure: mt.measure,
        format: mt.format,
        dimensions: mt.dimensions,
        time_dimension: mt.time_dimension,
        min_group_size: mt.min_group_size,
        effective_min_group_size: eff_k,
        privacy_tags: mt.privacy_tags,
        certified: mt.certified
      )
    )
  end
  out
end

fn parse_metric_filters(body: Json) : Result(List(Metrics.MetricFilter), AppError)
  raw = body.list_at("filters") or []
  var out = []
  for item in raw
    case item
      Json.Object(fm):
        col = (item.text_at("column") or "").trim
        if col.empty?
          return Error(AppBadRequest(reason: "each filter requires a non-empty 'column'"))
        end
        op = (item.text_at("op") or "=").trim
        val = case fm.get("value")
          Some(Json.String(s)): s
          Some(Json.Array(vs)):
            vs.map(
              fn(v)
                case v
                  Json.String(s2): s2
                  Json.Null | Json.Boolean(_) | Json.Number(_) | Json.Array(_) | Json.Object(_):
                    v.to_text
                end
              end
            ).join(", ")
          Some(v): v.to_text
          None: ""
        end
        out = out.append(Metrics.MetricFilter(column: col, op: op, value: val))
      Json.Null | Json.Boolean(_) | Json.Number(_) | Json.String(_) | Json.Array(_):
        return Error(AppBadRequest(reason: "each filter entry must be a JSON object"))
    end
  end
  Ok(out)
end

## `GET /metrics` — Governed Semantic Layer & Zero-Cost BI Studio (`ReadFiles`-only).
fn show_metrics_studio(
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
  m = try Config.load_manifest(rf, Runner.manifest_path(env), env).map_error(
    fn(e) AppServerFailed(reason: Config.config_err_text(e)) end
  )
  env_name = Runner.env_name_from_env(env)
  prof = Config.active_env_profile(m, env_name)
  dbp = db_path(env)
  cards = if rf.exists?(dbp)
    try ControlPlane.list_dashboards(rf, dbp).map_error(map_store)
  else
    []
  end
  venvs = if rf.exists?(dbp)
    snap = try ControlPlane.read_asset_graph_snapshot(rf, dbp, 5).map_error(map_store)
    snap.virtual_envs
  else
    []
  end
  fk = flash_key(env)
  (flash, had_f) = Flash.take(req, fk)
  props = MetricsStudioProps(
    project_name: m.project.name,
    active_env: prof.virtual_env,
    policy_min_group_size: Metrics.policy_min_group_size(rf, m),
    metrics: build_metric_catalog(rf, m),
    dashboards: cards,
    virtual_envs: venvs,
    danabook_url: env.get("DANABOOK_URL")
  )
  res = Inertia.render(
    req,
    cfg,
    "MetricsStudio",
    json_to_obj(props.to_json),
    make_shared(Some(principal), flash, m.project.name, env)
  )
  Ok(Flash.clear_if_present(res, had_f, Guard.secure_cookies?(env)))
end

## `GET /api/metrics` — Lists governed metrics declared in `danaflow.toml`.
fn api_list_metrics(
  req: Api.Request,
  rf: ReadFiles,
  clock: Clock,
  env: Env
) : Result(Api.Response, AppError)
  _p = try require_action(req, rf, clock, env, "viewer", "metrics:read")
  m = try Config.load_manifest(rf, Runner.manifest_path(env), env).map_error(
    fn(e) AppServerFailed(reason: Config.config_err_text(e)) end
  )
  env_name = Runner.env_name_from_env(env)
  prof = Config.active_env_profile(m, env_name)
  Ok(
    Api.json_response(
      200,
      Json.Object({
        "project": Json.String(m.project.name),
        "active_env": Json.String(prof.virtual_env),
        "policy_min_group_size": Json.int(Metrics.policy_min_group_size(rf, m)),
        "metrics": build_metric_catalog(rf, m).to_json
      })
    )
  )
end

## `POST /api/metrics/query` — Compiles & runs a governed semantic metric query with k-anonymity.
fn api_query_metric(
  req: Api.Request,
  rf: ReadFiles,
  cmd: Command,
  net: Network,
  clock: Clock,
  env: Env
) : Result(Api.Response, AppError)
  p = try require_mutation_action(req, rf, clock, env, "analyst", "metrics:query")
  body = try parse_body(req)
  mk = case body.text_at("metric")
    Some(s) if not s.trim.empty?: s.trim
    Some(_) | None: (body.text_at("metric_key") or "").trim
  end
  return Error(AppBadRequest(reason: "metric is required")) if mk.empty?
  dims_raw = str_list_field(body, "dimensions")
  dims = if dims_raw.empty?: str_list_field(body, "by") else: dims_raw
  filters = try parse_metric_filters(body)
  lim = body.int_at("limit") or 100
  venv = body.text_at("virtual_env")
  m = try Config.load_manifest(rf, Runner.manifest_path(env), env).map_error(
    fn(e) AppServerFailed(reason: Config.config_err_text(e)) end
  )
  role_floor = if p.role == "admin"
    0
  else
    Rbac.ceiling_min_group_size(Rbac.ceiling_for_role(p.role, m))
  end
  qreq = Metrics.MetricQueryRequest(
    metric_key: mk,
    dimensions: dims,
    filters: filters,
    limit: lim,
    virtual_env: venv
  )
  qres = try Metrics.execute_metric_query_with_floor(rf, cmd, net, env, m, qreq, role_floor).map_error(
    fn(e) AppBadRequest(reason: e) end
  )
  Ok(Api.json_response(200, qres.to_json))
end

## `GET /api/dashboards` — Lists saved governed BI cards in `.danaflow.modb`.
fn api_list_dashboards(
  req: Api.Request,
  rf: ReadFiles,
  clock: Clock,
  env: Env
) : Result(Api.Response, AppError)
  _p = try require_action(req, rf, clock, env, "viewer", "metrics:read")
  dbp = db_path(env)
  cards = if rf.exists?(dbp)
    try ControlPlane.list_dashboards(rf, dbp).map_error(map_store)
  else
    []
  end
  Ok(Api.json_response(200, Json.Object({"dashboards": cards.to_json})))
end

## `POST /api/dashboards` — Saves a governed dashboard card to `.danaflow.modb` + `_modb_audit`.
fn api_save_dashboard(
  req: Api.Request,
  files: Files,
  clock: Clock,
  rng: SecureRandom,
  env: Env
) : Result(Api.Response, AppError)
  p = try require_mutation_action(req, files.read_only, clock, env, "analyst", "dashboards:write")
  body = try parse_body(req)
  title = (body.text_at("title") or "").trim
  return Error(AppBadRequest(reason: "title is required")) if title.empty?
  mk = case body.text_at("metric_key")
    Some(s) if not s.trim.empty?: s.trim
    Some(_) | None: (body.text_at("metric") or "").trim
  end
  return Error(AppBadRequest(reason: "metric_key is required")) if mk.empty?
  m = try Config.load_manifest(files.read_only, Runner.manifest_path(env), env).map_error(
    fn(e) AppServerFailed(reason: Config.config_err_text(e)) end
  )
  _mt = try (m.metrics.find(fn(mt) mt.key == mk end)).or_fail(
    AppBadRequest(reason: "unknown metric '#{mk}'")
  )
  dims = str_list_field(body, "dimensions")
  filters_json = case body.list_at("filters")
    Some(fs): Json.Array(fs).to_text
    None: (body.text_at("filters_json") or "[]").trim
  end
  raw_chart = (body.text_at("chart_type") or "bar").trim.ascii_lowercase
  chart_type = if ["bar", "line", "kpi", "table"].contains?(raw_chart): raw_chart else: "bar"
  lim = body.int_at("limit") or 100
  card = try ControlPlane.save_dashboard_card(
    files,
    db_path(env),
    clock,
    rng,
    title,
    mk,
    dims,
    filters_json,
    chart_type,
    lim,
    p.email
  ).map_error(map_store)
  Ok(publish_ws(Api.json_response(201, Json.Object({"card": card.to_json})), "dashboard.saved"))
end

## `POST /api/dashboards/:id/delete` — Deletes a saved dashboard card from `.danaflow.modb`.
fn api_delete_dashboard(
  req: Api.Request,
  files: Files,
  clock: Clock,
  env: Env,
  id: Text
) : Result(Api.Response, AppError)
  p = try require_mutation_action(req, files.read_only, clock, env, "analyst", "dashboards:write")
  deleted = try ControlPlane.delete_dashboard_card(
    files,
    db_path(env),
    clock,
    id,
    p.email
  ).map_error(map_store)
  if not deleted
    return Error(AppNotFound(reason: "dashboard card '#{id}' not found"))
  end
  Ok(
    publish_ws(
      Api.json_response(200, Json.Object({"deleted": Json.Boolean(true), "id": Json.String(id)})),
      "dashboard.deleted"
    )
  )
end

fn build_source_catalog(m: Config.Manifest, states: List(SourceStateRecord)) : List(SourceCatalogView)
  by_k = states.map(fn(st) (st.source_key, st) end).to_map
  m.sources.map(
    fn(s)
      var sch_obj = {}
      for (ck, cv) in s.schema.entries
        sch_obj = sch_obj.set(ck, Json.String(cv))
      end
      SourceCatalogView(
        key: s.key,
        connector: s.connector,
        description: s.description,
        owner: s.owner,
        group: s.group,
        format: s.format,
        pagination: s.pagination,
        write_mode: s.write_mode,
        primary_key: s.primary_key,
        cursor_field: s.cursor_field,
        drift_policy: s.drift_policy,
        target_table: s.target_table,
        quarantine_table: s.quarantine_table,
        schedule: s.schedule,
        tags: s.tags,
        declared_schema_json: Json.Object(sch_obj).to_text,
        state: by_k.get(s.key)
      )
    end
  )
end

fn source_sync_result_json(r: Ingest.SourceSyncResult) : Json
  wm_j = case r.new_watermark
    Some(w): Json.String(w)
    None: Json.Null
  end
  st_j = case r.state_opt
    Some(st): st.to_json
    None: Json.Null
  end
  Json.Object({
    "ok": Json.Boolean(r.ok),
    "source_key": Json.String(r.source_key),
    "connector": Json.String(r.connector),
    "relation": Json.String(r.relation),
    "quarantine_relation": Json.String(r.quarantine_relation),
    "dialect": Json.String(r.dialect),
    "write_mode": Json.String(r.write_mode),
    "drift_policy": Json.String(r.drift_policy),
    "pages_fetched": Json.int(r.pages_fetched),
    "rows_fetched": Json.int(r.rows_fetched),
    "rows_loaded": Json.int(r.rows_loaded),
    "row_count": Json.int(r.row_count),
    "quarantine_rows": Json.int(r.quarantine_rows),
    "new_watermark": wm_j,
    "schema_json": Json.String(r.schema_json),
    "drift_events_json": Json.String(r.drift_events_json),
    "state": st_j
  })
end

## `GET /sources` — Declarative Zero-Vendor Ingestion & Schema Drift Studio (`ReadFiles`-only).
fn show_sources_studio(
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
  m = try Config.load_manifest(rf, Runner.manifest_path(env), env).map_error(
    fn(e) AppServerFailed(reason: Config.config_err_text(e)) end
  )
  env_name = Runner.env_name_from_env(env)
  prof = Config.active_env_profile(m, env_name)
  dbp = db_path(env)
  states = if rf.exists?(dbp)
    try ControlPlane.list_source_states(rf, dbp).map_error(map_store)
  else
    []
  end
  fk = flash_key(env)
  (flash, had_f) = Flash.take(req, fk)
  props = SourcesStudioProps(
    project_name: m.project.name,
    active_env: prof.virtual_env,
    sources: build_source_catalog(m, states)
  )
  res = Inertia.render(
    req,
    cfg,
    "SourcesStudio",
    json_to_obj(props.to_json),
    make_shared(Some(principal), flash, m.project.name, env)
  )
  Ok(Flash.clear_if_present(res, had_f, Guard.secure_cookies?(env)))
end

## `GET /api/sources` — Lists declared `[source.*]` connectors and MoDB watermark/drift state.
fn api_list_sources(
  req: Api.Request,
  rf: ReadFiles,
  clock: Clock,
  env: Env
) : Result(Api.Response, AppError)
  _p = try Guard.authorize_request(req, rf, clock, env).map_error(map_guard)
  m = try Config.load_manifest(rf, Runner.manifest_path(env), env).map_error(
    fn(e) AppServerFailed(reason: Config.config_err_text(e)) end
  )
  env_name = Runner.env_name_from_env(env)
  prof = Config.active_env_profile(m, env_name)
  dbp = db_path(env)
  states = if rf.exists?(dbp)
    try ControlPlane.list_source_states(rf, dbp).map_error(map_store)
  else
    []
  end
  Ok(
    Api.json_response(
      200,
      Json.Object({
        "project": Json.String(m.project.name),
        "active_env": Json.String(prof.virtual_env),
        "sources": build_source_catalog(m, states).to_json
      })
    )
  )
end

## `POST /api/sources/:key/sync` — Runs incremental or full-refresh ingestion + drift policy enforcement.
fn api_sync_source(
  req: Api.Request,
  files: Files,
  cmd: Command,
  net: Network,
  clock: Clock,
  rng: SecureRandom,
  env: Env,
  key: Text
) : Result(Api.Response, AppError)
  p = try require_mutation_action(req, files.read_only, clock, env, "operator", "sources:write")
  body = try parse_body(req)
  m = try Config.load_manifest(files.read_only, Runner.manifest_path(env), env).map_error(
    fn(e) AppServerFailed(reason: Config.config_err_text(e)) end
  )
  _sdef = try (m.sources.find(fn(s) s.key == key end)).or_fail(
    AppNotFound(reason: "source '#{key}' not found")
  )
  full_refresh? = body.bool_at("full_refresh") or false
  stage? = body.bool_at("stage") or false
  rid = if stage?: "api_stage_#{rng.bytes(2).to_hex}" else: "api"
  stage_opt = if stage?: Some("stage_#{rid}") else: None
  sres = try Ingest.sync_source(
    files,
    cmd,
    net,
    clock,
    env,
    m,
    key,
    full_refresh?,
    stage_opt,
    rid,
    p.email
  ).map_error(fn(e) AppBadRequest(reason: e) end)
  Ok(publish_ws(Api.json_response(200, source_sync_result_json(sres)), "source.synced"))
end

## `POST /api/sources/:key/reset-watermark` — Clears incremental watermark for a source.
fn api_reset_source_watermark(
  req: Api.Request,
  files: Files,
  clock: Clock,
  env: Env,
  key: Text
) : Result(Api.Response, AppError)
  p = try require_mutation_action(req, files.read_only, clock, env, "operator", "sources:write")
  m = try Config.load_manifest(files.read_only, Runner.manifest_path(env), env).map_error(
    fn(e) AppServerFailed(reason: Config.config_err_text(e)) end
  )
  sdef = try (m.sources.find(fn(s) s.key == key end)).or_fail(
    AppNotFound(reason: "source '#{key}' not found")
  )
  env_name = Runner.env_name_from_env(env)
  prof = Config.active_env_profile(m, env_name)
  (_uri, dialect) = Ingest.resolve_source_target_db(m, sdef, env_name)
  trel = Ingest.resolve_relation_name(prof.virtual_env, sdef.target_table, dialect)
  qrel = Ingest.resolve_relation_name(prof.virtual_env, sdef.quarantine_table, dialect)
  st = try ControlPlane.reset_source_watermark(
    files,
    db_path(env),
    clock,
    sdef.key,
    sdef.connector,
    trel,
    qrel,
    p.email
  ).map_error(map_store)
  Ok(
    publish_ws(
      Api.json_response(200, Json.Object({"ok": Json.Boolean(true), "state": st.to_json})),
      "source.watermark_reset"
    )
  )
end

## `GET /api/sources/:key/quarantine` — Previews quarantined drift rows for a source (`ReadFiles`-only).
fn api_source_quarantine(
  req: Api.Request,
  rf: ReadFiles,
  cmd: Command,
  net: Network,
  clock: Clock,
  env: Env,
  key: Text,
  limit: Option(Text)
) : Result(Api.Response, AppError)
  _p = try require_action(req, rf, clock, env, "viewer", "assets:read")
  m = try Config.load_manifest(rf, Runner.manifest_path(env), env).map_error(
    fn(e) AppServerFailed(reason: Config.config_err_text(e)) end
  )
  _sdef = try (m.sources.find(fn(s) s.key == key end)).or_fail(
    AppNotFound(reason: "source '#{key}' not found")
  )
  lim = (limit or "").trim.to_int or 50
  payload = try Ingest.preview_quarantine(rf, cmd, net, env, m, key, lim).map_error(
    fn(e) AppBadRequest(reason: e) end
  )
  Ok(Api.json_response(200, payload))
end

## `POST /api/ci-diff` — Runs isolated PR data impact + governed semantic metric KPI diff.
fn api_ci_diff(
  req: Api.Request,
  files: Files,
  cmd: Command,
  net: Network,
  clock: Clock,
  rng: SecureRandom,
  env: Env
) : Result(Api.Response, AppError)
  p = try require_mutation_action(req, files.read_only, clock, env, "analyst", "contracts:read")
  body = try parse_body(req)
  opts = CiDiff.CiDiffOptions(
    base_env: (body.text_at("base_env") or "prod").trim,
    head_env: (body.text_at("head_env") or "pr_stage").trim,
    selectors: str_list_field(body, "selectors"),
    git_diff_ref: body.text_at("git_diff"),
    stale_only: body.bool_at("stale_only") or false,
    all_metrics: body.bool_at("all_metrics") or false,
    fail_on_breaking: body.bool_at("fail_on_breaking") or false,
    github_pr: None,
    github_repo: None,
    github_api_base: None
  )
  report = try CiDiff.run_ci_diff(
    files,
    cmd,
    net,
    clock,
    rng,
    env,
    opts,
    p.email
  ).map_error(fn(e) AppBadRequest(reason: e) end)
  Ok(publish_ws(Api.json_response(200, report.to_json), "ci_diff.completed"))
end

## `GET /contracts` — Data Contracts, Freshness SLAs & Blast-Radius Incident Center (`ReadFiles`-only).
fn show_contracts_studio(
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
  m = try Config.load_manifest(rf, Runner.manifest_path(env), env).map_error(
    fn(e) AppServerFailed(reason: Config.config_err_text(e)) end
  )
  env_name = Runner.env_name_from_env(env)
  prof = Config.active_env_profile(m, env_name)
  dbp = db_path(env)
  catalog = Contracts.build_contract_catalog(rf, dbp, m)
  venvs = if rf.exists?(dbp)
    case ControlPlane.list_virtual_envs(rf, dbp)
      Ok(vs): vs.filter(fn(v) v.env_name == prof.virtual_env end)
      Error(_): []
    end
  else
    []
  end
  (ver, tip, cnt) = if rf.exists?(dbp)
    case ControlPlane.verify_ledger(rf, dbp)
      Ok(rep): (true, rep.audit.last_hash, rep.audit.entry_count)
      Error(_): (false, "", 0)
    end
  else
    (false, "", 0)
  end
  fk = flash_key(env)
  (flash, had_f) = Flash.take(req, fk)
  props = ContractsStudioProps(
    project_name: m.project.name,
    active_env: prof.virtual_env,
    ledger_verified: ver,
    ledger_tip_hash: tip,
    ledger_entries: cnt,
    contracts: catalog,
    virtual_envs: venvs
  )
  res = Inertia.render(
    req,
    cfg,
    "ContractsStudio",
    json_to_obj(props.to_json),
    make_shared(Some(principal), flash, m.project.name, env)
  )
  Ok(Flash.clear_if_present(res, had_f, Guard.secure_cookies?(env)))
end

## `GET /api/contracts` — Lists data contracts with statuses & blast radius, or ODCS YAML (`?format=odcs`).
fn api_list_contracts(
  req: Api.Request,
  rf: ReadFiles,
  clock: Clock,
  env: Env
) : Result(Api.Response, AppError)
  _p = try require_action(req, rf, clock, env, "viewer", "contracts:read")
  m = try Config.load_manifest(rf, Runner.manifest_path(env), env).map_error(
    fn(e) AppServerFailed(reason: Config.config_err_text(e)) end
  )
  fmt = (Api.query_param(req, "format") or "").trim.ascii_lowercase
  if fmt == "odcs" or fmt == "yaml"
    yaml = Contracts.render_odcs_yaml(
      m,
      Api.query_param(req, "asset_key"),
      Api.query_param(req, "contract_key")
    )
    return Ok(
      Api.Response(
        status: 200,
        headers: [("Content-Type", "text/yaml; charset=utf-8")],
        body: yaml.bytes
      )
    )
  end
  env_name = Runner.env_name_from_env(env)
  prof = Config.active_env_profile(m, env_name)
  catalog = Contracts.build_contract_catalog(rf, db_path(env), m)
  Ok(
    Api.json_response(
      200,
      Json.Object({
        "project": Json.String(m.project.name),
        "virtual_env": Json.String(prof.virtual_env),
        "contracts": catalog.to_json
      })
    )
  )
end

## `POST /api/contracts/verify` — Verifies declarative `[contract.*]` rules and freshness SLAs.
fn api_verify_contracts(
  req: Api.Request,
  files: Files,
  cmd: Command,
  net: Network,
  clock: Clock,
  env: Env
) : Result(Api.Response, AppError)
  p = try require_mutation_action(req, files.read_only, clock, env, "operator", "contracts:write")
  m = try Config.load_manifest(files.read_only, Runner.manifest_path(env), env).map_error(
    fn(e) AppServerFailed(reason: Config.config_err_text(e)) end
  )
  body = try parse_body(req)
  asset_opt = case body.text_at("asset_key")
    Some(s) if not s.trim.empty?: Some(s.trim)
    Some(_) | None: None
  end
  contract_opt = case body.text_at("contract_key")
    Some(s) if not s.trim.empty?: Some(s.trim)
    Some(_) | None: None
  end
  venv_opt = case body.text_at("virtual_env")
    Some(s) if not s.trim.empty?: Some(s.trim)
    Some(_) | None: None
  end
  strict? = body.bool_at("strict") or false
  notify? = body.bool_at("notify") or false
  rep = try Contracts.verify_contracts(
    files,
    cmd,
    net,
    clock,
    env,
    m,
    asset_opt,
    contract_opt,
    venv_opt,
    true,
    true,
    notify?,
    strict?,
    p.email
  ).map_error(fn(e) AppBadRequest(reason: e) end)
  Ok(publish_ws(Api.json_response(200, rep.to_json), "contracts.verified"))
end

## `GET /api/contracts/blast-radius/:asset` — Computes downstream blast radius (`ReadFiles`-only).
fn api_blast_radius(
  req: Api.Request,
  rf: ReadFiles,
  clock: Clock,
  env: Env,
  asset: Text
) : Result(Api.Response, AppError)
  _p = try require_action(req, rf, clock, env, "viewer", "contracts:read")
  m = try Config.load_manifest(rf, Runner.manifest_path(env), env).map_error(
    fn(e) AppServerFailed(reason: Config.config_err_text(e)) end
  )
  clean_a = asset.trim
  _exists = try (m.assets.find(fn(a) a.key == clean_a end)).or_fail(
    AppNotFound(reason: "asset '#{clean_a}' not found")
  )
  dbp = db_path(env)
  dashboards = if rf.exists?(dbp)
    case ControlPlane.list_dashboards(rf, dbp)
      Ok(ds): ds
      Error(_): []
    end
  else
    []
  end
  blast = Contracts.compute_blast_radius(m, clean_a, dashboards)
  Ok(Api.json_response(200, blast.to_json))
end

## `GET /copilot` — Governed AI Analyst (`Ask DanaFlow`) & Incident Triage Copilot (`ReadFiles`-only).
fn show_copilot_studio(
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
  m = try Config.load_manifest(rf, Runner.manifest_path(env), env).map_error(
    fn(e) AppServerFailed(reason: Config.config_err_text(e)) end
  )
  env_name = Runner.env_name_from_env(env)
  prof = Config.active_env_profile(m, env_name)
  dbp = db_path(env)
  pol_k = Metrics.policy_min_group_size(rf, m)

  failed_runs = if rf.exists?(dbp)
    case ControlPlane.list_runs(rf, dbp, 30)
      Ok(rs): rs.filter(fn(r) r.status == "failed" end).size
      Error(_): 0
    end
  else
    0
  end
  breached_c = if rf.exists?(dbp)
    case ControlPlane.list_contract_statuses(rf, dbp)
      Ok(cs): cs.filter(fn(c) c.status == "breached" or c.status == "stale" end).size
      Error(_): 0
    end
  else
    0
  end
  quarantined_s = if rf.exists?(dbp)
    case ControlPlane.list_source_states(rf, dbp)
      Ok(ss): ss.filter(fn(s) s.last_sync_status == "failed" or s.total_quarantine_rows > 0 end).size
      Error(_): 0
    end
  else
    0
  end
  history = if rf.exists?(dbp)
    case ControlPlane.list_copilot_messages(rf, dbp, 25)
      Ok(hs): hs
      Error(_): []
    end
  else
    []
  end
  (ver, tip) = if rf.exists?(dbp)
    case ControlPlane.verify_ledger(rf, dbp)
      Ok(rep): (true, rep.audit.last_hash)
      Error(_): (false, "")
    end
  else
    (false, "")
  end
  hints = m.metrics.map(
    fn(mt)
      eff_k = if pol_k > mt.min_group_size: pol_k else: mt.min_group_size
      CopilotMetricHint(
        key: mt.key,
        label: mt.label,
        asset: mt.asset,
        format: mt.format,
        dimensions: mt.dimensions,
        time_dimension: mt.time_dimension,
        min_group_size: eff_k
      )
    end
  )

  fk = flash_key(env)
  (flash, had_f) = Flash.take(req, fk)
  props = CopilotStudioProps(
    project_name: m.project.name,
    active_env: prof.virtual_env,
    llm_configured: Copilot.llm_configured?(env),
    failed_runs: failed_runs,
    breached_contracts: breached_c,
    quarantined_sources: quarantined_s,
    ledger_verified: ver,
    ledger_tip_hash: tip,
    metrics: hints,
    history: history
  )
  res = Inertia.render(
    req,
    cfg,
    "CopilotStudio",
    json_to_obj(props.to_json),
    make_shared(Some(principal), flash, m.project.name, env)
  )
  Ok(Flash.clear_if_present(res, had_f, Guard.secure_cookies?(env)))
end

## `POST /api/copilot/ask` — NL question -> governed `[metric.*]` SQL + FERPA k-anonymity execution.
fn api_copilot_ask(
  req: Api.Request,
  files: Files,
  cmd: Command,
  net: Network,
  clock: Clock,
  env: Env
) : Result(Api.Response, AppError)
  p = try require_mutation_action(req, files.read_only, clock, env, "analyst", "copilot:use")
  body = try parse_body(req)
  q = (body.text_at("question") or "").trim
  if q.empty?
    return Error(AppBadRequest(reason: "question is required"))
  end
  venv_opt = case body.text_at("virtual_env")
    Some(s) if not s.trim.empty?: Some(s.trim)
    Some(_) | None: None
  end
  m = try Config.load_manifest(files.read_only, Runner.manifest_path(env), env).map_error(
    fn(e) AppServerFailed(reason: Config.config_err_text(e)) end
  )
  rep = try Copilot.ask_metrics(
    files,
    cmd,
    net,
    clock,
    env,
    m,
    q,
    venv_opt,
    true,
    p.email
  ).map_error(fn(e) AppBadRequest(reason: e) end)
  Ok(publish_ws(Api.json_response(200, rep.to_json), "copilot.answered"))
end

## `POST /api/copilot/triage` — Correlates failures, contract breaches, quarantine, PSI drift & blast radius.
fn api_copilot_triage(
  req: Api.Request,
  files: Files,
  cmd: Command,
  net: Network,
  clock: Clock,
  env: Env
) : Result(Api.Response, AppError)
  p = try require_mutation_action(req, files.read_only, clock, env, "analyst", "copilot:use")
  body = try parse_body(req)
  run_opt = case body.text_at("run_id")
    Some(s) if not s.trim.empty?: Some(s.trim)
    Some(_) | None: None
  end
  asset_opt = case body.text_at("asset_key")
    Some(s) if not s.trim.empty?: Some(s.trim)
    Some(_) | None: None
  end
  contract_opt = case body.text_at("contract_key")
    Some(s) if not s.trim.empty?: Some(s.trim)
    Some(_) | None: None
  end
  m = try Config.load_manifest(files.read_only, Runner.manifest_path(env), env).map_error(
    fn(e) AppServerFailed(reason: Config.config_err_text(e)) end
  )
  dossier = try Copilot.triage_incident(
    files,
    cmd,
    net,
    clock,
    env,
    m,
    run_opt,
    asset_opt,
    contract_opt,
    true,
    p.email
  ).map_error(fn(e) AppBadRequest(reason: e) end)
  Ok(publish_ws(Api.json_response(200, dossier.to_json), "copilot.triaged"))
end

## `GET /api/copilot/history` — Lists persisted Copilot Q&A and triage records (`ReadFiles`-only).
fn api_copilot_history(
  req: Api.Request,
  rf: ReadFiles,
  clock: Clock,
  env: Env
) : Result(Api.Response, AppError)
  _p = try require_action(req, rf, clock, env, "viewer", "assets:read")
  rows = try ControlPlane.list_copilot_messages(rf, db_path(env), 30).map_error(map_store)
  Ok(Api.json_response(200, Json.Object({"history": rows.to_json})))
end

## `POST /api/copilot/clear` — Clears persisted Copilot session history.
fn api_copilot_clear(
  req: Api.Request,
  files: Files,
  clock: Clock,
  env: Env
) : Result(Api.Response, AppError)
  p = try require_mutation_action(req, files.read_only, clock, env, "analyst", "copilot:use")
  removed = try ControlPlane.clear_copilot_messages(files, db_path(env), clock, p.email).map_error(
    map_store
  )
  Ok(publish_ws(Api.json_response(200, Json.Object({"ok": Json.Boolean(true), "deleted": Json.int(removed)})), "copilot.cleared"))
end

## `GET /governance` — Cryptographic Ledger Proof, Policy, Search & Doctor (`ReadFiles`-only).
fn show_governance_audit(
  req: Api.Request,
  rf: ReadFiles,
  cmd: Command,
  net: Network,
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
  snap = try ControlPlane.read_governance_snapshot(rf, dbp, 40).map_error(map_store)
  led_ok = snap.ledger_verified
  tip = snap.ledger_tip_hash
  cnt = snap.ledger_entries
  man_res = Config.load_manifest(rf, Runner.manifest_path(env), env)
  stored_assets = snap.assets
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
      dj = if not stored_assets.empty?
        Executor.doctor_report_from_cached(rf, m, stored_assets)
      else
        Executor.doctor_report(rf, cmd, net, env, m)
      end
      (pt, dj)
    Error(ce): ("# manifest error: #{Config.config_err_text(ce)}", Json.Object({"ok": Json.Boolean(false)}))
  end
  venvs = snap.virtual_envs
  audit = snap.audit_feed
  clean_q = (q or "").trim
  hits = if clean_q.empty?
    []
  else
    try ControlPlane.search_control_plane(rf, dbp, clean_q, 25).map_error(map_store)
  end

  fk = flash_key(env)
  (flash, had_f) = Flash.take(req, fk)
  eff_m = case man_res
    Ok(m): m
    Error(_):
      case Config.parse_manifest_text("", env)
        Ok(m0): m0
        Error(_): stop "empty manifest"
      end
  end
  role_pols = Json.Array(Rbac.all_roles.map(fn(r) Rbac.role_policy_json(r, eff_m) end))
  vis_tokens = if Rbac.role_at_least?(principal.role, "admin")
    snap.api_tokens
  else
    snap.api_tokens.filter(fn(t) t.user_id == principal.id end)
  end
  vis_users = if Rbac.role_at_least?(principal.role, "admin")
    snap.users
  else
    snap.users.filter(fn(u) u.id == principal.id end)
  end
  props = GovernanceProps(
    ledger_verified: led_ok,
    ledger_tip_hash: tip,
    ledger_entries: cnt,
    policy_text: pol_txt,
    virtual_envs: venvs,
    audit_feed: audit,
    search_query: clean_q,
    search_hits: hits,
    doctor_json: doc_j,
    users: vis_users,
    api_tokens: vis_tokens,
    bridge_proposals: snap.bridge_proposals,
    role_policies: role_pols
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
  _p = try require_action(req, rf, clock, env, "viewer", "assets:read")
  assets = try ControlPlane.list_assets(rf, db_path(env)).map_error(map_store)
  Ok(Api.json_response(200, Json.Object({"assets": assets.to_json})))
end

## `GET /api/assets/:key/preview`
fn api_asset_preview(
  req: Api.Request,
  rf: ReadFiles,
  cmd: Command,
  net: Network,
  clock: Clock,
  env: Env,
  key: Text
) : Result(Api.Response, AppError)
  p = try require_action(req, rf, clock, env, "analyst", "assets:preview")
  m = try Config.load_manifest(rf, Runner.manifest_path(env), env).map_error(
    fn(e) AppServerFailed(reason: Config.config_err_text(e)) end
  )
  manifest_tags = case m.assets.find(fn(a) a.key == key end)
    Some(a): a.tags
    None: []
  end
  stored_tags = case ControlPlane.get_asset(rf, db_path(env), key)
    Ok(Some(sa)): sa.privacy_tags
    Ok(None) | Error(_): []
  end
  eff_tags = manifest_tags.concat(stored_tags).unique
  if not Rbac.can_preview_asset?(p.role, m, eff_tags)
    return Error(
      AppForbidden(
        reason: "role '#{p.role}' ceiling blocks previewing sensitive asset '#{key}' (tags: #{eff_tags.join(", ")})"
      )
    )
  end
  j = try Runner.preview_asset_data(rf, cmd, net, env, key).map_error(
    fn(e) AppNotFound(reason: e) end
  )
  Ok(Api.json_response(200, j))
end

## `POST /api/assets/:key/export-parquet` — Exports an asset relation to ZSTD Parquet (local or S3/R2).
fn api_export_parquet(
  req: Api.Request,
  files: Files,
  cmd: Command,
  net: Network,
  clock: Clock,
  env: Env,
  key: Text
) : Result(Api.Response, AppError)
  _p = try require_mutation_action(req, files.read_only, clock, env, "operator", "exports:write")
  body = try parse_body(req)
  out_opt = case body.text_at("output_path")
    Some(s) if not s.trim.empty?: Some(s.trim)
    Some(_) | None:
      case body.text_at("to")
        Some(s2) if not s2.trim.empty?: Some(s2.trim)
        Some(_) | None: None
      end
  end
  var part_by = []
  for item in body.list_at("partition_by") or []
    case item
      Json.String(s) if not s.trim.empty?: part_by = part_by.append(s.trim)
      Json.Null | Json.Boolean(_) | Json.Number(_) | Json.String(_) | Json.Array(_) | Json.Object(_):
        Unit
    end
  end
  comp_opt = body.text_at("compression")
  venv_opt = body.text_at("virtual_env")
  rep = try Runner.export_asset_parquet(
    files.read_only,
    cmd,
    net,
    env,
    key,
    out_opt,
    part_by,
    comp_opt,
    venv_opt
  ).map_error(fn(e) AppBadRequest(reason: e) end)
  Ok(publish_ws(Api.json_response(200, rep), "parquet.exported"))
end

## `POST /api/parquet/inspect` — Zero-copy inspects local/glob/S3/R2 Parquet schema & sample rows (`ReadFiles`-only).
fn api_inspect_parquet(
  req: Api.Request,
  rf: ReadFiles,
  cmd: Command,
  net: Network,
  clock: Clock,
  env: Env
) : Result(Api.Response, AppError)
  _p = try require_action(req, rf, clock, env, "viewer", "assets:read")
  body = try parse_body(req)
  path_raw = (body.text_at("path") or "").trim
  if path_raw.empty?
    return Error(AppBadRequest(reason: "path is required"))
  end
  lim = body.int_at("limit") or 10
  rep = try Runner.inspect_parquet_path(rf, cmd, net, env, path_raw, lim).map_error(
    fn(e) AppBadRequest(reason: e) end
  )
  Ok(Api.json_response(200, rep))
end

## `GET /api/lineage/column`
fn api_column_lineage(
  req: Api.Request,
  rf: ReadFiles,
  cmd: Command,
  net: Network,
  clock: Clock,
  env: Env,
  asset_key: Option(Text),
  column: Option(Text)
) : Result(Api.Response, AppError)
  _p = try require_action(req, rf, clock, env, "viewer", "assets:read")
  j = try Runner.build_lineage_payload(rf, cmd, net, env, asset_key, column).map_error(
    fn(e) AppBadRequest(reason: e) end
  )
  Ok(Api.json_response(200, j))
end

## `POST /api/plan`
fn api_plan(req: Api.Request, rf: ReadFiles, clock: Clock, env: Env) : Result(
  Api.Response,
  AppError
)
  _p = try require_action(req, rf, clock, env, "viewer", "assets:read")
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
fn api_doctor(req: Api.Request, rf: ReadFiles, cmd: Command, net: Network, clock: Clock, env: Env) : Result(
  Api.Response,
  AppError
)
  _p = try require_action(req, rf, clock, env, "viewer", "assets:read")
  m = try Config.load_manifest(rf, Runner.manifest_path(env), env).map_error(
    fn(e) AppServerFailed(reason: Config.config_err_text(e)) end
  )
  stored_assets = try ControlPlane.list_assets(rf, db_path(env)).map_error(map_store)
  rep = if not stored_assets.empty?
    Executor.doctor_report_from_cached(rf, m, stored_assets)
  else
    Executor.doctor_report(rf, cmd, net, env, m)
  end
  Ok(Api.json_response(200, rep))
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
  p = try require_mutation_action(req, files.read_only, clock, env, "operator", "runs:write")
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
  p = try require_mutation_action(req, files.read_only, clock, env, "operator", "worlds:write")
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
  p = try require_mutation_action(req, files.read_only, clock, env, "operator", "runs:write")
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
  _p = try require_action(req, rf, clock, env, "viewer", "runs:read")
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
  p = try require_mutation_action(req, files.read_only, clock, env, "operator", "runs:write")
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
  p = try require_mutation_action(req, files.read_only, clock, env, "operator", "runs:write")
  r = try ControlPlane.cancel_run(files, db_path(env), clock, id, p.email).map_error(map_store)
  Ok(publish_ws(Api.json_response(200, Json.Object({"run": r.to_json})), "run.cancelled"))
end

## `GET /api/runs/:id/proof` — Cryptographic Run Proof Receipt (`_modb_audit` verified).
fn api_run_proof(req: Api.Request, rf: ReadFiles, clock: Clock, env: Env, id: Text) : Result(
  Api.Response,
  AppError
)
  _p = try require_action(req, rf, clock, env, "viewer", "runs:read")
  receipt = try ControlPlane.build_proof_receipt(rf, db_path(env), id).map_error(map_store)
  Ok(Api.json_response(200, receipt))
end

## `GET /api/worlds`
fn api_list_worlds(req: Api.Request, rf: ReadFiles, clock: Clock, env: Env) : Result(
  Api.Response,
  AppError
)
  _p = try require_action(req, rf, clock, env, "viewer", "assets:read")
  ws = try ControlPlane.list_worlds(rf, db_path(env)).map_error(map_store)
  Ok(Api.json_response(200, Json.Object({"worlds": ws.to_json})))
end

## `GET /api/worlds/:wid/diff`
fn api_world_diff(req: Api.Request, rf: ReadFiles, clock: Clock, env: Env, wid: Text) : Result(
  Api.Response,
  AppError
)
  _p = try require_action(req, rf, clock, env, "viewer", "assets:read")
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
  _p = try require_mutation_action(req, files.read_only, clock, env, "operator", "worlds:write")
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
  p = try require_mutation_action(req, files.read_only, clock, env, "operator", "worlds:write")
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
  p = try require_mutation_action(req, files.read_only, clock, env, "operator", "worlds:write")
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
  p = try require_mutation_action(req, files.read_only, clock, env, "operator", "worlds:write")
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
  p = try require_mutation_action(req, files.read_only, clock, env, "operator", "schedules:write")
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
  _p = try require_action(req, rf, clock, env, "viewer", "assets:read")
  clean_q = (q or "").trim
  hits = try ControlPlane.search_control_plane(rf, db_path(env), clean_q, 25).map_error(map_store)
  Ok(Api.json_response(200, Json.Object({"query": Json.String(clean_q), "hits": hits.to_json})))
end

## `POST /api/governance/verify-ledger`
fn api_verify_ledger(req: Api.Request, rf: ReadFiles, clock: Clock, env: Env) : Result(
  Api.Response,
  AppError
)
  _p = try require_action(req, rf, clock, env, "viewer", "governance:read")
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
  net: Network,
  clock: Clock,
  env: Env
) : Result(Api.Response, AppError)
  p = try require_mutation_action(req, files.read_only, clock, env, "operator", "assets:write")
  (_m, _pl, synced, _g) = try Runner.load_and_sync(files, cmd, net, clock, env, true, p.email).map_error(
    fn(e) AppServerFailed(reason: e) end
  )
  Ok(
    publish_ws(
      Api.json_response(200, Json.Object({"reloaded": Json.Boolean(true), "assets": Json.int(synced.size)})),
      "manifest.reload"
    )
  )
end

## `GET /api/governance/users` — Lists RBAC users (`admin`-only, password hashes excluded).
fn api_governance_users(
  req: Api.Request,
  rf: ReadFiles,
  clock: Clock,
  env: Env
) : Result(Api.Response, AppError)
  _p = try require_action(req, rf, clock, env, "admin", "governance:read")
  users = try ControlPlane.list_users(rf, db_path(env)).map_error(map_store)
  Ok(Api.json_response(200, Json.Object({"users": users.to_json})))
end

## `POST /api/governance/users` — Creates a local/SSO RBAC user (`admin`-only).
fn api_governance_create_user(
  req: Api.Request,
  files: Files,
  clock: Clock,
  rng: SecureRandom,
  env: Env
) : Result(Api.Response, AppError)
  p = try require_mutation_action(req, files.read_only, clock, env, "admin", "governance:write")
  body = try parse_body(req)
  email = (body.text_at("email") or "").trim
  return Error(AppBadRequest(reason: "email is required")) if email.empty?
  display_name = (body.text_at("display_name") or email).trim
  role = (body.text_at("role") or "viewer").trim.ascii_lowercase
  if not Rbac.valid_role?(role)
    return Error(AppBadRequest(reason: "invalid role '#{role}' (expected viewer, analyst, operator, or admin)"))
  end
  raw_pw = (body.text_at("password") or "").trim
  phash = if raw_pw.empty?
    ""
  else
    try Crypto.hash_password(raw_pw, rng.bytes(16)).map_error(
      fn(e) AppServerFailed(reason: "password hash failed: #{e}") end
    )
  end
  prov = if raw_pw.empty?: "sso" else: "local"
  u = try ControlPlane.create_user(
    files,
    db_path(env),
    clock,
    rng,
    email,
    display_name,
    role,
    phash,
    prov,
    None,
    p.email
  ).map_error(map_store)
  Ok(publish_ws(Api.json_response(201, Json.Object({"user": u.to_json})), "governance.user.created"))
end

## `POST /api/governance/users/:id/role` — Updates a user's RBAC role (`admin`-only).
fn api_governance_update_user_role(
  req: Api.Request,
  files: Files,
  clock: Clock,
  env: Env,
  id: Text
) : Result(Api.Response, AppError)
  p = try require_mutation_action(req, files.read_only, clock, env, "admin", "governance:write")
  body = try parse_body(req)
  role = (body.text_at("role") or "").trim.ascii_lowercase
  if not Rbac.valid_role?(role)
    return Error(AppBadRequest(reason: "invalid role '#{role}'"))
  end
  u = try ControlPlane.update_user_role(files, db_path(env), clock, id, role, p.email).map_error(
    map_store
  )
  Ok(publish_ws(Api.json_response(200, Json.Object({"user": u.to_json})), "governance.user.updated"))
end

## `POST /api/governance/users/:id/status` — Enables or disables a user account (`admin`-only).
fn api_governance_update_user_status(
  req: Api.Request,
  files: Files,
  clock: Clock,
  env: Env,
  id: Text
) : Result(Api.Response, AppError)
  p = try require_mutation_action(req, files.read_only, clock, env, "admin", "governance:write")
  body = try parse_body(req)
  active? = case body.bool_at("active")
    Some(b): b
    None: return Error(AppBadRequest(reason: "boolean 'active' is required"))
  end
  if id == p.id and not active?
    return Error(AppBadRequest(reason: "cannot disable your own active user account"))
  end
  u = try ControlPlane.set_user_active(files, db_path(env), clock, id, active?, p.email).map_error(
    map_store
  )
  Ok(publish_ws(Api.json_response(200, Json.Object({"user": u.to_json})), "governance.user.updated"))
end

## `GET /api/governance/tokens` — Lists scoped API tokens (`admin` sees all; others see own tokens).
fn api_governance_tokens(
  req: Api.Request,
  rf: ReadFiles,
  clock: Clock,
  env: Env
) : Result(Api.Response, AppError)
  p = try require_action(req, rf, clock, env, "viewer", "governance:read")
  all_toks = try ControlPlane.list_api_tokens(rf, db_path(env)).map_error(map_store)
  vis = if Rbac.role_at_least?(p.role, "admin")
    all_toks
  else
    all_toks.filter(fn(t) t.user_id == p.id end)
  end
  Ok(Api.json_response(200, Json.Object({"tokens": vis.to_json})))
end

## `POST /api/governance/tokens` — Mints a revocable `df_live_*` or `df_agent_*` scoped API token.
fn api_governance_mint_token(
  req: Api.Request,
  files: Files,
  clock: Clock,
  rng: SecureRandom,
  env: Env
) : Result(Api.Response, AppError)
  p = try require_mutation_action(req, files.read_only, clock, env, "viewer", "governance:read")
  body = try parse_body(req)
  name = (body.text_at("name") or "").trim
  return Error(AppBadRequest(reason: "token name is required")) if name.empty?
  raw_pfx = (body.text_at("prefix") or "df_live").trim.ascii_lowercase
  prefix = if ["df_live", "df_agent"].contains?(raw_pfx)
    raw_pfx
  else
    return Error(AppBadRequest(reason: "prefix must be 'df_live' or 'df_agent'"))
  end
  target_uid = (body.text_at("user_id") or p.id).trim
  is_admin? = Rbac.role_at_least?(p.role, "admin")
  if target_uid != p.id and not is_admin?
    return Error(AppForbidden(reason: "only admin can mint tokens for another user"))
  end
  req_role = (body.text_at("role") or p.role).trim.ascii_lowercase
  if not Rbac.valid_role?(req_role)
    return Error(AppBadRequest(reason: "invalid role '#{req_role}'"))
  end
  if not is_admin? and Rbac.role_level(req_role) > Rbac.role_level(p.role)
    return Error(AppForbidden(reason: "cannot mint token above your own role '#{p.role}'"))
  end
  req_scopes = str_list_field(body, "scopes")
  eff_scopes = if req_scopes.empty?
    Rbac.default_scopes_for_role(req_role)
  else
    req_scopes
  end
  if not Rbac.scope_subset_of_role?(req_role, eff_scopes)
    return Error(AppBadRequest(reason: "requested scopes exceed role '#{req_role}' defaults"))
  end
  if not is_admin? and eff_scopes.any?(fn(s) not Rbac.principal_has_scope?(p.scopes, s) end)
    return Error(AppForbidden(reason: "requested scopes exceed caller's scopes"))
  end
  exp_opt = case body.int_at("expires_in_days")
    Some(d) if d > 0: Some(clock.now + (d * 86400).seconds)
    Some(_) | None: None
  end
  issued = try ApiTokens.mint_token(
    rng,
    clock,
    target_uid,
    None,
    name,
    prefix,
    eff_scopes,
    None,
    Some("role:#{req_role}"),
    exp_opt
  ).map_error(fn(e) AppBadRequest(reason: ApiTokens.to_text(e)) end)
  tv = try ControlPlane.store_api_token(files, db_path(env), clock, issued.record, p.email).map_error(
    map_store
  )
  Ok(
    publish_ws(
      Api.json_response(
        201,
        Json.Object({"token": tv.to_json, "plaintext_token": Json.String(issued.plaintext_token)})
      ),
      "governance.token.minted"
    )
  )
end

## `POST /api/governance/tokens/:id/revoke` — Immediately revokes an API token.
fn api_governance_revoke_token(
  req: Api.Request,
  files: Files,
  clock: Clock,
  env: Env,
  id: Text
) : Result(Api.Response, AppError)
  p = try require_mutation_action(req, files.read_only, clock, env, "viewer", "governance:read")
  dbp = db_path(env)
  tok = try (try ControlPlane.find_api_token_by_id(files.read_only, dbp, id).map_error(map_store)).or_fail(
    AppNotFound(reason: "api token '#{id}' not found")
  )
  if tok.user_id != p.id and not Rbac.role_at_least?(p.role, "admin")
    return Error(AppForbidden(reason: "only admin or token owner may revoke token '#{id}'"))
  end
  tv = try ControlPlane.revoke_api_token(files, dbp, clock, id, p.email).map_error(map_store)
  Ok(publish_ws(Api.json_response(200, Json.Object({"token": tv.to_json})), "governance.token.revoked"))
end

## `GET /api/governance/role-policy/:role` — Returns effective ceiling and `dana.policy` text.
fn api_governance_role_policy(
  req: Api.Request,
  rf: ReadFiles,
  clock: Clock,
  env: Env,
  role: Text
) : Result(Api.Response, AppError)
  _p = try require_action(req, rf, clock, env, "viewer", "governance:read")
  if not Rbac.valid_role?(role)
    return Error(AppBadRequest(reason: "invalid role '#{role}'"))
  end
  m = try Config.load_manifest(rf, Runner.manifest_path(env), env).map_error(
    fn(e) AppServerFailed(reason: Config.config_err_text(e)) end
  )
  Ok(Api.json_response(200, Rbac.role_policy_json(role, m)))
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
  _p = try require_action(req, files.read_only, clock, env, "operator", "runs:write")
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

## `POST /api/bridge/open-in-danabook` — Hands off an asset, metric, or run session + role policy to DanaBook.
fn api_bridge_open_in_danabook(
  req: Api.Request,
  rf: ReadFiles,
  net: Network,
  clock: Clock,
  env: Env
) : Result(Api.Response, AppError)
  p = try require_mutation_action(req, rf, clock, env, "analyst", "assets:read")
  body = try parse_body(req)
  m = try Config.load_manifest(rf, Runner.manifest_path(env), env).map_error(
    fn(e) AppServerFailed(reason: Config.config_err_text(e)) end
  )
  df_url = case env.get("DANAFLOW_PUBLIC_URL")
    Some(u) if not u.trim.empty?: Some(u.trim)
    Some(_) | None:
      case req.header("Host")
        Some(h) if not h.trim.empty?: Some("http://#{h.trim}")
        Some(_) | None: None
      end
  end
  out = try Bridge.open_in_danabook(
    rf,
    net,
    env,
    m,
    p,
    body.text_at("asset_key"),
    body.text_at("metric_key"),
    body.text_at("run_id"),
    df_url
  ).map_error(fn(reason) AppBadRequest(reason: reason) end)
  Ok(Api.json_response(200, out))
end

## `GET /api/bridge/proposals` — Lists staged DanaBook -> DanaFlow notebook promotion proposals.
fn api_bridge_list_proposals(
  req: Api.Request,
  rf: ReadFiles,
  clock: Clock,
  env: Env
) : Result(Api.Response, AppError)
  _p = try require_action(req, rf, clock, env, "viewer", "assets:read")
  props = try ControlPlane.list_bridge_proposals(rf, db_path(env)).map_error(map_store)
  Ok(Api.json_response(200, Json.Object({"proposals": props.to_json})))
end

## `POST /api/bridge/proposals` — Stages a DanaBook cell promotion proposal for operator review.
fn api_bridge_create_proposal(
  req: Api.Request,
  files: Files,
  clock: Clock,
  rng: SecureRandom,
  env: Env
) : Result(Api.Response, AppError)
  p = try require_mutation_action(req, files.read_only, clock, env, "analyst", "bridge:propose")
  body = try parse_body(req)
  ak = (body.text_at("asset_key") or "").trim.ascii_lowercase
  if not Bridge.is_valid_asset_key?(ak)
    return Error(AppBadRequest(reason: "invalid asset_key '#{ak}' (must match ^[a-z][a-z0-9_]*$)"))
  end
  src = body.text_at("source_code") or ""
  return Error(AppBadRequest(reason: "source_code is required")) if src.trim.empty?
  kind = (body.text_at("kind") or "dana").trim.ascii_lowercase
  title = (body.text_at("title") or ak).trim
  desc = (body.text_at("description") or "").trim
  sug_p = (body.text_at("suggested_path") or "assets/promoted/#{ak}.#{kind}").trim
  tags = str_list_field(body, "tags")
  sched = body.text_at("schedule")
  nb_id = (body.text_at("notebook_id") or "").trim
  nb_title = (body.text_at("notebook_title") or "").trim
  cid = (body.text_at("cell_id") or "").trim
  dbk_url = case body.text_at("source_danabook_url")
    Some(s) if not s.trim.empty?: Some(s.trim)
    Some(_) | None: None
  end
  rec = try ControlPlane.create_bridge_proposal(
    files,
    db_path(env),
    clock,
    rng,
    ak,
    kind,
    title,
    desc,
    src,
    sug_p,
    tags,
    sched,
    nb_id,
    nb_title,
    cid,
    dbk_url,
    p.email
  ).map_error(map_store)
  Ok(publish_ws(Api.json_response(201, Json.Object({"proposal": rec.to_json})), "bridge.proposal.created"))
end

## `POST /api/bridge/proposals/:id/accept` — Writes promoted asset files, updates modular TOML, and syncs MoDB.
fn api_bridge_accept_proposal(
  req: Api.Request,
  files: Files,
  cmd: Command,
  net: Network,
  clock: Clock,
  env: Env,
  id: Text
) : Result(Api.Response, AppError)
  p = try require_mutation_action(req, files.read_only, clock, env, "operator", "bridge:review")
  dbp = db_path(env)
  prop = try (try ControlPlane.get_bridge_proposal(files.read_only, dbp, id).map_error(map_store))
    .or_fail(AppNotFound(reason: "bridge proposal '#{id}' not found"))
  if prop.status != "pending"
    return Error(AppBadRequest(reason: "proposal '#{id}' is already #{prop.status}"))
  end
  body = try parse_body(req)
  written = try Bridge.accept_proposal_files(files, Runner.manifest_path(env), prop).map_error(
    fn(reason) AppBadRequest(reason: reason) end
  )
  next_prop = try ControlPlane.update_bridge_proposal_status(
    files,
    dbp,
    clock,
    id,
    "accepted",
    p.email,
    body.text_at("note"),
    written.to_json.to_text
  ).map_error(map_store)
  _sync = try Runner.load_and_sync(files, cmd, net, clock, env, true, p.email).map_error(
    fn(e) AppServerFailed(reason: e) end
  )
  Ok(
    publish_ws(
      Api.json_response(200, Json.Object({"proposal": next_prop.to_json, "written_files": written.to_json})),
      "bridge.proposal.accepted"
    )
  )
end

## `POST /api/bridge/proposals/:id/reject` — Marks a staged bridge proposal rejected without file writes.
fn api_bridge_reject_proposal(
  req: Api.Request,
  files: Files,
  clock: Clock,
  env: Env,
  id: Text
) : Result(Api.Response, AppError)
  p = try require_mutation_action(req, files.read_only, clock, env, "operator", "bridge:review")
  body = try parse_body(req)
  next_prop = try ControlPlane.update_bridge_proposal_status(
    files,
    db_path(env),
    clock,
    id,
    "rejected",
    p.email,
    body.text_at("note"),
    "[]"
  ).map_error(map_store)
  Ok(
    publish_ws(
      Api.json_response(200, Json.Object({"proposal": next_prop.to_json})),
      "bridge.proposal.rejected"
    )
  )
end
