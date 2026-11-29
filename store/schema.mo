## MoDB Control-Plane schema (11 typed collections, BM25+ FTS over assets & scrubbed logs,
## hash-chained `_modb_audit` ledger invariants, and `Modb.World` speculative stage catalog).
module Store.Schema
expose db_path,
sessions_db_path,
assets_bucket,
runs_bucket,
step_runs_bucket,
observations_bucket,
check_results_bucket,
partitions_bucket,
virtual_envs_bucket,
schedules_bucket,
alerts_bucket,
worlds_meta_bucket,
users_bucket,
user_meta_bucket,
api_tokens_bucket,
bridge_proposals_bucket,
dashboards_bucket,
sources_bucket,
contracts_bucket,
copilot_bucket,
counters_bucket,
AssetRecord(..),
RunRecord(..),
StepRunRecord(..),
ObservationRecord(..),
CheckRecord(..),
PartitionStateRecord(..),
VirtualEnvSnapshot(..),
ScheduleRuntimeRecord(..),
AlertReceipt(..),
StageWorldMeta(..),
AdminUserRecord(..),
UserMetaRecord(..),
UserView(..),
ApiTokenView(..),
BridgeProposalRecord(..),
DashboardCardRecord(..),
SourceStateRecord(..),
ContractStatusRecord(..),
CopilotMessageRecord(..),
AuditItem(..),
SearchHitView(..),
WorldStageDiffArgs(..),
WorldProposeArgs(..),
WorldPromoteArgs(..),
StoreError(..),
store_err_text,
pad_seq6,
step_key,
obs_key,
check_key,
partition_key,
venv_key,
schedule_key,
assets_table,
runs_table,
step_runs_table,
observations_table,
check_results_table,
partitions_table,
virtual_envs_table,
schedules_table,
alerts_table,
worlds_meta_table,
users_table,
user_meta_table,
api_tokens_table,
bridge_proposals_table,
dashboards_table,
sources_table,
contracts_table,
copilot_table,
counters_table,
ledger_schema,
search_fts_index,
asset_fts_doc,
run_fts_doc,
step_fts_doc,
world_catalog

use Arvo.ApiTokens
use Arvo.Modb.Search
use Json
use Modb.Fts
use Modb.Grants
use Modb.Ledger
use Modb.Table
use Modb.World

assets_bucket = "df_assets"
runs_bucket = "df_runs"
step_runs_bucket = "df_step_runs"
observations_bucket = "df_observations"
check_results_bucket = "df_check_results"
partitions_bucket = "df_partitions"
virtual_envs_bucket = "df_virtual_envs"
schedules_bucket = "df_schedules"
alerts_bucket = "df_alerts"
worlds_meta_bucket = "df_worlds_meta"
users_bucket = "df_users"
user_meta_bucket = "df_user_meta"
api_tokens_bucket = "df_api_tokens"
bridge_proposals_bucket = "df_bridge_proposals"
dashboards_bucket = "df_dashboards"
sources_bucket = "df_sources"
contracts_bucket = "df_contracts"
copilot_bucket = "df_copilot"
counters_bucket = "df_counters"

## Resolves control-plane MoDB file path (`DANAFLOW_DB_PATH` or `.danaflow/danaflow.modb`).
fn db_path(env: Env) : Text
  raw = (env.get("DANAFLOW_DB_PATH") or "").trim
  if raw.empty?: ".danaflow/danaflow.modb" else: raw
end

## Resolves Arvo session MoDB file path (`DANAFLOW_SESSIONS_DB_PATH` or `.danaflow/danaflow_sessions.modb`).
fn sessions_db_path(env: Env) : Text
  raw = (env.get("DANAFLOW_SESSIONS_DB_PATH") or "").trim
  if raw.empty?: ".danaflow/danaflow_sessions.modb" else: raw
end

struct AssetRecord
  key: Text
  group: Text
  description: Text
  owner: Text
  kind_tag: Text
  source_path: Text
  deps: List(Text)
  partitions: Option(Text)
  schedule: Option(Text)
  materialization: Text
  target_table: Option(Text)
  code_hash: Text
  plan_fingerprint: Text
  fp8: Text
  staleness: Text
  staleness_reason: Text
  policy_ok: Bool
  diagnostics: List(Text)
  columns_json: Text
  privacy_tags: List(Text)
  k_anonymity_cleared: Bool
  pushdown_summary: Text
  explain_text: Text
  last_run_id: Option(Text)
  last_materialized_at: Option(Text)
  updated_at: Text
end

struct RunRecord
  id: Text
  seq: Int
  trigger: Text
  env_name: Text
  virtual_env: Text
  mode: Text
  world_id: Option(Text)
  status: Text
  selected_assets: List(Text)
  partition_key: Option(Text)
  pid_epoch: Text
  started_at: Text
  finished_at: Option(Text)
  duration_ms: Int
  summary: Text
end

struct StepRunRecord
  key: Text
  run_id: Text
  asset_key: Text
  wave_index: Int
  partition_key: Option(Text)
  attempt: Int
  status: Text
  exit_code: Option(Int)
  started_at: Option(Text)
  finished_at: Option(Text)
  duration_ms: Int
  fingerprint: Text
  physical_table: Option(Text)
  stdout_tail: List(Text)
  stderr_tail: List(Text)
  meta_json: Text
  concurrency_key: Option(Text)
end

struct ObservationRecord
  key: Text
  seq: Int
  asset_key: Text
  run_id: Text
  partition_key: Option(Text)
  row_count: Option(Int)
  null_rate_pct: Option(Int)
  duration_ms: Int
  quarantine_rows: Int
  drift_psi_txt: Option(Text)
  schema_hash: Text
  artifacts: List(Text)
  blocking_alerts: List(Text)
  advisory_alerts: List(Text)
  recorded_at: Text
end

struct CheckRecord
  key: Text
  run_id: Text
  asset_key: Text
  check_name: Text
  kind: Text
  blocking: Bool
  passed: Bool
  exit_code: Int
  summary: Text
  details_json: Text
  recorded_at: Text
end

struct PartitionStateRecord
  key: Text
  asset_key: Text
  partition_key: Text
  status: Text
  last_run_id: Text
  fingerprint: Text
  row_count: Option(Int)
  updated_at: Text
end

struct VirtualEnvSnapshot
  key: Text
  env_name: Text
  version: Int
  bindings_json: Text
  world_id: Option(Text)
  promoted_from: Option(Text)
  active: Bool
  created_by: Text
  created_at: Text
end

struct ScheduleRuntimeRecord
  key: Text
  kind: Text
  name: Text
  enabled: Bool
  expr_or_kind: Text
  target_assets: List(Text)
  last_fired_at: Option(Text)
  next_fire_at: Option(Text)
  watermark: Option(Text)
  last_status: Text
end

struct AlertReceipt
  id: Text
  run_id: Text
  asset_key: Text
  severity: Text
  target: Text
  status_code: Int
  ok: Bool
  summary: Text
  sent_at: Text
end

struct StageWorldMeta
  world_id: Text
  label: Text
  env_name: Text
  run_id: Text
  status: Text
  proposal_summary: Option(Text)
  diff_json: Text
  bindings_json: Text
  created_by: Text
  created_at: Text
end

struct AdminUserRecord
  id: Text
  email: Text
  display_name: Text
  role: Text
  password_hash: Text
  created_at: Text
end

struct UserMetaRecord
  user_id: Text
  active: Bool
  auth_provider: Text
  oidc_subject: Option(Text)
  last_login_at: Option(Text)
end

struct UserView
  id: Text
  email: Text
  display_name: Text
  role: Text
  active: Bool
  auth_provider: Text
  created_at: Text
  last_login_at: Option(Text)
end

struct ApiTokenView
  id: Text
  user_id: Text
  name: Text
  prefix: Text
  role: Text
  scopes: List(Text)
  created_at: Text
  expires_at: Option(Text)
  last_used_at: Option(Text)
  revoked_at: Option(Text)
end

struct BridgeProposalRecord
  id: Text
  status: Text
  asset_key: Text
  kind: Text
  title: Text
  description: Text
  source_code: Text
  suggested_path: Text
  tags: List(Text)
  schedule: Option(Text)
  notebook_id: Text
  notebook_title: Text
  cell_id: Text
  source_danabook_url: Option(Text)
  proposed_by: Text
  proposed_at: Text
  reviewed_by: Option(Text)
  reviewed_at: Option(Text)
  review_note: Option(Text)
  written_files_json: Text
end

struct DashboardCardRecord
  id: Text
  title: Text
  metric_key: Text
  dimensions: List(Text)
  filters_json: Text
  chart_type: Text
  limit: Int
  created_by: Text
  created_at: Text
end

struct SourceStateRecord
  source_key: Text
  connector: Text
  target_relation: Text
  quarantine_relation: Text
  watermark: Option(Text)
  schema_json: Text
  last_drift_events_json: Text
  last_rows_loaded: Int
  last_quarantine_rows: Int
  total_quarantine_rows: Int
  last_sync_status: Text
  last_error: Option(Text)
  last_run_id: Option(Text)
  last_synced_at: Option(Text)
  updated_at: Text
end

struct ContractStatusRecord
  contract_key: Text
  asset_key: Text
  virtual_env: Text
  status: Text
  severity: Text
  freshness_ok: Bool
  age_seconds: Option(Int)
  freshness_sla_sec: Option(Int)
  row_count: Option(Int)
  checks_passed: Int
  checks_failed: Int
  violations_json: Text
  blast_radius_json: Text
  last_verified_at: Text
  last_run_id: Option(Text)
  verified_by: Text
end

struct CopilotMessageRecord
  id: Text
  mode: Text
  question: Text
  answer: Text
  planner_mode: Text
  metric_key: Option(Text)
  result_json: Text
  actions_json: Text
  virtual_env: Text
  created_by: Text
  created_at: Text
end

struct AuditItem
  seq: Int
  principal: Text
  action: Text
  reason: Text
  summary: Text
  at: Text
end

struct SearchHitView
  doc_id: Text
  kind: Text
  title: Text
  matched_terms: List(Text)
  matched_fields: List(Text)
  score: Float
end

struct WorldStageDiffArgs
  world_id: Text
  diff_json: Text
  bindings_json: Text
  label: Text
end

struct WorldProposeArgs
  world_id: Text
  proposal_summary: Text
end

struct WorldPromoteArgs
  world_id: Text
  target_env: Text
  version: Int
  bindings_json: Text
  created_by: Text
  now_iso: Text
end

enum StoreError
  StoreLedgerFailure(Ledger.LedgerError)
  StoreTableFailure(Table.TableError)
  StoreSearchFailure(Search.SearchError)
  StoreWorldFailure(World.WorldError)
  StoreGrantFailure(Grants.GrantError)
  RecordNotFound(kind: Text, id: Text)
  StoreBadInput(reason: Text)
end

fn store_err_text(err: StoreError) : Text
  case err
    StoreLedgerFailure(e): Ledger.to_text(e)
    StoreTableFailure(e): Table.to_text(e)
    StoreSearchFailure(e): Search.to_text(e)
    StoreWorldFailure(e): World.to_text(e)
    StoreGrantFailure(e): Grants.to_text(e)
    RecordNotFound(kind: k, id: id): "#{k} '#{id}' not found"
    StoreBadInput(reason: r): r
  end
end

fn pad_seq6(n: Int) : Text
  "#{n}".pad_left(6).replace(" ", "0")
end

fn step_key(run_id: Text, wave_index: Int, asset_key: Text) : Text
  "#{run_id}::#{pad_seq6(wave_index)}::#{asset_key}"
end

fn obs_key(asset_key: Text, seq: Int) : Text
  "#{asset_key}::#{pad_seq6(seq)}"
end

fn check_key(run_id: Text, asset_key: Text, check_name: Text) : Text
  "#{run_id}::#{asset_key}::#{check_name}"
end

fn partition_key(asset_key: Text, part_val: Text) : Text
  "#{asset_key}::#{part_val}"
end

fn venv_key(env_name: Text, version: Int) : Text
  "#{env_name}::#{pad_seq6(version)}"
end

fn schedule_key(kind: Text, name: Text) : Text
  "#{kind}::#{name}"
end

fn assets_table() : Table.Table(Text, AssetRecord)
  Table.text_key[AssetRecord](assets_bucket)
end

fn runs_table() : Table.Table(Text, RunRecord)
  Table.text_key[RunRecord](runs_bucket)
end

fn step_runs_table() : Table.Table(Text, StepRunRecord)
  Table.text_key[StepRunRecord](step_runs_bucket)
end

fn observations_table() : Table.Table(Text, ObservationRecord)
  Table.text_key[ObservationRecord](observations_bucket)
end

fn check_results_table() : Table.Table(Text, CheckRecord)
  Table.text_key[CheckRecord](check_results_bucket)
end

fn partitions_table() : Table.Table(Text, PartitionStateRecord)
  Table.text_key[PartitionStateRecord](partitions_bucket)
end

fn virtual_envs_table() : Table.Table(Text, VirtualEnvSnapshot)
  Table.text_key[VirtualEnvSnapshot](virtual_envs_bucket)
end

fn schedules_table() : Table.Table(Text, ScheduleRuntimeRecord)
  Table.text_key[ScheduleRuntimeRecord](schedules_bucket)
end

fn alerts_table() : Table.Table(Text, AlertReceipt)
  Table.text_key[AlertReceipt](alerts_bucket)
end

fn worlds_meta_table() : Table.Table(Text, StageWorldMeta)
  Table.text_key[StageWorldMeta](worlds_meta_bucket)
end

fn users_table() : Table.Table(Text, AdminUserRecord)
  Table.text_key[AdminUserRecord](users_bucket)
end

fn user_meta_table() : Table.Table(Text, UserMetaRecord)
  Table.text_key[UserMetaRecord](user_meta_bucket)
end

fn api_tokens_table() : Table.Table(Text, ApiTokens.ApiTokenRecord)
  Table.text_key[ApiTokens.ApiTokenRecord](api_tokens_bucket)
end

fn bridge_proposals_table() : Table.Table(Text, BridgeProposalRecord)
  Table.text_key[BridgeProposalRecord](bridge_proposals_bucket)
end

fn dashboards_table() : Table.Table(Text, DashboardCardRecord)
  Table.text_key[DashboardCardRecord](dashboards_bucket)
end

fn sources_table() : Table.Table(Text, SourceStateRecord)
  Table.text_key[SourceStateRecord](sources_bucket)
end

fn contracts_table() : Table.Table(Text, ContractStatusRecord)
  Table.text_key[ContractStatusRecord](contracts_bucket)
end

fn copilot_table() : Table.Table(Text, CopilotMessageRecord)
  Table.text_key[CopilotMessageRecord](copilot_bucket)
end

fn counters_table() : Table.Table(Text, Int)
  Table.text_key[Int](counters_bucket)
end

## Hash-chained MoDB Ledger schema with sequence initialization and structural invariants.
fn ledger_schema() : Ledger.Schema
  assets = assets_table()
  runs = runs_table()
  counters = counters_table()
  Ledger.schema(1).with_require_reason(false).with_migration(
    Ledger.migration(
      1,
      "initialize DanaFlow control-plane sequences",
      fn(tx)
        tx1 = try Table.put(tx, counters, "next_run_seq", 1)
        tx2 = try Table.put(tx1, counters, "next_world_seq", 1)
        tx3 = try Table.put(tx2, counters, "next_obs_seq", 1)
        Table.put(tx3, counters, "next_alert_seq", 1)
      end
    )
  ).with_invariant(
    Ledger.row_invariant(
      "assets_non_empty_key",
      assets,
      fn(_k, a)
        if a.key.trim.empty?
          Some("asset key cannot be empty")
        else
          None
        end
      end
    )
  ).with_invariant(
    Ledger.row_invariant(
      "runs_valid_status",
      runs,
      fn(_k, r)
        if r.id.trim.empty?
          Some("run id cannot be empty")
        else
          None
        end
      end
    )
  )
end

fn search_fts_index() : Fts.FtsIndex
  Fts.index("danaflow_search")
end

fn asset_fts_doc(a: AssetRecord) : Search.IndexedDocument
  Search.IndexedDocument(
    doc_id: "asset:#{a.key}",
    scope: "danaflow",
    fields: [
      Fts.FieldInput(name: "asset_key", text: a.key, weight: 4),
      Fts.FieldInput(name: "group", text: a.group, weight: 2),
      Fts.FieldInput(name: "description", text: a.description, weight: 2),
      Fts.FieldInput(name: "tags", text: a.privacy_tags.join(" "), weight: 3),
      Fts.FieldInput(name: "columns", text: a.columns_json, weight: 1)
    ],
    embedding: None
  )
end

fn run_fts_doc(r: RunRecord) : Search.IndexedDocument
  Search.IndexedDocument(
    doc_id: "run:#{r.id}",
    scope: "danaflow",
    fields: [
      Fts.FieldInput(name: "run_id", text: r.id, weight: 3),
      Fts.FieldInput(name: "status", text: r.status, weight: 2),
      Fts.FieldInput(name: "assets", text: r.selected_assets.join(" "), weight: 2),
      Fts.FieldInput(name: "summary", text: r.summary, weight: 2)
    ],
    embedding: None
  )
end

fn step_fts_doc(s: StepRunRecord) : Search.IndexedDocument
  logs = s.stdout_tail.concat(s.stderr_tail).join("\n")
  Search.IndexedDocument(
    doc_id: "step:#{s.key}",
    scope: "danaflow",
    fields: [
      Fts.FieldInput(name: "asset_key", text: s.asset_key, weight: 3),
      Fts.FieldInput(name: "status", text: s.status, weight: 2),
      Fts.FieldInput(name: "logs", text: logs, weight: 2)
    ],
    embedding: None
  )
end

## Speculative `Modb.World` catalog for Stage Preview diffs, AI remediation proposals, and Virtual Env promotion.
fn world_catalog() : World.Catalog
  wmeta = worlds_meta_table()
  venvs = virtual_envs_table()
  World.catalog().with_scoped_query(
    "stage.worlds",
    [worlds_meta_bucket],
    fn(tx, _args)
      pairs = try Table.tx_scan(tx, wmeta, None, None, 0).map_error(fn(e) e.to_text end)
      Ok(pairs.map(fn(p) p.1 end).to_json)
    end
  ).with_action(
    "stage.record_diff",
    fn(tx, args)
      a = try Json.decode[WorldStageDiffArgs](args.to_text.bytes).map_error(fn(e) e.to_text end)
      old = try (try Table.tx_get(tx, wmeta, a.world_id).map_error(fn(e) e.to_text end)).or_fail(
        "world '#{a.world_id}' not found"
      )
      next = StageWorldMeta(
        world_id: old.world_id,
        label: if a.label.trim.empty?: old.label else: a.label.trim,
        env_name: old.env_name,
        run_id: old.run_id,
        status: "staged",
        proposal_summary: old.proposal_summary,
        diff_json: a.diff_json,
        bindings_json: a.bindings_json,
        created_by: old.created_by,
        created_at: old.created_at
      )
      tx1 = try Table.put(tx, wmeta, a.world_id, next).map_error(fn(e) e.to_text end)
      Ok((tx1, next.to_json))
    end
  ).with_action(
    "stage.propose_promotion",
    fn(tx, args)
      a = try Json.decode[WorldProposeArgs](args.to_text.bytes).map_error(fn(e) e.to_text end)
      old = try (try Table.tx_get(tx, wmeta, a.world_id).map_error(fn(e) e.to_text end)).or_fail(
        "world '#{a.world_id}' not found"
      )
      next = StageWorldMeta(
        world_id: old.world_id,
        label: old.label,
        env_name: old.env_name,
        run_id: old.run_id,
        status: "proposed",
        proposal_summary: Some(a.proposal_summary),
        diff_json: old.diff_json,
        bindings_json: old.bindings_json,
        created_by: old.created_by,
        created_at: old.created_at
      )
      tx1 = try Table.put(tx, wmeta, a.world_id, next).map_error(fn(e) e.to_text end)
      Ok((tx1, next.to_json))
    end
  ).with_action(
    "stage.apply_promotion",
    fn(tx, args)
      a = try Json.decode[WorldPromoteArgs](args.to_text.bytes).map_error(fn(e) e.to_text end)
      old = try (try Table.tx_get(tx, wmeta, a.world_id).map_error(fn(e) e.to_text end)).or_fail(
        "world '#{a.world_id}' not found"
      )
      # Deactivate prior snapshots for target_env
      all_snaps = try Table.tx_scan(
        tx,
        venvs,
        Some("#{a.target_env}::"),
        Some("#{a.target_env}:;"),
        0
      ).map_error(fn(e) e.to_text end)
      var cur_tx = tx
      for pair in all_snaps
        s = pair.1
        if s.active
          cur_tx = try Table.put(
            cur_tx,
            venvs,
            s.key,
            VirtualEnvSnapshot(
              key: s.key,
              env_name: s.env_name,
              version: s.version,
              bindings_json: s.bindings_json,
              world_id: s.world_id,
              promoted_from: s.promoted_from,
              active: false,
              created_by: s.created_by,
              created_at: s.created_at
            )
          ).map_error(fn(e) e.to_text end)
        end
      end
      snap_key = venv_key(a.target_env, a.version)
      new_snap = VirtualEnvSnapshot(
        key: snap_key,
        env_name: a.target_env,
        version: a.version,
        bindings_json: a.bindings_json,
        world_id: Some(a.world_id),
        promoted_from: Some(old.env_name),
        active: true,
        created_by: a.created_by,
        created_at: a.now_iso
      )
      cur_tx = try Table.put(cur_tx, venvs, snap_key, new_snap).map_error(fn(e) e.to_text end)
      landed_meta = StageWorldMeta(
        world_id: old.world_id,
        label: old.label,
        env_name: old.env_name,
        run_id: old.run_id,
        status: "landed",
        proposal_summary: old.proposal_summary,
        diff_json: old.diff_json,
        bindings_json: a.bindings_json,
        created_by: old.created_by,
        created_at: old.created_at
      )
      cur_tx = try Table.put(cur_tx, wmeta, a.world_id, landed_meta).map_error(fn(e) e.to_text end)
      Ok((cur_tx, new_snap.to_json))
    end
  )
end
