## Transactional MoDB Control-Plane Store: manifest sync, run/wave claiming with concurrency locks,
## observations/checks/partition matrix, Render crash recovery, Speculative Stage Worlds,
## cryptographic `_modb_audit` Run Proof Receipts, and BM25+ search.
module Store.ControlPlane
expose AssetGraphSnapshot(..),
AssetDetailSnapshot(..),
RunsTimelineSnapshot(..),
SchedulesSnapshot(..),
GovernanceSnapshot(..),
list_assets,
get_asset,
last_state_map,
list_runs,
get_run,
list_step_runs,
list_observations,
list_checks_for_run,
list_checks_for_asset,
list_partitions,
list_virtual_envs,
get_active_virtual_env,
list_schedules,
list_alerts,
list_worlds,
get_world_meta,
audit_history,
verify_ledger,
read_asset_graph_snapshot,
read_asset_detail_snapshot,
read_runs_timeline_snapshot,
read_schedules_snapshot,
read_governance_snapshot,
build_proof_receipt,
search_control_plane,
find_user_by_email,
find_user_by_id,
sync_manifest,
queue_run,
claim_next_ready_steps,
complete_step_run,
cancel_run,
reconcile_orphaned_runs,
fork_stage_world,
stage_record_diff,
stage_propose_promotion,
land_and_promote_world,
drop_stage_world,
record_virtual_env_snapshot,
rollback_virtual_env,
toggle_schedule,
mark_schedule_fired,
record_alert,
ensure_admin_user,
list_dashboards,
save_dashboard_card,
delete_dashboard_card,
list_source_states,
get_source_state,
record_source_sync,
reset_source_watermark,
list_contract_statuses,
get_contract_status,
upsert_contract_status,
list_copilot_messages,
record_copilot_message,
clear_copilot_messages,
list_users,
get_user_meta,
check_user_active,
create_user,
upsert_oidc_user,
update_user_role,
set_user_active,
touch_user_login,
token_role,
to_token_view,
list_api_tokens,
find_api_token_by_id,
store_api_token,
revoke_api_token,
list_bridge_proposals,
get_bridge_proposal,
create_bridge_proposal,
update_bridge_proposal_status

use Arvo.ApiTokens
use Arvo.Modb.Search
use Engine.Cron
use Engine.Dag{ExecutionPlan, staleness_text}
use Engine.Introspect{AssetIntrospection}
use Engine.Venv{EnvBinding}
use Json
use Manifest.Config{AssetDef, Manifest, asset_kind_tag, materialization_tag}
use Modb{Store}
use Modb.Fts
use Modb.Grants
use Modb.Ledger
use Modb.Table
use Modb.World
use Store.Schema{
  AdminUserRecord,
  AlertReceipt,
  ApiTokenView,
  AssetRecord,
  AuditItem,
  BridgeProposalRecord,
  CheckRecord,
  ContractStatusRecord,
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
  UserMetaRecord,
  UserView,
  VirtualEnvSnapshot,
  WorldProposeArgs,
  WorldPromoteArgs,
  WorldStageDiffArgs,
  alerts_table,
  api_tokens_table,
  asset_fts_doc,
  assets_table,
  bridge_proposals_table,
  check_results_table,
  contracts_table,
  copilot_table,
  counters_table,
  dashboards_table,
  ledger_schema,
  obs_key,
  observations_table,
  pad_seq6,
  partition_key,
  partitions_table,
  run_fts_doc,
  runs_table,
  schedule_key,
  schedules_table,
  search_fts_index,
  sources_table,
  step_fts_doc,
  step_key,
  step_runs_table,
  user_meta_table,
  users_table,
  venv_key,
  virtual_envs_table,
  world_catalog,
  worlds_meta_table
}

fn map_ledger(e: Ledger.LedgerError) : StoreError
  Schema.StoreLedgerFailure(e)
end

fn map_table(e: Table.TableError) : StoreError
  Schema.StoreTableFailure(e)
end

fn map_search(e: Search.SearchError) : StoreError
  Schema.StoreSearchFailure(e)
end

fn map_world(e: World.WorldError) : StoreError
  Schema.StoreWorldFailure(e)
end

fn map_grant(e: Grants.GrantError) : StoreError
  Schema.StoreGrantFailure(e)
end

struct AssetGraphSnapshot
  last_state: Map(Text, (Text, Text, Bool))
  assets: List(AssetRecord)
  virtual_envs: List(VirtualEnvSnapshot)
  runs: List(RunRecord)
  worlds: List(StageWorldMeta)
end

struct AssetDetailSnapshot
  last_state: Map(Text, (Text, Text, Bool))
  assets: List(AssetRecord)
  observations: List(ObservationRecord)
  checks: List(CheckRecord)
  partitions: List(PartitionStateRecord)
  recent_steps: List(StepRunRecord)
end

struct RunsTimelineSnapshot
  runs: List(RunRecord)
  selected_run: Option(RunRecord)
  steps: List(StepRunRecord)
  checks: List(CheckRecord)
  worlds: List(StageWorldMeta)
  virtual_envs: List(VirtualEnvSnapshot)
end

struct SchedulesSnapshot
  schedules: List(ScheduleRuntimeRecord)
  alerts: List(AlertReceipt)
end

struct GovernanceSnapshot
  ledger_verified: Bool
  ledger_tip_hash: Text
  ledger_entries: Int
  assets: List(AssetRecord)
  virtual_envs: List(VirtualEnvSnapshot)
  audit_feed: List(AuditItem)
  users: List(UserView)
  api_tokens: List(ApiTokenView)
  bridge_proposals: List(BridgeProposalRecord)
end

fn cap_explain_text(raw: Text) : Text
  bounded_lines = raw.lines.take(40).join("\n")
  Text.from_chars(bounded_lines.chars.take(2000))
end

fn compute_last_state_map(assets: List(AssetRecord), checks: List(CheckRecord)) : Map(
  Text,
  (Text, Text, Bool)
)
  var run_ok = {}
  for c in checks
    rk = "#{c.run_id}::#{c.asset_key}"
    prev = run_ok.get(rk) or true
    if c.blocking and not c.passed
      run_ok = run_ok.set(rk, false)
    else
      run_ok = run_ok.set(rk, prev)
    end
  end
  var out = {}
  for a in assets
    case a.last_run_id
      Some(rid):
        ok? = run_ok.get("#{rid}::#{a.key}") or true
        out = out.set(a.key, (a.code_hash, a.plan_fingerprint, ok?))
      None: Unit
    end
  end
  out
end

fn hydrate_world_meta(st: Store, wm: StageWorldMeta) : StageWorldMeta
  case World.get_world(st, wm.world_id)
    Ok(Some(wr)):
      case wr.status
        World.Open:
          var label = wm.label
          var status = "open"
          var proposal_summary = wm.proposal_summary
          var diff_json = wm.diff_json
          var bindings_json = wm.bindings_json
          for stp in wr.steps
            case stp
              World.CallStep(action: "stage.record_diff", args: act_args, reason: _):
                case Json.decode[WorldStageDiffArgs](act_args.to_text.bytes)
                  Ok(a):
                    if not a.label.trim.empty?
                      label = a.label.trim
                    end
                    status = "staged"
                    diff_json = a.diff_json
                    bindings_json = a.bindings_json
                  Error(_): Unit
                end
              World.CallStep(action: "stage.propose_promotion", args: act_args, reason: _):
                case Json.decode[WorldProposeArgs](act_args.to_text.bytes)
                  Ok(a):
                    status = "proposed"
                    proposal_summary = Some(a.proposal_summary)
                  Error(_): Unit
                end
              World.CallStep(action: _, args: _, reason: _) | World.ReadStep(
                query: _,
                args: _,
                answer_hash: _,
                answer: _
              ): Unit
            end
          end
          StageWorldMeta(
            world_id: wm.world_id,
            label: label,
            env_name: wm.env_name,
            run_id: wm.run_id,
            status: status,
            proposal_summary: proposal_summary,
            diff_json: diff_json,
            bindings_json: bindings_json,
            created_by: wm.created_by,
            created_at: wm.created_at
          )
        World.Landed(commit_txid: _) | World.Rejected(reason: _) | World.Dropped:
          StageWorldMeta(
            world_id: wm.world_id,
            label: wm.label,
            env_name: wm.env_name,
            run_id: wm.run_id,
            status: world_status_text(wr.status),
            proposal_summary: wm.proposal_summary,
            diff_json: wm.diff_json,
            bindings_json: wm.bindings_json,
            created_by: wm.created_by,
            created_at: wm.created_at
          )
      end
    Ok(None) | Error(_): wm
  end
end

fn hydrate_worlds(st: Store) : Result(List(StageWorldMeta), StoreError)
  pairs = try Table.all(st, worlds_meta_table()).map_error(map_table)
  var out = []
  for p in pairs
    out = out.append(hydrate_world_meta(st, p.1))
  end
  Ok(out.sort_by_desc(fn(w) w.created_at end))
end

fn asset_record_unchanged?(a: AssetRecord, b: AssetRecord) : Bool
  a.key == b.key and
    a.group == b.group and
    a.description == b.description and
    a.owner == b.owner and
    a.kind_tag == b.kind_tag and
    a.source_path == b.source_path and
    a.deps == b.deps and
    a.partitions == b.partitions and
    a.schedule == b.schedule and
    a.materialization == b.materialization and
    a.target_table == b.target_table and
    a.code_hash == b.code_hash and
    a.plan_fingerprint == b.plan_fingerprint and
    a.fp8 == b.fp8 and
    a.staleness == b.staleness and
    a.staleness_reason == b.staleness_reason and
    a.policy_ok == b.policy_ok and
    a.diagnostics == b.diagnostics and
    a.columns_json == b.columns_json and
    a.privacy_tags == b.privacy_tags and
    a.k_anonymity_cleared == b.k_anonymity_cleared and
    a.pushdown_summary == b.pushdown_summary and
    a.explain_text == b.explain_text and
    a.last_run_id == b.last_run_id and
    a.last_materialized_at == b.last_materialized_at
end

fn schedule_record_unchanged?(a: ScheduleRuntimeRecord, b: ScheduleRuntimeRecord) : Bool
  a.key == b.key and
    a.kind == b.kind and
    a.name == b.name and
    a.enabled == b.enabled and
    a.expr_or_kind == b.expr_or_kind and
    a.target_assets == b.target_assets and
    a.last_fired_at == b.last_fired_at and
    a.next_fire_at == b.next_fire_at and
    a.watermark == b.watermark and
    a.last_status == b.last_status
end

fn world_status_text(st: World.WorldStatus) : Text
  case st
    World.Open: "open"
    World.Landed(commit_txid: _): "landed"
    World.Rejected(reason: r): "rejected: #{r}"
    World.Dropped: "dropped"
  end
end

fn asset_source_path(a: AssetDef) : Text
  case a.kind
    Config.DanaAsset(file: f, allow_export: _, dialect: _, args: _): f
    Config.SqlAsset(file: f, dialect: _, db: _): f
    Config.KeelAsset(tool: t, args: args): "#{t} #{args.join(" ")}".trim
    Config.CommandAsset(cmd: c): c
    Config.SourceAsset(source_key: sk, connector: conn): "source:#{conn}:#{sk}"
  end
end

## Lists all registered assets sorted by key (`ReadFiles`-only).
fn list_assets(rf: ReadFiles, path: Text) : Result(List(AssetRecord), StoreError)
  return Ok([]) if not rf.exists?(path)
  rows = try Ledger.read_locked(
    rf,
    path,
    ledger_schema(),
    map_ledger,
    fn(db)
      pairs = try Table.all(Ledger.store(db), assets_table()).map_error(map_table)
      Ok(pairs.map(fn(p) p.1 end))
    end
  )
  Ok(rows.sort_by(fn(a) a.key end))
end

## Fetches a single asset record (`ReadFiles`-only).
fn get_asset(rf: ReadFiles, path: Text, key: Text) : Result(Option(AssetRecord), StoreError)
  return Ok(None) if not rf.exists?(path)
  Ledger.read_locked(
    rf,
    path,
    ledger_schema(),
    map_ledger,
    fn(db) Table.get(Ledger.store(db), assets_table(), key).map_error(map_table) end
  )
end

## Extracts `asset_key -> (code_hash, plan_fingerprint, last_checks_passed?)` for staleness planning.
fn last_state_map(rf: ReadFiles, path: Text) : Result(Map(Text, (Text, Text, Bool)), StoreError)
  return Ok({}) if not rf.exists?(path)
  Ledger.read_locked(
    rf,
    path,
    ledger_schema(),
    map_ledger,
    fn(db)
      st = Ledger.store(db)
      asset_pairs = try Table.all(st, assets_table()).map_error(map_table)
      chk_pairs = try Table.all(st, check_results_table()).map_error(map_table)
      Ok(compute_last_state_map(asset_pairs.map(fn(p) p.1 end), chk_pairs.map(fn(p) p.1 end)))
    end
  )
end

## Lists runs newest first (`ReadFiles`-only).
fn list_runs(rf: ReadFiles, path: Text, limit: Int) : Result(List(RunRecord), StoreError)
  return Ok([]) if not rf.exists?(path)
  safe_lim = if limit <= 0: 50 else: limit
  rows = try Ledger.read_locked(
    rf,
    path,
    ledger_schema(),
    map_ledger,
    fn(db)
      pairs = try Table.all(Ledger.store(db), runs_table()).map_error(map_table)
      Ok(pairs.map(fn(p) p.1 end))
    end
  )
  Ok(rows.sort_by_desc(fn(r) r.seq end).take(safe_lim))
end

## Gets one `RunRecord` (`ReadFiles`-only).
fn get_run(rf: ReadFiles, path: Text, run_id: Text) : Result(Option(RunRecord), StoreError)
  return Ok(None) if not rf.exists?(path)
  Ledger.read_locked(
    rf,
    path,
    ledger_schema(),
    map_ledger,
    fn(db) Table.get(Ledger.store(db), runs_table(), run_id).map_error(map_table) end
  )
end

## Lists steps belonging to `run_id` ordered by wave then asset key (`ReadFiles`-only).
fn list_step_runs(rf: ReadFiles, path: Text, run_id: Text) : Result(List(StepRunRecord), StoreError)
  return Ok([]) if not rf.exists?(path)
  rows = try Ledger.read_locked(
    rf,
    path,
    ledger_schema(),
    map_ledger,
    fn(db)
      pairs = try Table.scan(
        Ledger.store(db),
        step_runs_table(),
        Some("#{run_id}::"),
        Some("#{run_id}:;"),
        0
      ).map_error(map_table)
      Ok(pairs.map(fn(p) p.1 end).filter(fn(s) s.run_id == run_id end))
    end
  )
  Ok(rows.sort_by(fn(s) (s.wave_index, s.asset_key) end))
end

## Lists structured observations for `asset_key`, newest first (`ReadFiles`-only).
fn list_observations(
  rf: ReadFiles,
  path: Text,
  asset_key: Text,
  limit: Int
) : Result(List(ObservationRecord), StoreError)
  return Ok([]) if not rf.exists?(path)
  safe_lim = if limit <= 0: 30 else: limit
  rows = try Ledger.read_locked(
    rf,
    path,
    ledger_schema(),
    map_ledger,
    fn(db)
      pairs = try Table.scan(
        Ledger.store(db),
        observations_table(),
        Some("#{asset_key}::"),
        Some("#{asset_key}:;"),
        0
      ).map_error(map_table)
      Ok(pairs.map(fn(p) p.1 end).filter(fn(o) o.asset_key == asset_key end))
    end
  )
  Ok(rows.sort_by_desc(fn(o) o.seq end).take(safe_lim))
end

## Lists check results for a specific run (`ReadFiles`-only).
fn list_checks_for_run(rf: ReadFiles, path: Text, run_id: Text) : Result(List(CheckRecord), StoreError)
  return Ok([]) if not rf.exists?(path)
  rows = try Ledger.read_locked(
    rf,
    path,
    ledger_schema(),
    map_ledger,
    fn(db)
      pairs = try Table.scan(
        Ledger.store(db),
        check_results_table(),
        Some("#{run_id}::"),
        Some("#{run_id}:;"),
        0
      ).map_error(map_table)
      Ok(pairs.map(fn(p) p.1 end))
    end
  )
  Ok(rows.sort_by(fn(c) (c.asset_key, c.check_name) end))
end

## Lists recent check results for `asset_key` (`ReadFiles`-only).
fn list_checks_for_asset(
  rf: ReadFiles,
  path: Text,
  asset_key: Text,
  limit: Int
) : Result(List(CheckRecord), StoreError)
  return Ok([]) if not rf.exists?(path)
  safe_lim = if limit <= 0: 30 else: limit
  rows = try Ledger.read_locked(
    rf,
    path,
    ledger_schema(),
    map_ledger,
    fn(db)
      pairs = try Table.all(Ledger.store(db), check_results_table()).map_error(map_table)
      Ok(pairs.map(fn(p) p.1 end).filter(fn(c) c.asset_key == asset_key end))
    end
  )
  Ok(rows.sort_by_desc(fn(c) c.recorded_at end).take(safe_lim))
end

## Lists materialized partitions for `asset_key` (`ReadFiles`-only).
fn list_partitions(
  rf: ReadFiles,
  path: Text,
  asset_key: Text
) : Result(List(PartitionStateRecord), StoreError)
  return Ok([]) if not rf.exists?(path)
  rows = try Ledger.read_locked(
    rf,
    path,
    ledger_schema(),
    map_ledger,
    fn(db)
      pairs = try Table.scan(
        Ledger.store(db),
        partitions_table(),
        Some("#{asset_key}::"),
        Some("#{asset_key}:;"),
        0
      ).map_error(map_table)
      Ok(pairs.map(fn(p) p.1 end).filter(fn(pr) pr.asset_key == asset_key end))
    end
  )
  Ok(rows.sort_by(fn(pr) pr.partition_key end))
end

## Lists virtual environment pointer snapshots (`ReadFiles`-only).
fn list_virtual_envs(rf: ReadFiles, path: Text) : Result(List(VirtualEnvSnapshot), StoreError)
  return Ok([]) if not rf.exists?(path)
  rows = try Ledger.read_locked(
    rf,
    path,
    ledger_schema(),
    map_ledger,
    fn(db)
      pairs = try Table.all(Ledger.store(db), virtual_envs_table()).map_error(map_table)
      Ok(pairs.map(fn(p) p.1 end))
    end
  )
  Ok(rows.sort_by_desc(fn(v) (v.env_name, v.version) end))
end

## Returns the active snapshot for `env_name` if one exists (`ReadFiles`-only).
fn get_active_virtual_env(
  rf: ReadFiles,
  path: Text,
  env_name: Text
) : Result(Option(VirtualEnvSnapshot), StoreError)
  all = try list_virtual_envs(rf, path)
  Ok(all.find(fn(v) v.env_name == env_name and v.active end))
end

## Lists schedule and sensor runtime states (`ReadFiles`-only).
fn list_schedules(rf: ReadFiles, path: Text) : Result(List(ScheduleRuntimeRecord), StoreError)
  return Ok([]) if not rf.exists?(path)
  rows = try Ledger.read_locked(
    rf,
    path,
    ledger_schema(),
    map_ledger,
    fn(db)
      pairs = try Table.all(Ledger.store(db), schedules_table()).map_error(map_table)
      Ok(pairs.map(fn(p) p.1 end))
    end
  )
  Ok(rows.sort_by(fn(s) s.key end))
end

## Lists outbound alert receipts newest first (`ReadFiles`-only).
fn list_alerts(rf: ReadFiles, path: Text, limit: Int) : Result(List(AlertReceipt), StoreError)
  return Ok([]) if not rf.exists?(path)
  safe_lim = if limit <= 0: 50 else: limit
  rows = try Ledger.read_locked(
    rf,
    path,
    ledger_schema(),
    map_ledger,
    fn(db)
      pairs = try Table.all(Ledger.store(db), alerts_table()).map_error(map_table)
      Ok(pairs.map(fn(p) p.1 end))
    end
  )
  Ok(rows.sort_by_desc(fn(a) a.sent_at end).take(safe_lim))
end

## Lists speculative stage worlds newest first with live status from `Modb.World` (`ReadFiles`-only).
fn list_worlds(rf: ReadFiles, path: Text) : Result(List(StageWorldMeta), StoreError)
  return Ok([]) if not rf.exists?(path)
  Ledger.read_locked(
    rf,
    path,
    ledger_schema(),
    map_ledger,
    fn(db) hydrate_worlds(Ledger.store(db)) end
  )
end

## Loads one `StageWorldMeta` (`ReadFiles`-only).
fn get_world_meta(rf: ReadFiles, path: Text, world_id: Text) : Result(Option(StageWorldMeta), StoreError)
  return Ok(None) if not rf.exists?(path)
  Ledger.read_locked(
    rf,
    path,
    ledger_schema(),
    map_ledger,
    fn(db)
      st = Ledger.store(db)
      got = try Table.get(st, worlds_meta_table(), world_id).map_error(map_table)
      case got
        Some(wm): Ok(Some(hydrate_world_meta(st, wm)))
        None: Ok(None)
      end
    end
  )
end

## Reads recent entries from the hash-chained `_modb_audit` ledger (`ReadFiles`-only).
fn audit_history(rf: ReadFiles, path: Text, limit: Int) : Result(List(AuditItem), StoreError)
  return Ok([]) if not rf.exists?(path)
  safe_lim = if limit <= 0: 50 else: limit
  Ledger.read_locked(
    rf,
    path,
    ledger_schema(),
    map_ledger,
    fn(db)
      entries = try Ledger.audit_tail(db, safe_lim).map_error(map_ledger)
      Ok(
        entries.reverse.map(
          fn(ev)
            AuditItem(
              seq: ev.seq,
              principal: ev.principal,
              action: ev.action,
              reason: ev.reason,
              summary: ev.summary,
              at: ev.at.to_text
            )
          end
        )
      )
    end
  )
end

## Cryptographically verifies every hash-chained ledger block & table invariant (`ReadFiles`-only).
fn verify_ledger(rf: ReadFiles, path: Text) : Result(Ledger.FullReport, StoreError)
  return Error(Schema.StoreBadInput(reason: "ledger database has not been initialized yet")) if not rf.exists?(
    path
  )
  Ledger.read_locked(
    rf,
    path,
    ledger_schema(),
    map_ledger,
    fn(db) Ledger.verify_all(db).map_error(map_ledger) end
  )
end

## Single-pass snapshot for `GET /` Asset Graph (`ReadFiles`-only).
fn read_asset_graph_snapshot(
  rf: ReadFiles,
  path: Text,
  run_limit: Int
) : Result(AssetGraphSnapshot, StoreError)
  if not rf.exists?(path)
    return Ok(AssetGraphSnapshot(last_state: {}, assets: [], virtual_envs: [], runs: [], worlds: []))
  end
  safe_lim = if run_limit <= 0: 15 else: run_limit
  Ledger.read_locked(
    rf,
    path,
    ledger_schema(),
    map_ledger,
    fn(db)
      st = Ledger.store(db)
      asset_pairs = try Table.all(st, assets_table()).map_error(map_table)
      assets = asset_pairs.map(fn(p) p.1 end).sort_by(fn(a) a.key end)
      chk_pairs = try Table.all(st, check_results_table()).map_error(map_table)
      last_state = compute_last_state_map(assets, chk_pairs.map(fn(p) p.1 end))
      venv_pairs = try Table.all(st, virtual_envs_table()).map_error(map_table)
      virtual_envs = venv_pairs.map(fn(p) p.1 end).sort_by_desc(fn(v) (v.env_name, v.version) end)
      run_pairs = try Table.all(st, runs_table()).map_error(map_table)
      runs = run_pairs.map(fn(p) p.1 end).sort_by_desc(fn(r) r.seq end).take(safe_lim)
      worlds = try hydrate_worlds(st)
      Ok(
        AssetGraphSnapshot(
          last_state: last_state,
          assets: assets,
          virtual_envs: virtual_envs,
          runs: runs,
          worlds: worlds
        )
      )
    end
  )
end

## Single-pass snapshot for `GET /assets/:key` Asset Inspector (`ReadFiles`-only).
fn read_asset_detail_snapshot(
  rf: ReadFiles,
  path: Text,
  key: Text
) : Result(AssetDetailSnapshot, StoreError)
  if not rf.exists?(path)
    return Ok(
      AssetDetailSnapshot(
        last_state: {},
        assets: [],
        observations: [],
        checks: [],
        partitions: [],
        recent_steps: []
      )
    )
  end
  Ledger.read_locked(
    rf,
    path,
    ledger_schema(),
    map_ledger,
    fn(db)
      st = Ledger.store(db)
      asset_pairs = try Table.all(st, assets_table()).map_error(map_table)
      assets = asset_pairs.map(fn(p) p.1 end).sort_by(fn(a) a.key end)
      chk_pairs = try Table.all(st, check_results_table()).map_error(map_table)
      all_chks = chk_pairs.map(fn(p) p.1 end)
      last_state = compute_last_state_map(assets, all_chks)
      checks = all_chks.filter(fn(c) c.asset_key == key end).sort_by_desc(fn(c) c.recorded_at end).take(
        20
      )
      obs_pairs = try Table.scan(
        st,
        observations_table(),
        Some("#{key}::"),
        Some("#{key}:;"),
        0
      ).map_error(map_table)
      observations = obs_pairs.map(fn(p) p.1 end).filter(fn(o) o.asset_key == key end).sort_by_desc(
        fn(o) o.seq end
      ).take(30)
      part_pairs = try Table.scan(
        st,
        partitions_table(),
        Some("#{key}::"),
        Some("#{key}:;"),
        0
      ).map_error(map_table)
      partitions = part_pairs.map(fn(p) p.1 end).filter(fn(pr) pr.asset_key == key end).sort_by(
        fn(pr) pr.partition_key end
      )
      run_pairs = try Table.all(st, runs_table()).map_error(map_table)
      recent_runs = run_pairs.map(fn(p) p.1 end).sort_by_desc(fn(r) r.seq end).take(15)
      var recent_steps = []
      for r in recent_runs
        spairs = try Table.scan(
          st,
          step_runs_table(),
          Some("#{r.id}::"),
          Some("#{r.id}:;"),
          0
        ).map_error(map_table)
        rsteps = spairs.map(fn(p) p.1 end).filter(
          fn(s) s.run_id == r.id and s.asset_key == key end
        ).sort_by(fn(s) (s.wave_index, s.asset_key) end)
        recent_steps = recent_steps.concat(rsteps)
      end
      Ok(
        AssetDetailSnapshot(
          last_state: last_state,
          assets: assets,
          observations: observations,
          checks: checks,
          partitions: partitions,
          recent_steps: recent_steps
        )
      )
    end
  )
end

## Single-pass snapshot for `GET /runs` Timeline (`ReadFiles`-only).
fn read_runs_timeline_snapshot(
  rf: ReadFiles,
  path: Text,
  run_id: Option(Text),
  limit: Int
) : Result(RunsTimelineSnapshot, StoreError)
  if not rf.exists?(path)
    return Ok(
      RunsTimelineSnapshot(
        runs: [],
        selected_run: None,
        steps: [],
        checks: [],
        worlds: [],
        virtual_envs: []
      )
    )
  end
  safe_lim = if limit <= 0: 50 else: limit
  Ledger.read_locked(
    rf,
    path,
    ledger_schema(),
    map_ledger,
    fn(db)
      st = Ledger.store(db)
      run_pairs = try Table.all(st, runs_table()).map_error(map_table)
      runs = run_pairs.map(fn(p) p.1 end).sort_by_desc(fn(r) r.seq end).take(safe_lim)
      sel = case run_id
        Some(rid) if not rid.trim.empty?: runs.find(fn(r) r.id == rid.trim end)
        Some(_) | None: runs.first
      end
      steps = case sel
        Some(r):
          spairs = try Table.scan(
            st,
            step_runs_table(),
            Some("#{r.id}::"),
            Some("#{r.id}:;"),
            0
          ).map_error(map_table)
          spairs.map(fn(p) p.1 end).filter(fn(s) s.run_id == r.id end).sort_by(
            fn(s) (s.wave_index, s.asset_key) end
          )
        None: []
      end
      checks = case sel
        Some(r):
          cpairs = try Table.scan(
            st,
            check_results_table(),
            Some("#{r.id}::"),
            Some("#{r.id}:;"),
            0
          ).map_error(map_table)
          cpairs.map(fn(p) p.1 end).sort_by(fn(c) (c.asset_key, c.check_name) end)
        None: []
      end
      worlds = try hydrate_worlds(st)
      venv_pairs = try Table.all(st, virtual_envs_table()).map_error(map_table)
      virtual_envs = venv_pairs.map(fn(p) p.1 end).sort_by_desc(fn(v) (v.env_name, v.version) end)
      Ok(
        RunsTimelineSnapshot(
          runs: runs,
          selected_run: sel,
          steps: steps,
          checks: checks,
          worlds: worlds,
          virtual_envs: virtual_envs
        )
      )
    end
  )
end

## Single-pass snapshot for `GET /schedules` (`ReadFiles`-only).
fn read_schedules_snapshot(
  rf: ReadFiles,
  path: Text,
  alert_limit: Int
) : Result(SchedulesSnapshot, StoreError)
  return Ok(SchedulesSnapshot(schedules: [], alerts: [])) if not rf.exists?(path)
  safe_lim = if alert_limit <= 0: 50 else: alert_limit
  Ledger.read_locked(
    rf,
    path,
    ledger_schema(),
    map_ledger,
    fn(db)
      st = Ledger.store(db)
      sched_pairs = try Table.all(st, schedules_table()).map_error(map_table)
      schedules = sched_pairs.map(fn(p) p.1 end).sort_by(fn(s) s.key end)
      alert_pairs = try Table.all(st, alerts_table()).map_error(map_table)
      alerts = alert_pairs.map(fn(p) p.1 end).sort_by_desc(fn(a) a.sent_at end).take(safe_lim)
      Ok(SchedulesSnapshot(schedules: schedules, alerts: alerts))
    end
  )
end

## Single-pass snapshot for `GET /governance` (`ReadFiles`-only).
fn read_governance_snapshot(
  rf: ReadFiles,
  path: Text,
  audit_limit: Int
) : Result(GovernanceSnapshot, StoreError)
  if not rf.exists?(path)
    return Ok(
      GovernanceSnapshot(
        ledger_verified: false,
        ledger_tip_hash: "",
        ledger_entries: 0,
        assets: [],
        virtual_envs: [],
        audit_feed: [],
        users: [],
        api_tokens: [],
        bridge_proposals: []
      )
    )
  end
  safe_lim = if audit_limit <= 0: 50 else: audit_limit
  Ledger.read_locked(
    rf,
    path,
    ledger_schema(),
    map_ledger,
    fn(db)
      (led_ok, tip, cnt) = case Ledger.verify_all(db)
        Ok(rep): (true, rep.audit.last_hash, rep.audit.entry_count)
        Error(_): (false, "", 0)
      end
      st = Ledger.store(db)
      asset_pairs = try Table.all(st, assets_table()).map_error(map_table)
      assets = asset_pairs.map(fn(p) p.1 end).sort_by(fn(a) a.key end)
      venv_pairs = try Table.all(st, virtual_envs_table()).map_error(map_table)
      virtual_envs = venv_pairs.map(fn(p) p.1 end).sort_by_desc(fn(v) (v.env_name, v.version) end)
      entries = try Ledger.audit_tail(db, safe_lim).map_error(map_ledger)
      audit_feed = entries.reverse.map(
        fn(ev)
          AuditItem(
            seq: ev.seq,
            principal: ev.principal,
            action: ev.action,
            reason: ev.reason,
            summary: ev.summary,
            at: ev.at.to_text
          )
        end
      )
      u_pairs = try Table.all(st, users_table()).map_error(map_table)
      um_pairs = try Table.all(st, user_meta_table()).map_error(map_table)
      meta_map = build_user_meta_map(um_pairs)
      users = u_pairs.map(fn(p) to_user_view(p.1, meta_map.get(p.1.id)) end).sort_by(
        fn(u) (u.created_at, u.id) end
      )
      tok_pairs = try Table.all(st, api_tokens_table()).map_error(map_table)
      api_tokens = tok_pairs.map(fn(p) to_token_view(p.1) end).sort_by_desc(
        fn(t) (t.created_at, t.id) end
      )
      prop_pairs = try Table.all(st, bridge_proposals_table()).map_error(map_table)
      bridge_proposals = prop_pairs.map(fn(p) p.1 end).sort_by_desc(fn(pr) (pr.proposed_at, pr.id) end)
      Ok(
        GovernanceSnapshot(
          ledger_verified: led_ok,
          ledger_tip_hash: tip,
          ledger_entries: cnt,
          assets: assets,
          virtual_envs: virtual_envs,
          audit_feed: audit_feed,
          users: users,
          api_tokens: api_tokens,
          bridge_proposals: bridge_proposals
        )
      )
    end
  )
end

## Builds a tamper-evident JSON Run Proof Receipt verifying the audit chain & asset provenance.
fn build_proof_receipt(rf: ReadFiles, path: Text, run_id: Text) : Result(Json, StoreError)
  return Error(Schema.StoreBadInput(reason: "ledger database has not been initialized yet")) if not rf.exists?(
    path
  )
  (rep, run_rec, steps, checks, asset_pairs) = try Ledger.read_locked(
    rf,
    path,
    ledger_schema(),
    map_ledger,
    fn(db)
      rep = try Ledger.verify_all(db).map_error(map_ledger)
      st = Ledger.store(db)
      run_rec = try (try Table.get(st, runs_table(), run_id).map_error(map_table)).or_fail(
        Schema.RecordNotFound(kind: "run", id: run_id)
      )
      spairs = try Table.scan(
        st,
        step_runs_table(),
        Some("#{run_id}::"),
        Some("#{run_id}:;"),
        0
      ).map_error(map_table)
      steps = spairs.map(fn(p) p.1 end).filter(fn(s) s.run_id == run_id end).sort_by(
        fn(s) (s.wave_index, s.asset_key) end
      )
      cpairs = try Table.scan(
        st,
        check_results_table(),
        Some("#{run_id}::"),
        Some("#{run_id}:;"),
        0
      ).map_error(map_table)
      checks = cpairs.map(fn(p) p.1 end).sort_by(fn(c) (c.asset_key, c.check_name) end)
      apairs = try Table.all(st, assets_table()).map_error(map_table)
      Ok((rep, run_rec, steps, checks, apairs))
    end
  )
  asset_map = asset_pairs.to_map

  var step_proofs = []
  for s in steps
    a_opt = asset_map.get(s.asset_key)
    tags = case a_opt
      Some(a): a.privacy_tags
      None: []
    end
    step_proofs = step_proofs.append(
      Json.Object({
        "asset_key": Json.String(s.asset_key),
        "wave": Json.int(s.wave_index),
        "status": Json.String(s.status),
        "fingerprint": Json.String(s.fingerprint),
        "physical_table": s.physical_table.to_json,
        "privacy_tags": tags.to_json,
        "duration_ms": Json.int(s.duration_ms)
      })
    )
  end

  Ok(
    Json.Object({
      "schema_version": Json.String("danaflow.proof.v1"),
      "ledger_verified": Json.Boolean(true),
      "ledger_tip_hash": Json.String(rep.audit.last_hash),
      "ledger_entries": Json.int(rep.audit.entry_count),
      "invariants_checked": Json.int(rep.invariants_checked),
      "run": run_rec.to_json,
      "steps": Json.Array(step_proofs),
      "checks": checks.to_json
    })
  )
end

## Full-text BM25+ search across registered assets, runs, and scrubbed step logs (`ReadFiles`-only).
fn search_control_plane(
  rf: ReadFiles,
  path: Text,
  query: Text,
  limit: Int
) : Result(List(SearchHitView), StoreError)
  q = query.trim
  return Ok([]) if q.empty? or not rf.exists?(path)
  safe_lim = if limit <= 0: 20 else: limit
  opts = Fts.default_search_options(safe_lim)
  page = try Search.query_text(rf, path, search_fts_index(), q, opts, 1, safe_lim).map_error(
    map_search
  )
  return Ok([]) if page.hits.empty?

  Ledger.read_locked(
    rf,
    path,
    ledger_schema(),
    map_ledger,
    fn(db)
      st = Ledger.store(db)
      assets = assets_table()
      runs = runs_table()
      steps = step_runs_table()
      var views = []
      for h in page.hits
        if h.doc_id.starts_with?("asset:")
          ak = h.doc_id.drop_prefix("asset:") or ""
          title = case Table.get(st, assets, ak)
            Ok(Some(a)): "Asset #{a.key} (#{a.kind_tag} | #{a.staleness})"
            Ok(None) | Error(_): ak
          end
          views = views.append(
            SearchHitView(
              doc_id: h.doc_id,
              kind: "asset",
              title: title,
              matched_terms: h.matched_terms,
              matched_fields: h.matched_fields,
              score: h.score
            )
          )
        else if h.doc_id.starts_with?("run:")
          rid = h.doc_id.drop_prefix("run:") or ""
          title = case Table.get(st, runs, rid)
            Ok(Some(r)): "Run #{r.id} (#{r.status} | #{r.trigger})"
            Ok(None) | Error(_): rid
          end
          views = views.append(
            SearchHitView(
              doc_id: h.doc_id,
              kind: "run",
              title: title,
              matched_terms: h.matched_terms,
              matched_fields: h.matched_fields,
              score: h.score
            )
          )
        else if h.doc_id.starts_with?("step:")
          sk = h.doc_id.drop_prefix("step:") or ""
          title = case Table.get(st, steps, sk)
            Ok(Some(s)): "Step #{s.asset_key} in #{s.run_id} (#{s.status})"
            Ok(None) | Error(_): sk
          end
          views = views.append(
            SearchHitView(
              doc_id: h.doc_id,
              kind: "step",
              title: title,
              matched_terms: h.matched_terms,
              matched_fields: h.matched_fields,
              score: h.score
            )
          )
        end
      end
      Ok(views)
    end
  )
end

## Looks up a user by email (`ReadFiles`-only).
fn find_user_by_email(rf: ReadFiles, path: Text, email: Text) : Result(
  Option(AdminUserRecord),
  StoreError
)
  return Ok(None) if not rf.exists?(path)
  clean = email.trim.ascii_lowercase
  Ledger.read_locked(
    rf,
    path,
    ledger_schema(),
    map_ledger,
    fn(db)
      pairs = try Table.all(Ledger.store(db), users_table()).map_error(map_table)
      Ok(pairs.map(fn(p) p.1 end).find(fn(u) u.email.ascii_lowercase == clean end))
    end
  )
end

## Looks up a user by ID (`ReadFiles`-only).
fn find_user_by_id(rf: ReadFiles, path: Text, user_id: Text) : Result(
  Option(AdminUserRecord),
  StoreError
)
  return Ok(None) if not rf.exists?(path)
  Ledger.read_locked(
    rf,
    path,
    ledger_schema(),
    map_ledger,
    fn(db) Table.get(Ledger.store(db), users_table(), user_id).map_error(map_table) end
  )
end

## Synchronizes manifest assets, planned fingerprints, introspection reports, and cron/sensor schedules.
fn sync_manifest(
  files: Files,
  path: Text,
  clock: Clock,
  m: Manifest,
  plan: ExecutionPlan,
  introspections: Map(Text, AssetIntrospection),
  principal: Text
) : Result(List(AssetRecord), StoreError)
  now = clock.now
  now_iso = now.to_text
  atbl = assets_table()
  stbl = schedules_table()
  fts_idx = search_fts_index()

  Ledger.locked(
    files,
    path,
    ledger_schema(),
    now,
    map_ledger,
    fn(db)
      st = Ledger.store(db)
      existing_assets = try Table.all(st, atbl).map_error(map_table)
      existing_map = existing_assets.to_map
      existing_scheds = try Table.all(st, stbl).map_error(map_table)
      sched_map = existing_scheds.to_map

      var changed_assets = []
      var changed_scheds = []
      var all_out_recs = []

      for a in m.assets
        prev_opt = existing_map.get(a.key)
        pnode_opt = plan.nodes.get(a.key)
        intr_opt = introspections.get(a.key)
        fp = case pnode_opt
          Some(pn): pn.plan_fingerprint
          None: ""
        end
        fp8 = case pnode_opt
          Some(pn): pn.fp8
          None: "pending"
        end
        ch = case pnode_opt
          Some(pn): pn.code_hash
          None: ""
        end
        stale = case pnode_opt
          Some(pn): staleness_text(pn.staleness)
          None: "never_materialized"
        end
        stale_why = case pnode_opt
          Some(pn): pn.reason
          None: "not planned"
        end
        rec = AssetRecord(
          key: a.key,
          group: a.group,
          description: a.description,
          owner: a.owner,
          kind_tag: asset_kind_tag(a.kind),
          source_path: asset_source_path(a),
          deps: a.deps,
          partitions: a.partitions,
          schedule: a.schedule,
          materialization: materialization_tag(a.materialization),
          target_table: a.target_table,
          code_hash: ch,
          plan_fingerprint: fp,
          fp8: fp8,
          staleness: stale,
          staleness_reason: stale_why,
          policy_ok: case intr_opt
            Some(i): i.policy_ok
            None:
              case prev_opt
                Some(po): po.policy_ok
                None: true
              end
          end,
          diagnostics: case intr_opt
            Some(i): i.diagnostics
            None:
              case prev_opt
                Some(po): po.diagnostics
                None: []
              end
          end,
          columns_json: case intr_opt
            Some(i): i.columns.to_json.to_text
            None:
              case prev_opt
                Some(po): po.columns_json
                None: "[]"
              end
          end,
          privacy_tags: case intr_opt
            Some(i): i.privacy_tags
            None:
              case prev_opt
                Some(po): po.privacy_tags
                None: a.tags
              end
          end,
          k_anonymity_cleared: case intr_opt
            Some(i): i.k_anonymity_cleared
            None:
              case prev_opt
                Some(po): po.k_anonymity_cleared
                None: true
              end
          end,
          pushdown_summary: case intr_opt
            Some(i): i.pushdown_summary
            None:
              case prev_opt
                Some(po): po.pushdown_summary
                None: asset_kind_tag(a.kind)
              end
          end,
          explain_text: case intr_opt
            Some(i): cap_explain_text(i.explain_text)
            None:
              case prev_opt
                Some(po): po.explain_text
                None: ""
              end
          end,
          last_run_id: case prev_opt
            Some(po): po.last_run_id
            None: None
          end,
          last_materialized_at: case prev_opt
            Some(po): po.last_materialized_at
            None: None
          end,
          updated_at: now_iso
        )
        keep_rec = case prev_opt
          Some(po):
            if asset_record_unchanged?(po, rec)
              po
            else
              changed_assets = changed_assets.append(rec)
              rec
            end
          None:
            changed_assets = changed_assets.append(rec)
            rec
        end
        all_out_recs = all_out_recs.append(keep_rec)

        case a.schedule
          Some(cron_expr):
            skey = schedule_key("cron", a.key)
            prev_s = sched_map.get(skey)
            next_t = case prev_s
              Some(ps):
                if ps.expr_or_kind == cron_expr
                  case ps.next_fire_at
                    Some(_): ps.next_fire_at
                    None:
                      case Cron.parse(cron_expr)
                        Ok(cspec):
                          case Cron.next_fire_after(cspec, now)
                            Some(t): Some(t.to_text)
                            None: None
                          end
                        Error(_): None
                      end
                  end
                else
                  case Cron.parse(cron_expr)
                    Ok(cspec):
                      case Cron.next_fire_after(cspec, now)
                        Some(t): Some(t.to_text)
                        None: None
                      end
                    Error(_): None
                  end
                end
              None:
                case Cron.parse(cron_expr)
                  Ok(cspec):
                    case Cron.next_fire_after(cspec, now)
                      Some(t): Some(t.to_text)
                      None: None
                    end
                  Error(_): None
                end
            end
            srec = ScheduleRuntimeRecord(
              key: skey,
              kind: "cron",
              name: a.key,
              enabled: case prev_s
                Some(ps): ps.enabled
                None: true
              end,
              expr_or_kind: cron_expr,
              target_assets: [a.key],
              last_fired_at: case prev_s
                Some(ps): ps.last_fired_at
                None: None
              end,
              next_fire_at: next_t,
              watermark: case prev_s
                Some(ps): ps.watermark
                None: None
              end,
              last_status: case prev_s
                Some(ps): ps.last_status
                None: "idle"
              end
            )
            sched_changed? = case prev_s
              Some(ps): not schedule_record_unchanged?(ps, srec)
              None: true
            end
            if sched_changed?
              changed_scheds = changed_scheds.append(srec)
            end
          None: Unit
        end
      end

      for sens in m.sensors
        skey = schedule_key("sensor", sens.name)
        prev_s = sched_map.get(skey)
        srec = ScheduleRuntimeRecord(
          key: skey,
          kind: "sensor",
          name: sens.name,
          enabled: case prev_s
            Some(ps): ps.enabled
            None: sens.enabled
          end,
          expr_or_kind: sens.kind,
          target_assets: sens.target_assets,
          last_fired_at: case prev_s
            Some(ps): ps.last_fired_at
            None: None
          end,
          next_fire_at: None,
          watermark: case prev_s
            Some(ps): ps.watermark
            None: None
          end,
          last_status: case prev_s
            Some(ps): ps.last_status
            None: "watching"
          end
        )
        sched_changed? = case prev_s
          Some(ps): not schedule_record_unchanged?(ps, srec)
          None: true
        end
        if sched_changed?
          changed_scheds = changed_scheds.append(srec)
        end
      end

      sorted_out = all_out_recs.sort_by(fn(a) a.key end)
      if changed_assets.empty? and changed_scheds.empty?
        return Ok(sorted_out)
      end

      meta = Ledger.WriteMeta(
        principal: principal,
        action: "manifest.sync",
        reason: "sync #{m.assets.size} asset(s) for #{m.project.name}",
        at: now
      )
      payload = Json.Object({
        "project": Json.String(m.project.name),
        "asset_count": Json.int(m.assets.size),
        "changed_assets": Json.int(changed_assets.size),
        "changed_schedules": Json.int(changed_scheds.size)
      })
      (_db2, saved) = try Ledger.transact(
        db,
        meta,
        "sync manifest '#{m.project.name}' (#{changed_assets.size} asset(s), #{changed_scheds.size} schedule(s))",
        payload,
        map_ledger,
        fn(tx)
          var cur = tx
          for rec in changed_assets
            cur = try Table.put(cur, atbl, rec.key, rec).map_error(map_table)
            cur = try Search.tx_upsert_doc(cur, fts_idx, None, asset_fts_doc(rec)).map_error(
              map_search
            )
          end
          for srec in changed_scheds
            cur = try Table.put(cur, stbl, srec.key, srec).map_error(map_table)
          end
          Ok((cur, sorted_out))
        end
      )
      Ok(saved)
    end
  )
end

## Queues a new pipeline run and pre-populates `StepRunRecord` entries across topological waves.
fn queue_run(
  files: Files,
  path: Text,
  clock: Clock,
  rng: SecureRandom,
  m: Manifest,
  plan: ExecutionPlan,
  trigger: Text,
  env_name: Text,
  virtual_env: Text,
  mode: Text,
  world_id: Option(Text),
  partition_opt: Option(Text),
  pid_epoch: Text,
  principal: Text
) : Result((RunRecord, List(StepRunRecord)), StoreError)
  return Error(Schema.StoreBadInput(reason: "no assets selected for execution")) if plan.selected.empty?
  now = clock.now
  now_iso = now.to_text
  suffix = rng.bytes(3).to_hex
  by_key = m.assets.map(fn(a) (a.key, a) end).to_map

  Ledger.locked(
    files,
    path,
    ledger_schema(),
    now,
    map_ledger,
    fn(db)
      seq = (try Table.get(Ledger.store(db), counters_table(), "next_run_seq").map_error(map_table)) or
        1
      run_id = "run_#{pad_seq6(seq)}_#{suffix}"
      rec = RunRecord(
        id: run_id,
        seq: seq,
        trigger: trigger,
        env_name: env_name,
        virtual_env: virtual_env,
        mode: mode,
        world_id: world_id,
        status: "queued",
        selected_assets: plan.selected,
        partition_key: partition_opt,
        pid_epoch: pid_epoch,
        started_at: now_iso,
        finished_at: None,
        duration_ms: 0,
        summary: "Queued #{plan.selected.size} asset(s) across #{plan.waves.size} wave(s)"
      )
      meta = Ledger.WriteMeta(
        principal: principal,
        action: "run.queue",
        reason: "#{trigger} (#{mode})",
        at: now
      )
      payload = Json.Object({
        "run_id": Json.String(run_id),
        "mode": Json.String(mode),
        "trigger": Json.String(trigger)
      })
      (_db2, res) = try Ledger.transact(
        db,
        meta,
        "queue run #{run_id} (#{mode}) with #{plan.selected.size} asset(s)",
        payload,
        map_ledger,
        fn(tx)
          var cur = try Table.put(tx, runs_table(), run_id, rec).map_error(map_table)
          cur = try Table.put(cur, counters_table(), "next_run_seq", seq + 1).map_error(map_table)
          cur = try Search.tx_upsert_doc(cur, search_fts_index(), None, run_fts_doc(rec)).map_error(
            map_search
          )
          var steps = []
          for (wi, wkeys) in plan.waves.enumerate
            for ak in wkeys
              fp = case plan.nodes.get(ak)
                Some(pn): pn.plan_fingerprint
                None: ""
              end
              ckey = case by_key.get(ak)
                Some(ad): ad.concurrency_key
                None: None
              end
              srec = StepRunRecord(
                key: step_key(run_id, wi, ak),
                run_id: run_id,
                asset_key: ak,
                wave_index: wi,
                partition_key: partition_opt,
                attempt: 0,
                status: "pending",
                exit_code: None,
                started_at: None,
                finished_at: None,
                duration_ms: 0,
                fingerprint: fp,
                physical_table: None,
                stdout_tail: [],
                stderr_tail: [],
                meta_json: "{}",
                concurrency_key: ckey
              )
              cur = try Table.put(cur, step_runs_table(), srec.key, srec).map_error(map_table)
              steps = steps.append(srec)
            end
          end
          Ok((cur, (rec, steps)))
        end
      )
      Ok(res)
    end
  )
end

## Atomically claims due `"pending"` steps in the earliest unfinished wave while enforcing
## `concurrency_key` locks and `max_parallel`.
fn claim_next_ready_steps(
  files: Files,
  path: Text,
  clock: Clock,
  max_parallel: Int
) : Result(List((RunRecord, StepRunRecord)), StoreError)
  return Ok([]) if not files.read_only.exists?(path)
  now = clock.now
  now_iso = now.to_text
  safe_max = if max_parallel <= 0: 4 else: max_parallel

  Ledger.locked(
    files,
    path,
    ledger_schema(),
    now,
    map_ledger,
    fn(db)
      st = Ledger.store(db)
      all_runs = (try Table.all(st, runs_table()).map_error(map_table)).map(fn(p) p.1 end)
      active_runs = all_runs.filter(fn(r) r.status == "queued" or r.status == "running" end)
        .sort_by(fn(r) r.seq end)
      return Ok([]) if active_runs.empty?

      all_steps = (try Table.all(st, step_runs_table()).map_error(map_table)).map(fn(p) p.1 end)
      running_steps = all_steps.filter(fn(s) s.status == "running" end)
      var locked_keys = Set.empty
      for rs in running_steps
        case rs.concurrency_key
          Some(ck): locked_keys = locked_keys.add(ck)
          None: Unit
        end
      end

      var remaining_slots = safe_max - running_steps.size
      if remaining_slots <= 0
        return Ok([])
      end

      var to_claim = []
      for run_rec in active_runs
        break if remaining_slots <= 0
        rsteps = all_steps.filter(fn(s) s.run_id == run_rec.id end).sort_by(
          fn(s) (s.wave_index, s.asset_key) end
        )
        pending = rsteps.filter(fn(s) s.status == "pending" end)
        continue if pending.empty?
        unfinished = rsteps.filter(fn(s) s.status == "pending" or s.status == "running" end)
        min_wave = case unfinished.first
          Some(u): u.wave_index
          None: 0
        end
        for ps in pending
          break if remaining_slots <= 0
          if ps.wave_index == min_wave
            ck_ok = case ps.concurrency_key
              Some(ck): not locked_keys.has?(ck)
              None: true
            end
            if ck_ok
              case ps.concurrency_key
                Some(ck): locked_keys = locked_keys.add(ck)
                None: Unit
              end
              to_claim = to_claim.append((run_rec, ps))
              remaining_slots -= 1
            end
          end
        end
      end

      return Ok([]) if to_claim.empty?

      meta = Ledger.WriteMeta(
        principal: "danaflow-worker",
        action: "step.claim",
        reason: "claim #{to_claim.size} ready wave step(s)",
        at: now
      )
      (_db2, out) = try Ledger.transact(
        db,
        meta,
        "claim #{to_claim.size} step(s)",
        Json.Object({"count": Json.int(to_claim.size)}),
        map_ledger,
        fn(tx)
          var cur = tx
          var inner_claims = []
          for (run_rec, ps) in to_claim
            upd_run = if run_rec.status == "queued"
              RunRecord(
                id: run_rec.id,
                seq: run_rec.seq,
                trigger: run_rec.trigger,
                env_name: run_rec.env_name,
                virtual_env: run_rec.virtual_env,
                mode: run_rec.mode,
                world_id: run_rec.world_id,
                status: "running",
                selected_assets: run_rec.selected_assets,
                partition_key: run_rec.partition_key,
                pid_epoch: run_rec.pid_epoch,
                started_at: run_rec.started_at,
                finished_at: None,
                duration_ms: run_rec.duration_ms,
                summary: "Executing wave steps"
              )
            else
              run_rec
            end
            upd_step = StepRunRecord(
              key: ps.key,
              run_id: ps.run_id,
              asset_key: ps.asset_key,
              wave_index: ps.wave_index,
              partition_key: ps.partition_key,
              attempt: ps.attempt + 1,
              status: "running",
              exit_code: None,
              started_at: Some(now_iso),
              finished_at: None,
              duration_ms: 0,
              fingerprint: ps.fingerprint,
              physical_table: ps.physical_table,
              stdout_tail: ps.stdout_tail,
              stderr_tail: ps.stderr_tail,
              meta_json: ps.meta_json,
              concurrency_key: ps.concurrency_key
            )
            cur = try Table.put(cur, runs_table(), upd_run.id, upd_run).map_error(map_table)
            cur = try Table.put(cur, step_runs_table(), upd_step.key, upd_step).map_error(map_table)
            inner_claims = inner_claims.append((upd_run, upd_step))
          end
          Ok((cur, inner_claims))
        end
      )
      Ok(out)
    end
  )
end

## Persists step execution outcome, observation metrics, check verdicts, partition status,
## asset freshness, and run completion/failure status.
fn complete_step_run(
  files: Files,
  path: Text,
  clock: Clock,
  step_key_id: Text,
  succeeded: Bool,
  exit_code: Int,
  duration_ms: Int,
  physical_table: Option(Text),
  stdout_tail: List(Text),
  stderr_tail: List(Text),
  meta_json: Text,
  row_count: Option(Int),
  null_rate_pct: Option(Int),
  quarantine_rows: Int,
  drift_psi_txt: Option(Text),
  artifacts: List(Text),
  blocking_alerts: List(Text),
  advisory_alerts: List(Text),
  checks: List(CheckRecord)
) : Result((RunRecord, StepRunRecord), StoreError)
  now = clock.now
  now_iso = now.to_text

  Ledger.locked(
    files,
    path,
    ledger_schema(),
    now,
    map_ledger,
    fn(db)
      st = Ledger.store(db)
      old_step = try (try Table.get(st, step_runs_table(), step_key_id).map_error(map_table)).or_fail(
        Schema.RecordNotFound(kind: "step", id: step_key_id)
      )
      old_run = try (try Table.get(st, runs_table(), old_step.run_id).map_error(map_table)).or_fail(
        Schema.RecordNotFound(kind: "run", id: old_step.run_id)
      )
      obs_seq = (try Table.get(st, counters_table(), "next_obs_seq").map_error(map_table)) or 1
      all_rsteps = (try Table.scan(
        st,
        step_runs_table(),
        Some("#{old_run.id}::"),
        Some("#{old_run.id}:;"),
        0
      ).map_error(map_table)).map(fn(p) p.1 end)

      step_status = if not succeeded
        "failed"
      else if old_run.mode == "stage"
        "staged"
      else
        "succeeded"
      end
      next_step = StepRunRecord(
        key: old_step.key,
        run_id: old_step.run_id,
        asset_key: old_step.asset_key,
        wave_index: old_step.wave_index,
        partition_key: old_step.partition_key,
        attempt: old_step.attempt,
        status: step_status,
        exit_code: Some(exit_code),
        started_at: old_step.started_at,
        finished_at: Some(now_iso),
        duration_ms: duration_ms,
        fingerprint: old_step.fingerprint,
        physical_table: physical_table,
        stdout_tail: stdout_tail,
        stderr_tail: stderr_tail,
        meta_json: meta_json,
        concurrency_key: old_step.concurrency_key
      )

      obs = ObservationRecord(
        key: obs_key(old_step.asset_key, obs_seq),
        seq: obs_seq,
        asset_key: old_step.asset_key,
        run_id: old_run.id,
        partition_key: old_step.partition_key,
        row_count: row_count,
        null_rate_pct: null_rate_pct,
        duration_ms: duration_ms,
        quarantine_rows: quarantine_rows,
        drift_psi_txt: drift_psi_txt,
        schema_hash: old_step.fingerprint,
        artifacts: artifacts,
        blocking_alerts: blocking_alerts,
        advisory_alerts: advisory_alerts,
        recorded_at: now_iso
      )

      meta = Ledger.WriteMeta(
        principal: "danaflow-worker",
        action: if succeeded: "step.complete" else: "step.fail",
        reason: "step #{old_step.asset_key} (#{step_status})",
        at: now
      )
      payload = Json.Object({
        "run_id": Json.String(old_run.id),
        "asset_key": Json.String(old_step.asset_key),
        "status": Json.String(step_status)
      })
      (_db2, res) = try Ledger.transact(
        db,
        meta,
        "#{old_step.asset_key} -> #{step_status} (exit #{exit_code})",
        payload,
        map_ledger,
        fn(tx)
          var cur = try Table.put(tx, step_runs_table(), next_step.key, next_step).map_error(map_table)
          cur = try Table.put(cur, observations_table(), obs.key, obs).map_error(map_table)
          cur = try Table.put(cur, counters_table(), "next_obs_seq", obs_seq + 1).map_error(
            map_table
          )
          cur = try Search.tx_upsert_doc(cur, search_fts_index(), None, step_fts_doc(next_step))
            .map_error(map_search)

          for chk in checks
            cur = try Table.put(cur, check_results_table(), chk.key, chk).map_error(map_table)
          end

          case old_step.partition_key
            Some(pv):
              pkey = partition_key(old_step.asset_key, pv)
              prec = PartitionStateRecord(
                key: pkey,
                asset_key: old_step.asset_key,
                partition_key: pv,
                status: step_status,
                last_run_id: old_run.id,
                fingerprint: old_step.fingerprint,
                row_count: row_count,
                updated_at: now_iso
              )
              cur = try Table.put(cur, partitions_table(), pkey, prec).map_error(map_table)
            None: Unit
          end

          # Update AssetRecord freshness & last_run_id
          case Table.tx_get(cur, assets_table(), old_step.asset_key)
            Ok(Some(old_a)):
              next_stale = if not succeeded
                "check_failed"
              else if old_run.mode == "live"
                "fresh"
              else
                old_a.staleness
              end
              next_mat_at = if succeeded and old_run.mode == "live": Some(now_iso) else: old_a.last_materialized_at
              next_a = AssetRecord(
                key: old_a.key,
                group: old_a.group,
                description: old_a.description,
                owner: old_a.owner,
                kind_tag: old_a.kind_tag,
                source_path: old_a.source_path,
                deps: old_a.deps,
                partitions: old_a.partitions,
                schedule: old_a.schedule,
                materialization: old_a.materialization,
                target_table: old_a.target_table,
                code_hash: old_a.code_hash,
                plan_fingerprint: old_a.plan_fingerprint,
                fp8: old_a.fp8,
                staleness: next_stale,
                staleness_reason: if succeeded: "materialized in #{old_run.id}" else: "failed in #{old_run.id}",
                policy_ok: old_a.policy_ok,
                diagnostics: old_a.diagnostics,
                columns_json: old_a.columns_json,
                privacy_tags: old_a.privacy_tags,
                k_anonymity_cleared: old_a.k_anonymity_cleared,
                pushdown_summary: old_a.pushdown_summary,
                explain_text: old_a.explain_text,
                last_run_id: Some(old_run.id),
                last_materialized_at: next_mat_at,
                updated_at: now_iso
              )
              cur = try Table.put(cur, assets_table(), next_a.key, next_a).map_error(map_table)
              cur = try Search.tx_upsert_doc(cur, search_fts_index(), None, asset_fts_doc(next_a))
                .map_error(map_search)
            Ok(None) | Error(_): Unit
          end

          # Mark downstream pending steps skipped if this step failed, or check run completion
          var remaining_active = 0
          var failed_count = if not succeeded: 1 else: 0
          var total_dur = duration_ms
          for s in all_rsteps
            continue if s.key == next_step.key
            total_dur += s.duration_ms
            if not succeeded and s.status == "pending" and s.wave_index > next_step.wave_index
              skipped = StepRunRecord(
                key: s.key,
                run_id: s.run_id,
                asset_key: s.asset_key,
                wave_index: s.wave_index,
                partition_key: s.partition_key,
                attempt: s.attempt,
                status: "skipped",
                exit_code: None,
                started_at: None,
                finished_at: Some(now_iso),
                duration_ms: 0,
                fingerprint: s.fingerprint,
                physical_table: None,
                stdout_tail: [],
                stderr_tail: ["Skipped due to upstream failure in '#{old_step.asset_key}'"],
                meta_json: "{}",
                concurrency_key: s.concurrency_key
              )
              cur = try Table.put(cur, step_runs_table(), skipped.key, skipped).map_error(map_table)
            else if s.status == "pending" or s.status == "running"
              remaining_active += 1
            else if s.status == "failed"
              failed_count += 1
            end
          end

          final_run = if remaining_active == 0 or not succeeded
            r_status = if failed_count > 0
              "failed"
            else if old_run.mode == "stage"
              "staged"
            else
              "succeeded"
            end
            RunRecord(
              id: old_run.id,
              seq: old_run.seq,
              trigger: old_run.trigger,
              env_name: old_run.env_name,
              virtual_env: old_run.virtual_env,
              mode: old_run.mode,
              world_id: old_run.world_id,
              status: r_status,
              selected_assets: old_run.selected_assets,
              partition_key: old_run.partition_key,
              pid_epoch: old_run.pid_epoch,
              started_at: old_run.started_at,
              finished_at: Some(now_iso),
              duration_ms: total_dur,
              summary: "Completed with status=#{r_status} (#{all_rsteps.size} step(s))"
            )
          else
            RunRecord(
              id: old_run.id,
              seq: old_run.seq,
              trigger: old_run.trigger,
              env_name: old_run.env_name,
              virtual_env: old_run.virtual_env,
              mode: old_run.mode,
              world_id: old_run.world_id,
              status: "running",
              selected_assets: old_run.selected_assets,
              partition_key: old_run.partition_key,
              pid_epoch: old_run.pid_epoch,
              started_at: old_run.started_at,
              finished_at: None,
              duration_ms: total_dur,
              summary: "Finished #{old_step.asset_key}; #{remaining_active} step(s) remaining"
            )
          end
          cur = try Table.put(cur, runs_table(), final_run.id, final_run).map_error(map_table)
          cur = try Search.tx_upsert_doc(cur, search_fts_index(), None, run_fts_doc(final_run))
            .map_error(map_search)
          Ok((cur, (final_run, next_step)))
        end
      )
      Ok(res)
    end
  )
end

## Cancels a queued or running pipeline run cleanly.
fn cancel_run(
  files: Files,
  path: Text,
  clock: Clock,
  run_id: Text,
  principal: Text
) : Result(RunRecord, StoreError)
  now = clock.now
  now_iso = now.to_text
  Ledger.locked(
    files,
    path,
    ledger_schema(),
    now,
    map_ledger,
    fn(db)
      old_run = try (try Table.get(Ledger.store(db), runs_table(), run_id).map_error(map_table))
        .or_fail(Schema.RecordNotFound(kind: "run", id: run_id))
      next_r = RunRecord(
        id: old_run.id,
        seq: old_run.seq,
        trigger: old_run.trigger,
        env_name: old_run.env_name,
        virtual_env: old_run.virtual_env,
        mode: old_run.mode,
        world_id: old_run.world_id,
        status: "interrupted",
        selected_assets: old_run.selected_assets,
        partition_key: old_run.partition_key,
        pid_epoch: old_run.pid_epoch,
        started_at: old_run.started_at,
        finished_at: Some(now_iso),
        duration_ms: old_run.duration_ms,
        summary: "Cancelled by #{principal}"
      )
      meta = Ledger.WriteMeta(principal: principal, action: "run.cancel", reason: "user cancel", at: now)
      (_db2, out) = try Ledger.transact(
        db,
        meta,
        "cancel run #{run_id}",
        Json.Object({"run_id": Json.String(run_id)}),
        map_ledger,
        fn(tx)
          tx1 = try Table.put(tx, runs_table(), run_id, next_r).map_error(map_table)
          Ok((tx1, next_r))
        end
      )
      Ok(out)
    end
  )
end

## Render crash-recovery hook: marks active runs from dead container/process epochs as `interrupted`.
fn reconcile_orphaned_runs(
  files: Files,
  path: Text,
  clock: Clock,
  current_pid_epoch: Text
) : Result(List(RunRecord), StoreError)
  return Ok([]) if not files.read_only.exists?(path)
  now = clock.now
  now_iso = now.to_text
  Ledger.locked(
    files,
    path,
    ledger_schema(),
    now,
    map_ledger,
    fn(db)
      st = Ledger.store(db)
      all_runs = (try Table.all(st, runs_table()).map_error(map_table)).map(fn(p) p.1 end)
      orphans = all_runs.filter(
        fn(r) (r.status == "running" or r.status == "queued") and r.pid_epoch != current_pid_epoch end
      )
      return Ok([]) if orphans.empty?
      all_steps = (try Table.all(st, step_runs_table()).map_error(map_table)).map(fn(p) p.1 end)

      meta = Ledger.WriteMeta(
        principal: "danaflow-recovery",
        action: "run.reconcile",
        reason: "process restarted (#{current_pid_epoch})",
        at: now
      )
      (_db2, updated) = try Ledger.transact(
        db,
        meta,
        "reconcile #{orphans.size} orphaned run(s) from prior epoch",
        Json.Object({"epoch": Json.String(current_pid_epoch), "count": Json.int(orphans.size)}),
        map_ledger,
        fn(tx)
          var cur = tx
          var out = []
          for r in orphans
            nr = RunRecord(
              id: r.id,
              seq: r.seq,
              trigger: r.trigger,
              env_name: r.env_name,
              virtual_env: r.virtual_env,
              mode: r.mode,
              world_id: r.world_id,
              status: "interrupted",
              selected_assets: r.selected_assets,
              partition_key: r.partition_key,
              pid_epoch: r.pid_epoch,
              started_at: r.started_at,
              finished_at: Some(now_iso),
              duration_ms: r.duration_ms,
              summary: "Interrupted by restart; resume from incomplete wave"
            )
            cur = try Table.put(cur, runs_table(), nr.id, nr).map_error(map_table)
            for s in all_steps
              if s.run_id == r.id and s.status == "running"
                ns = StepRunRecord(
                  key: s.key,
                  run_id: s.run_id,
                  asset_key: s.asset_key,
                  wave_index: s.wave_index,
                  partition_key: s.partition_key,
                  attempt: s.attempt,
                  status: "failed",
                  exit_code: Some(143),
                  started_at: s.started_at,
                  finished_at: Some(now_iso),
                  duration_ms: s.duration_ms,
                  fingerprint: s.fingerprint,
                  physical_table: s.physical_table,
                  stdout_tail: s.stdout_tail,
                  stderr_tail: s.stderr_tail.append("Interrupted by SIGTERM / container restart"),
                  meta_json: s.meta_json,
                  concurrency_key: s.concurrency_key
                )
                cur = try Table.put(cur, step_runs_table(), ns.key, ns).map_error(map_table)
              end
            end
            out = out.append(nr)
          end
          Ok((cur, out))
        end
      )
      Ok(updated)
    end
  )
end

## Forks a new `Modb.World` branch for a speculative Stage Preview run.
fn fork_stage_world(
  files: Files,
  path: Text,
  clock: Clock,
  rng: SecureRandom,
  label: Text,
  env_name: Text,
  run_id: Text,
  principal: Text
) : Result(StageWorldMeta, StoreError)
  now = clock.now
  expires = now + 7.days
  suffix = rng.bytes(4).to_hex

  Ledger.locked(
    files,
    path,
    ledger_schema(),
    now,
    map_ledger,
    fn(db)
      seq = (try Table.get(Ledger.store(db), counters_table(), "next_world_seq").map_error(map_table)) or
        1
      wid = "w_stage_#{seq}_#{suffix}"
      gid = "g_#{wid}"
      gmeta = Ledger.WriteMeta(
        principal: principal,
        action: "world.fork",
        reason: "issue stage grant for #{wid}",
        at: now
      )
      (db1, _g) = try Grants.issue_root(
        db,
        gmeta,
        Grants.GrantSpec(
          id: gid,
          principal: principal,
          allowed_actions: ["stage.record_diff", "stage.propose_promotion", "stage.apply_promotion"],
          max_calls: 200,
          expires_at: expires
        )
      ).map_error(map_grant)

      clean_label = if label.trim.empty?: "Stage Preview #{seq}" else: label.trim
      wm = StageWorldMeta(
        world_id: wid,
        label: clean_label,
        env_name: env_name,
        run_id: run_id,
        status: "open",
        proposal_summary: None,
        diff_json: "[]",
        bindings_json: "[]",
        created_by: principal,
        created_at: now.to_text
      )
      meta = Ledger.WriteMeta(principal: principal, action: "world.open", reason: clean_label, at: now)
      (db2, out) = try Ledger.transact(
        db1,
        meta,
        "fork stage world #{wid} (#{clean_label})",
        Json.Object({"world_id": Json.String(wid), "env": Json.String(env_name)}),
        map_ledger,
        fn(tx)
          tx1 = try Table.put(tx, worlds_meta_table(), wid, wm).map_error(map_table)
          tx2 = try Table.put(tx1, counters_table(), "next_world_seq", seq + 1).map_error(map_table)
          Ok((tx2, wm))
        end
      )
      (_db3, _w) = try World.open_world(db2, wid, gid, now, expires).map_error(map_world)
      Ok(out)
    end
  )
end

## Records Before/After Data Diffs and candidate bindings inside `world_id`.
fn stage_record_diff(
  files: Files,
  path: Text,
  clock: Clock,
  world_id: Text,
  label: Text,
  diff_json: Text,
  bindings_json: Text
) : Result(Json, StoreError)
  args = WorldStageDiffArgs(
    world_id: world_id,
    diff_json: diff_json,
    bindings_json: bindings_json,
    label: label
  )
  World.world_call_locked(
    files,
    path,
    ledger_schema(),
    world_catalog(),
    world_id,
    "stage.record_diff",
    args.to_json,
    "record stage diff",
    clock.now
  ).map_error(map_world)
end

## Attaches an AI remediation or promotion summary to `world_id` for 1-click human approval.
fn stage_propose_promotion(
  files: Files,
  path: Text,
  clock: Clock,
  world_id: Text,
  proposal_summary: Text
) : Result(Json, StoreError)
  args = WorldProposeArgs(world_id: world_id, proposal_summary: proposal_summary)
  World.world_call_locked(
    files,
    path,
    ledger_schema(),
    world_catalog(),
    world_id,
    "stage.propose_promotion",
    args.to_json,
    "propose promotion",
    clock.now
  ).map_error(map_world)
end

## Atomically promotes `world_id` bindings into `target_env` (`prod`) and lands the Speculative World.
fn land_and_promote_world(
  files: Files,
  path: Text,
  clock: Clock,
  world_id: Text,
  target_env: Text,
  bindings_json: Text,
  principal: Text
) : Result((VirtualEnvSnapshot, World.LandResult), StoreError)
  now = clock.now
  existing_envs = try list_virtual_envs(files.read_only, path)
  var max_v = 0
  for e in existing_envs
    if e.env_name == target_env and e.version > max_v
      max_v = e.version
    end
  end
  next_ver = max_v + 1

  pargs = WorldPromoteArgs(
    world_id: world_id,
    target_env: target_env,
    version: next_ver,
    bindings_json: bindings_json,
    created_by: principal,
    now_iso: now.to_text
  )
  _staged = try World.world_call_locked(
    files,
    path,
    ledger_schema(),
    world_catalog(),
    world_id,
    "stage.apply_promotion",
    pargs.to_json,
    "apply virtual env v#{next_ver} promotion",
    now
  ).map_error(map_world)

  lres = try World.land_world_locked(
    files,
    path,
    ledger_schema(),
    world_catalog(),
    world_id,
    "promote #{world_id} -> #{target_env} v#{next_ver}",
    now
  ).map_error(map_world)

  snap_opt = try get_active_virtual_env(files.read_only, path, target_env)
  snap = try snap_opt.or_fail(Schema.RecordNotFound(kind: "virtual_env", id: target_env))
  Ok((snap, lres))
end

## Drops an unlanded Speculative Stage World cleanly without modifying `prod`.
fn drop_stage_world(
  files: Files,
  path: Text,
  clock: Clock,
  world_id: Text,
  principal: Text
) : Result(StageWorldMeta, StoreError)
  now = clock.now
  old_wm = try (try get_world_meta(files.read_only, path, world_id)).or_fail(
    Schema.RecordNotFound(kind: "world", id: world_id)
  )
  _dropped = try World.drop_world_locked(files, path, ledger_schema(), world_id, now).map_error(
    map_world
  )
  dropped_wm = StageWorldMeta(
    world_id: old_wm.world_id,
    label: old_wm.label,
    env_name: old_wm.env_name,
    run_id: old_wm.run_id,
    status: "dropped",
    proposal_summary: old_wm.proposal_summary,
    diff_json: old_wm.diff_json,
    bindings_json: old_wm.bindings_json,
    created_by: old_wm.created_by,
    created_at: old_wm.created_at
  )
  Ledger.locked(
    files,
    path,
    ledger_schema(),
    now,
    map_ledger,
    fn(db)
      meta = Ledger.WriteMeta(principal: principal, action: "world.drop", reason: "drop stage world", at: now)
      (_db2, out) = try Ledger.transact(
        db,
        meta,
        "drop stage world #{world_id}",
        Json.Object({"world_id": Json.String(world_id)}),
        map_ledger,
        fn(tx)
          tx1 = try Table.put(tx, worlds_meta_table(), world_id, dropped_wm).map_error(map_table)
          Ok((tx1, dropped_wm))
        end
      )
      Ok(out)
    end
  )
end

## Records a new active Virtual Environment binding snapshot directly (e.g. live materialization).
fn record_virtual_env_snapshot(
  files: Files,
  path: Text,
  clock: Clock,
  env_name: Text,
  bindings: List(EnvBinding),
  promoted_from: Option(Text),
  principal: Text
) : Result(VirtualEnvSnapshot, StoreError)
  now = clock.now
  now_iso = now.to_text
  Ledger.locked(
    files,
    path,
    ledger_schema(),
    now,
    map_ledger,
    fn(db)
      st = Ledger.store(db)
      prev_snaps = (try Table.scan(
        st,
        virtual_envs_table(),
        Some("#{env_name}::"),
        Some("#{env_name}:;"),
        0
      ).map_error(map_table)).map(fn(p) p.1 end)
      var max_v = 0
      var merged = {}
      for ps in prev_snaps
        if ps.version > max_v
          max_v = ps.version
        end
        if ps.active
          if Json.decode[List(EnvBinding)](ps.bindings_json.bytes) is Ok(old_list)
            for ob in old_list
              merged = merged.set(ob.asset_key, ob)
            end
          end
        end
      end
      for nb in bindings
        merged = merged.set(nb.asset_key, nb)
      end
      next_ver = max_v + 1
      snap = VirtualEnvSnapshot(
        key: venv_key(env_name, next_ver),
        env_name: env_name,
        version: next_ver,
        bindings_json: merged.values.sort_by(fn(b) b.asset_key end).to_json.to_text,
        world_id: None,
        promoted_from: promoted_from,
        active: true,
        created_by: principal,
        created_at: now_iso
      )
      meta = Ledger.WriteMeta(
        principal: principal,
        action: "venv.snapshot",
        reason: "#{env_name} v#{next_ver}",
        at: now
      )
      (_db2, out) = try Ledger.transact(
        db,
        meta,
        "record virtual env #{env_name} v#{next_ver}",
        Json.Object({"env": Json.String(env_name), "version": Json.int(next_ver)}),
        map_ledger,
        fn(tx)
          var cur = tx
          for ps in prev_snaps
            if ps.active
              deact = VirtualEnvSnapshot(
                key: ps.key,
                env_name: ps.env_name,
                version: ps.version,
                bindings_json: ps.bindings_json,
                world_id: ps.world_id,
                promoted_from: ps.promoted_from,
                active: false,
                created_by: ps.created_by,
                created_at: ps.created_at
              )
              cur = try Table.put(cur, virtual_envs_table(), deact.key, deact).map_error(map_table)
            end
          end
          cur = try Table.put(cur, virtual_envs_table(), snap.key, snap).map_error(map_table)
          Ok((cur, snap))
        end
      )
      Ok(out)
    end
  )
end

## Switches active pointer for `env_name` back to historical `version` (1-click Rollback).
fn rollback_virtual_env(
  files: Files,
  path: Text,
  clock: Clock,
  env_name: Text,
  target_version: Int,
  principal: Text
) : Result(VirtualEnvSnapshot, StoreError)
  now = clock.now
  snaps = (try list_virtual_envs(files.read_only, path)).filter(fn(v) v.env_name == env_name end)
  chosen = try (snaps.find(fn(v) v.version == target_version end)).or_fail(
    Schema.RecordNotFound(kind: "virtual_env_version", id: "#{env_name}:v#{target_version}")
  )
  bindings = case Json.decode[List(EnvBinding)](chosen.bindings_json.bytes)
    Ok(bs): bs
    Error(_): []
  end
  # Replace bindings completely with chosen snapshot (create new monotonic rollback version)
  now_iso = now.to_text
  var max_v = 0
  for s in snaps
    if s.version > max_v
      max_v = s.version
    end
  end
  next_v = max_v + 1
  rb_snap = VirtualEnvSnapshot(
    key: venv_key(env_name, next_v),
    env_name: env_name,
    version: next_v,
    bindings_json: bindings.to_json.to_text,
    world_id: chosen.world_id,
    promoted_from: Some("rollback:v#{target_version}"),
    active: true,
    created_by: principal,
    created_at: now_iso
  )

  Ledger.locked(
    files,
    path,
    ledger_schema(),
    now,
    map_ledger,
    fn(db)
      meta = Ledger.WriteMeta(
        principal: principal,
        action: "venv.rollback",
        reason: "rollback #{env_name} to v#{target_version}",
        at: now
      )
      (_db2, out) = try Ledger.transact(
        db,
        meta,
        "rollback #{env_name} to v#{target_version} (new v#{next_v})",
        Json.Object({"env": Json.String(env_name), "target_version": Json.int(target_version)}),
        map_ledger,
        fn(tx)
          var cur = tx
          for ps in snaps
            if ps.active
              deact = VirtualEnvSnapshot(
                key: ps.key,
                env_name: ps.env_name,
                version: ps.version,
                bindings_json: ps.bindings_json,
                world_id: ps.world_id,
                promoted_from: ps.promoted_from,
                active: false,
                created_by: ps.created_by,
                created_at: ps.created_at
              )
              cur = try Table.put(cur, virtual_envs_table(), deact.key, deact).map_error(map_table)
            end
          end
          cur = try Table.put(cur, virtual_envs_table(), rb_snap.key, rb_snap).map_error(map_table)
          Ok((cur, rb_snap))
        end
      )
      Ok(out)
    end
  )
end

## Enables or pauses a cron schedule or sensor.
fn toggle_schedule(
  files: Files,
  path: Text,
  clock: Clock,
  sched_key: Text,
  enabled: Bool,
  principal: Text
) : Result(ScheduleRuntimeRecord, StoreError)
  now = clock.now
  Ledger.locked(
    files,
    path,
    ledger_schema(),
    now,
    map_ledger,
    fn(db)
      old = try (try Table.get(Ledger.store(db), schedules_table(), sched_key).map_error(map_table))
        .or_fail(Schema.RecordNotFound(kind: "schedule", id: sched_key))
      next_s = ScheduleRuntimeRecord(
        key: old.key,
        kind: old.kind,
        name: old.name,
        enabled: enabled,
        expr_or_kind: old.expr_or_kind,
        target_assets: old.target_assets,
        last_fired_at: old.last_fired_at,
        next_fire_at: old.next_fire_at,
        watermark: old.watermark,
        last_status: if enabled: "active" else: "paused"
      )
      meta = Ledger.WriteMeta(
        principal: principal,
        action: "schedule.toggle",
        reason: "#{sched_key} -> #{enabled}",
        at: now
      )
      (_db2, out) = try Ledger.transact(
        db,
        meta,
        "toggle schedule #{sched_key} enabled=#{enabled}",
        Json.Object({"schedule": Json.String(sched_key), "enabled": Json.Boolean(enabled)}),
        map_ledger,
        fn(tx)
          tx1 = try Table.put(tx, schedules_table(), next_s.key, next_s).map_error(map_table)
          Ok((tx1, next_s))
        end
      )
      Ok(out)
    end
  )
end

## Updates `last_fired_at`, `next_fire_at`, and `watermark` when a cron/sensor fires.
fn mark_schedule_fired(
  files: Files,
  path: Text,
  clock: Clock,
  sched_key: Text,
  next_fire_at: Option(Text),
  watermark: Option(Text),
  status: Text
) : Result(ScheduleRuntimeRecord, StoreError)
  now = clock.now
  Ledger.locked(
    files,
    path,
    ledger_schema(),
    now,
    map_ledger,
    fn(db)
      old = try (try Table.get(Ledger.store(db), schedules_table(), sched_key).map_error(map_table))
        .or_fail(Schema.RecordNotFound(kind: "schedule", id: sched_key))
      next_s = ScheduleRuntimeRecord(
        key: old.key,
        kind: old.kind,
        name: old.name,
        enabled: old.enabled,
        expr_or_kind: old.expr_or_kind,
        target_assets: old.target_assets,
        last_fired_at: Some(now.to_text),
        next_fire_at: next_fire_at,
        watermark: case watermark
          Some(w): Some(w)
          None: old.watermark
        end,
        last_status: status
      )
      meta = Ledger.WriteMeta(
        principal: "danaflow-scheduler",
        action: "schedule.fire",
        reason: sched_key,
        at: now
      )
      (_db2, out) = try Ledger.transact(
        db,
        meta,
        "fired #{sched_key}",
        Json.Object({"schedule": Json.String(sched_key)}),
        map_ledger,
        fn(tx)
          tx1 = try Table.put(tx, schedules_table(), next_s.key, next_s).map_error(map_table)
          Ok((tx1, next_s))
        end
      )
      Ok(out)
    end
  )
end

## Records an outbound Slack/webhook alert delivery receipt.
fn record_alert(
  files: Files,
  path: Text,
  clock: Clock,
  run_id: Text,
  asset_key: Text,
  severity: Text,
  target: Text,
  status_code: Int,
  ok: Bool,
  summary: Text
) : Result(AlertReceipt, StoreError)
  now = clock.now
  Ledger.locked(
    files,
    path,
    ledger_schema(),
    now,
    map_ledger,
    fn(db)
      seq = (try Table.get(Ledger.store(db), counters_table(), "next_alert_seq").map_error(map_table)) or
        1
      rec = AlertReceipt(
        id: "alt_#{pad_seq6(seq)}",
        run_id: run_id,
        asset_key: asset_key,
        severity: severity,
        target: target,
        status_code: status_code,
        ok: ok,
        summary: summary,
        sent_at: now.to_text
      )
      meta = Ledger.WriteMeta(principal: "danaflow-alerts", action: "alert.send", reason: severity, at: now)
      (_db2, out) = try Ledger.transact(
        db,
        meta,
        "alert #{rec.id}: #{summary}",
        Json.Object({"alert_id": Json.String(rec.id), "ok": Json.Boolean(ok)}),
        map_ledger,
        fn(tx)
          tx1 = try Table.put(tx, alerts_table(), rec.id, rec).map_error(map_table)
          tx2 = try Table.put(tx1, counters_table(), "next_alert_seq", seq + 1).map_error(map_table)
          Ok((tx2, rec))
        end
      )
      Ok(out)
    end
  )
end

## Ensures an admin account exists in MoDB (used when Render/auth mode boots).
fn ensure_admin_user(
  files: Files,
  path: Text,
  clock: Clock,
  email: Text,
  display_name: Text,
  password_hash: Text
) : Result(AdminUserRecord, StoreError)
  clean_email = email.trim.ascii_lowercase
  existing_opt = try find_user_by_email(files.read_only, path, clean_email)
  case existing_opt
    Some(existing): return Ok(existing)
    None: Unit
  end
  now = clock.now
  rec = AdminUserRecord(
    id: "usr_admin",
    email: clean_email,
    display_name: display_name,
    role: "admin",
    password_hash: password_hash,
    created_at: now.to_text
  )
  Ledger.locked(
    files,
    path,
    ledger_schema(),
    now,
    map_ledger,
    fn(db)
      meta = Ledger.WriteMeta(principal: clean_email, action: "user.seed", reason: "ensure admin user", at: now)
      (_db2, out) = try Ledger.transact(
        db,
        meta,
        "seed admin account #{clean_email}",
        Json.Object({"email": Json.String(clean_email)}),
        map_ledger,
        fn(tx)
          tx1 = try Table.put(tx, users_table(), rec.id, rec).map_error(map_table)
          Ok((tx1, rec))
        end
      )
      Ok(out)
    end
  )
end

## Lists saved governed BI dashboard cards newest first (`ReadFiles`-only).
fn list_dashboards(rf: ReadFiles, path: Text) : Result(List(DashboardCardRecord), StoreError)
  return Ok([]) if not rf.exists?(path)
  rows = try Ledger.read_locked(
    rf,
    path,
    ledger_schema(),
    map_ledger,
    fn(db)
      pairs = try Table.all(Ledger.store(db), dashboards_table()).map_error(map_table)
      Ok(pairs.map(fn(p) p.1 end))
    end
  )
  Ok(rows.sort_by_desc(fn(d) d.created_at end))
end

## Persists a governed BI dashboard card into MoDB with audit provenance.
fn save_dashboard_card(
  files: Files,
  path: Text,
  clock: Clock,
  rng: SecureRandom,
  title: Text,
  metric_key: Text,
  dimensions: List(Text),
  filters_json: Text,
  chart_type: Text,
  limit: Int,
  principal: Text
) : Result(DashboardCardRecord, StoreError)
  clean_title = title.trim
  clean_metric = metric_key.trim
  return Error(Schema.StoreBadInput(reason: "dashboard title is required")) if clean_title.empty?
  return Error(Schema.StoreBadInput(reason: "metric_key is required")) if clean_metric.empty?
  clean_chart = if ["bar", "line", "kpi", "table"].contains?(chart_type.trim.ascii_lowercase)
    chart_type.trim.ascii_lowercase
  else
    "bar"
  end
  safe_lim = if limit <= 0
    100
  else if limit > 500
    500
  else
    limit
  end
  filters_txt = if filters_json.trim.empty?: "[]" else: filters_json.trim
  now = clock.now
  suffix = rng.bytes(3).to_hex

  Ledger.locked(
    files,
    path,
    ledger_schema(),
    now,
    map_ledger,
    fn(db)
      seq = (try Table.get(Ledger.store(db), counters_table(), "next_dash_seq").map_error(map_table)) or
        1
      rec = DashboardCardRecord(
        id: "dash_#{pad_seq6(seq)}_#{suffix}",
        title: clean_title,
        metric_key: clean_metric,
        dimensions: dimensions.map(fn(d) d.trim end).filter(fn(d) not d.empty? end).unique,
        filters_json: filters_txt,
        chart_type: clean_chart,
        limit: safe_lim,
        created_by: principal,
        created_at: now.to_text
      )
      meta = Ledger.WriteMeta(
        principal: principal,
        action: "dashboard.save",
        reason: "save dashboard card '#{clean_title}' (#{clean_metric})",
        at: now
      )
      (_db2, out) = try Ledger.transact(
        db,
        meta,
        "save dashboard '#{clean_title}' for metric '#{clean_metric}'",
        Json.Object({"id": Json.String(rec.id), "metric_key": Json.String(clean_metric)}),
        map_ledger,
        fn(tx)
          t1 = try Table.put(tx, dashboards_table(), rec.id, rec).map_error(map_table)
          t2 = try Table.put(t1, counters_table(), "next_dash_seq", seq + 1).map_error(map_table)
          Ok((t2, rec))
        end
      )
      Ok(out)
    end
  )
end

## Deletes a saved governed BI dashboard card by ID.
fn delete_dashboard_card(
  files: Files,
  path: Text,
  clock: Clock,
  id: Text,
  principal: Text
) : Result(Bool, StoreError)
  return Ok(false) if not files.read_only.exists?(path)
  clean_id = id.trim
  now = clock.now
  Ledger.locked(
    files,
    path,
    ledger_schema(),
    now,
    map_ledger,
    fn(db)
      existing = try Table.get(Ledger.store(db), dashboards_table(), clean_id).map_error(map_table)
      case existing
        None: return Ok(false)
        Some(rec):
          meta = Ledger.WriteMeta(
            principal: principal,
            action: "dashboard.delete",
            reason: "delete dashboard '#{rec.title}'",
            at: now
          )
          (_db2, deleted) = try Ledger.transact(
            db,
            meta,
            "delete dashboard '#{rec.id}'",
            Json.Object({"id": Json.String(rec.id)}),
            map_ledger,
            fn(tx)
              t1 = try Table.delete(tx, dashboards_table(), clean_id).map_error(map_table)
              Ok((t1, true))
            end
          )
          Ok(deleted)
      end
    end
  )
end

## Lists all persisted source watermark & drift state records sorted by source_key (`ReadFiles`-only).
fn list_source_states(rf: ReadFiles, path: Text) : Result(List(SourceStateRecord), StoreError)
  return Ok([]) if not rf.exists?(path)
  rows = try Ledger.read_locked(
    rf,
    path,
    ledger_schema(),
    map_ledger,
    fn(db)
      pairs = try Table.all(Ledger.store(db), sources_table()).map_error(map_table)
      Ok(pairs.map(fn(p) p.1 end))
    end
  )
  Ok(rows.sort_by(fn(s) s.source_key end))
end

## Fetches persisted ingestion state for one `[source.*]` key (`ReadFiles`-only).
fn get_source_state(rf: ReadFiles, path: Text, key: Text) : Result(Option(SourceStateRecord), StoreError)
  return Ok(None) if not rf.exists?(path)
  clean_k = key.trim
  Ledger.read_locked(
    rf,
    path,
    ledger_schema(),
    map_ledger,
    fn(db)
      Table.get(Ledger.store(db), sources_table(), clean_k).map_error(map_table)
    end
  )
end

## Persists ingestion watermark, evolved schema, drift events, and quarantine stats into MoDB.
fn record_source_sync(
  files: Files,
  path: Text,
  clock: Clock,
  source_key: Text,
  connector: Text,
  target_relation: Text,
  quarantine_relation: Text,
  watermark_opt: Option(Text),
  schema_json: Text,
  drift_events_json: Text,
  rows_loaded: Int,
  quarantine_rows: Int,
  ok?: Bool,
  err_opt: Option(Text),
  run_id_opt: Option(Text),
  principal: Text
) : Result(SourceStateRecord, StoreError)
  clean_k = source_key.trim
  return Error(Schema.StoreBadInput(reason: "source_key is required")) if clean_k.empty?
  now = clock.now
  now_txt = now.to_text

  Ledger.locked(
    files,
    path,
    ledger_schema(),
    now,
    map_ledger,
    fn(db)
      prev_opt = try Table.get(Ledger.store(db), sources_table(), clean_k).map_error(map_table)
      prev_total = case prev_opt
        Some(p): p.total_quarantine_rows
        None: 0
      end
      next_wm = if ok?
        case watermark_opt
          Some(w) if not w.trim.empty?: Some(w.trim)
          Some(_) | None:
            case prev_opt
              Some(p): p.watermark
              None: None
            end
        end
      else
        case prev_opt
          Some(p): p.watermark
          None: None
        end
      end
      next_schema = if schema_json.trim.empty? or schema_json.trim == "{}"
        case prev_opt
          Some(p): if p.schema_json.trim.empty?: "{}" else: p.schema_json
          None: "{}"
        end
      else
        schema_json.trim
      end
      next_drift = if drift_events_json.trim.empty?: "[]" else: drift_events_json.trim
      last_ok_at = if ok?
        Some(now_txt)
      else
        case prev_opt
          Some(p): p.last_synced_at
          None: None
        end
      end
      rec = SourceStateRecord(
        source_key: clean_k,
        connector: connector,
        target_relation: target_relation,
        quarantine_relation: quarantine_relation,
        watermark: next_wm,
        schema_json: next_schema,
        last_drift_events_json: next_drift,
        last_rows_loaded: rows_loaded,
        last_quarantine_rows: quarantine_rows,
        total_quarantine_rows: prev_total + (if quarantine_rows > 0: quarantine_rows else: 0),
        last_sync_status: if ok?: "succeeded" else: "failed",
        last_error: err_opt,
        last_run_id: run_id_opt,
        last_synced_at: last_ok_at,
        updated_at: now_txt
      )
      meta = Ledger.WriteMeta(
        principal: principal,
        action: "source.sync",
        reason: "source '#{clean_k}' sync (#{rec.last_sync_status})",
        at: now
      )
      (_db2, out) = try Ledger.transact(
        db,
        meta,
        "source.sync #{clean_k}: loaded=#{rows_loaded}, quarantined=#{quarantine_rows}",
        Json.Object({
          "source_key": Json.String(clean_k),
          "status": Json.String(rec.last_sync_status),
          "rows_loaded": Json.int(rows_loaded),
          "quarantine_rows": Json.int(quarantine_rows)
        }),
        map_ledger,
        fn(tx)
          t1 = try Table.put(tx, sources_table(), clean_k, rec).map_error(map_table)
          Ok((t1, rec))
        end
      )
      Ok(out)
    end
  )
end

## Clears a source's stored incremental watermark so the next sync re-fetches cleanly.
fn reset_source_watermark(
  files: Files,
  path: Text,
  clock: Clock,
  source_key: Text,
  connector: Text,
  target_relation: Text,
  quarantine_relation: Text,
  principal: Text
) : Result(SourceStateRecord, StoreError)
  clean_k = source_key.trim
  return Error(Schema.StoreBadInput(reason: "source_key is required")) if clean_k.empty?
  now = clock.now
  now_txt = now.to_text
  Ledger.locked(
    files,
    path,
    ledger_schema(),
    now,
    map_ledger,
    fn(db)
      prev_opt = try Table.get(Ledger.store(db), sources_table(), clean_k).map_error(map_table)
      rec = case prev_opt
        Some(p):
          SourceStateRecord(
            source_key: p.source_key,
            connector: p.connector,
            target_relation: p.target_relation,
            quarantine_relation: p.quarantine_relation,
            watermark: None,
            schema_json: p.schema_json,
            last_drift_events_json: p.last_drift_events_json,
            last_rows_loaded: p.last_rows_loaded,
            last_quarantine_rows: p.last_quarantine_rows,
            total_quarantine_rows: p.total_quarantine_rows,
            last_sync_status: p.last_sync_status,
            last_error: p.last_error,
            last_run_id: p.last_run_id,
            last_synced_at: p.last_synced_at,
            updated_at: now_txt
          )
        None:
          SourceStateRecord(
            source_key: clean_k,
            connector: connector,
            target_relation: target_relation,
            quarantine_relation: quarantine_relation,
            watermark: None,
            schema_json: "{}",
            last_drift_events_json: "[]",
            last_rows_loaded: 0,
            last_quarantine_rows: 0,
            total_quarantine_rows: 0,
            last_sync_status: "never",
            last_error: None,
            last_run_id: None,
            last_synced_at: None,
            updated_at: now_txt
          )
      end
      meta = Ledger.WriteMeta(
        principal: principal,
        action: "source.watermark_reset",
        reason: "reset incremental watermark for '#{clean_k}'",
        at: now
      )
      (_db2, out) = try Ledger.transact(
        db,
        meta,
        "reset watermark for '#{clean_k}'",
        Json.Object({"source_key": Json.String(clean_k)}),
        map_ledger,
        fn(tx)
          t1 = try Table.put(tx, sources_table(), clean_k, rec).map_error(map_table)
          Ok((t1, rec))
        end
      )
      Ok(out)
    end
  )
end

## Lists persisted Data Contract verification records ordered by key (`ReadFiles`-only).
fn list_contract_statuses(rf: ReadFiles, path: Text) : Result(List(ContractStatusRecord), StoreError)
  return Ok([]) if not rf.exists?(path)
  rows = try Ledger.read_locked(
    rf,
    path,
    ledger_schema(),
    map_ledger,
    fn(db)
      pairs = try Table.all(Ledger.store(db), contracts_table()).map_error(map_table)
      Ok(pairs.map(fn(p) p.1 end))
    end
  )
  Ok(rows.sort_by(fn(c) c.contract_key end))
end

## Fetches persisted Data Contract status for a single contract key (`ReadFiles`-only).
fn get_contract_status(rf: ReadFiles, path: Text, contract_key: Text) : Result(
  Option(ContractStatusRecord),
  StoreError
)
  return Ok(None) if not rf.exists?(path)
  clean_k = contract_key.trim
  Ledger.read_locked(
    rf,
    path,
    ledger_schema(),
    map_ledger,
    fn(db)
      Table.get(Ledger.store(db), contracts_table(), clean_k).map_error(map_table)
    end
  )
end

## Records a Data Contract verification result into the hash-chained MoDB Ledger.
fn upsert_contract_status(
  files: Files,
  path: Text,
  clock: Clock,
  rec: ContractStatusRecord,
  principal: Text
) : Result(ContractStatusRecord, StoreError)
  clean_k = rec.contract_key.trim
  return Error(Schema.StoreBadInput(reason: "contract_key is required")) if clean_k.empty?
  now = clock.now
  Ledger.locked(
    files,
    path,
    ledger_schema(),
    now,
    map_ledger,
    fn(db)
      meta = Ledger.WriteMeta(
        principal: principal,
        action: "contract.verify",
        reason: "contract '#{clean_k}' on #{rec.asset_key} (#{rec.status})",
        at: now
      )
      (_db2, out) = try Ledger.transact(
        db,
        meta,
        "contract.verify #{clean_k}: #{rec.status} (passed=#{rec.checks_passed}, failed=#{rec.checks_failed})",
        Json.Object({
          "contract_key": Json.String(clean_k),
          "asset_key": Json.String(rec.asset_key),
          "virtual_env": Json.String(rec.virtual_env),
          "status": Json.String(rec.status),
          "checks_passed": Json.int(rec.checks_passed),
          "checks_failed": Json.int(rec.checks_failed)
        }),
        map_ledger,
        fn(tx)
          t1 = try Table.put(tx, contracts_table(), clean_k, rec).map_error(map_table)
          Ok((t1, rec))
        end
      )
      Ok(out)
    end
  )
end

## Lists persisted Copilot Q&A and triage records newest-first (`ReadFiles`-only).
fn list_copilot_messages(
  rf: ReadFiles,
  path: Text,
  limit: Int
) : Result(List(CopilotMessageRecord), StoreError)
  return Ok([]) if not rf.exists?(path)
  safe_lim = if limit <= 0: 30 else: limit
  rows = try Ledger.read_locked(
    rf,
    path,
    ledger_schema(),
    map_ledger,
    fn(db)
      pairs = try Table.all(Ledger.store(db), copilot_table()).map_error(map_table)
      Ok(pairs.map(fn(p) p.1 end))
    end
  )
  Ok(rows.sort_by_desc(fn(r) r.id end).take(safe_lim))
end

## Records a governed Copilot Q&A or incident triage dossier into the hash-chained MoDB Ledger.
fn record_copilot_message(
  files: Files,
  path: Text,
  clock: Clock,
  mode: Text,
  question: Text,
  answer: Text,
  planner_mode: Text,
  metric_key_opt: Option(Text),
  result_json: Text,
  actions_json: Text,
  virtual_env: Text,
  principal: Text
) : Result(CopilotMessageRecord, StoreError)
  now = clock.now
  clean_mode = if mode.trim == "triage": "triage" else: "ask"
  Ledger.locked(
    files,
    path,
    ledger_schema(),
    now,
    map_ledger,
    fn(db)
      seq = (try Table.get(Ledger.store(db), counters_table(), "next_copilot_seq").map_error(map_table)) or
        1
      rec = CopilotMessageRecord(
        id: "cop_#{pad_seq6(seq)}",
        mode: clean_mode,
        question: question.trim,
        answer: answer.trim,
        planner_mode: planner_mode,
        metric_key: metric_key_opt,
        result_json: if result_json.trim.empty?: "{}" else: result_json,
        actions_json: if actions_json.trim.empty?: "[]" else: actions_json,
        virtual_env: virtual_env,
        created_by: principal,
        created_at: now.to_text
      )
      meta = Ledger.WriteMeta(
        principal: principal,
        action: "copilot.#{clean_mode}",
        reason: "copilot #{clean_mode}: #{Text.from_chars(rec.question.chars.take(80))}",
        at: now
      )
      (_db2, out) = try Ledger.transact(
        db,
        meta,
        "copilot.#{clean_mode} (#{rec.id})",
        Json.Object({
          "id": Json.String(rec.id),
          "mode": Json.String(clean_mode),
          "planner_mode": Json.String(planner_mode),
          "virtual_env": Json.String(virtual_env)
        }),
        map_ledger,
        fn(tx)
          t1 = try Table.put(tx, copilot_table(), rec.id, rec).map_error(map_table)
          t2 = try Table.put(t1, counters_table(), "next_copilot_seq", seq + 1).map_error(map_table)
          Ok((t2, rec))
        end
      )
      Ok(out)
    end
  )
end

## Clears all persisted Copilot session messages in one audited MoDB transaction.
fn clear_copilot_messages(files: Files, path: Text, clock: Clock, principal: Text) : Result(
  Int,
  StoreError
)
  return Ok(0) if not files.read_only.exists?(path)
  now = clock.now
  Ledger.locked(
    files,
    path,
    ledger_schema(),
    now,
    map_ledger,
    fn(db)
      pairs = try Table.all(Ledger.store(db), copilot_table()).map_error(map_table)
      return Ok(0) if pairs.empty?
      meta = Ledger.WriteMeta(
        principal: principal,
        action: "copilot.clear",
        reason: "clear #{pairs.size} copilot session record(s)",
        at: now
      )
      (_db2, removed) = try Ledger.transact(
        db,
        meta,
        "copilot.clear (#{pairs.size} records)",
        Json.Object({"deleted": Json.int(pairs.size)}),
        map_ledger,
        fn(tx)
          var cur_tx = tx
          for p in pairs
            cur_tx = try Table.delete(cur_tx, copilot_table(), p.0).map_error(map_table)
          end
          Ok((cur_tx, pairs.size))
        end
      )
      Ok(removed)
    end
  )
end

fn build_user_meta_map(pairs: List((Text, UserMetaRecord))) : Map(Text, UserMetaRecord)
  var m = {}
  for (uid, rec) in pairs
    m = m.set(uid, rec)
  end
  m
end

fn to_user_view(u: AdminUserRecord, meta_opt: Option(UserMetaRecord)) : UserView
  case meta_opt
    Some(mt):
      UserView(
        id: u.id,
        email: u.email,
        display_name: u.display_name,
        role: u.role,
        active: mt.active,
        auth_provider: mt.auth_provider,
        created_at: u.created_at,
        last_login_at: mt.last_login_at
      )
    None:
      UserView(
        id: u.id,
        email: u.email,
        display_name: u.display_name,
        role: u.role,
        active: true,
        auth_provider: "local",
        created_at: u.created_at,
        last_login_at: None
      )
  end
end

## Resolves an API token's effective role ceiling from `taint_policy_id` (`"role:<r>"`) or scopes.
fn token_role(tok: ApiTokens.ApiTokenRecord) : Text
  case tok.taint_policy_id
    Some(tp) if tp.starts_with?("role:"):
      r = (tp.drop_prefix("role:") or "viewer").trim.ascii_lowercase
      if ["viewer", "analyst", "operator", "admin"].contains?(r): r else: "viewer"
    Some(_) | None:
      if tok.scopes.contains?("*"): "admin" else: "viewer"
  end
end

## Redacts `secret_hash` when exposing stored API token metadata to UI/API/MCP callers.
fn to_token_view(tok: ApiTokens.ApiTokenRecord) : ApiTokenView
  ApiTokenView(
    id: tok.id,
    user_id: tok.user_id,
    name: tok.name,
    prefix: tok.prefix,
    role: token_role(tok),
    scopes: tok.scopes,
    created_at: tok.created_at.to_text,
    expires_at: tok.expires_at.map(fn(t) t.to_text end),
    last_used_at: tok.last_used_at.map(fn(t) t.to_text end),
    revoked_at: tok.revoked_at.map(fn(t) t.to_text end)
  )
end

## Lists all users with metadata (`ReadFiles`-only, password hashes excluded).
fn list_users(rf: ReadFiles, path: Text) : Result(List(UserView), StoreError)
  return Ok([]) if not rf.exists?(path)
  Ledger.read_locked(
    rf,
    path,
    ledger_schema(),
    map_ledger,
    fn(db)
      st = Ledger.store(db)
      u_pairs = try Table.all(st, users_table()).map_error(map_table)
      um_pairs = try Table.all(st, user_meta_table()).map_error(map_table)
      meta_map = build_user_meta_map(um_pairs)
      Ok(
        u_pairs.map(fn(p) to_user_view(p.1, meta_map.get(p.1.id)) end).sort_by(
          fn(u) (u.created_at, u.id) end
        )
      )
    end
  )
end

## Fetches a single `UserMetaRecord` (`ReadFiles`-only).
fn get_user_meta(rf: ReadFiles, path: Text, user_id: Text) : Result(Option(UserMetaRecord), StoreError)
  return Ok(None) if not rf.exists?(path)
  Ledger.read_locked(
    rf,
    path,
    ledger_schema(),
    map_ledger,
    fn(db) Table.get(Ledger.store(db), user_meta_table(), user_id).map_error(map_table) end
  )
end

## Returns whether `user_id` is active (defaults `true` for legacy `df_users` rows without meta).
fn check_user_active(rf: ReadFiles, path: Text, user_id: Text) : Result(Bool, StoreError)
  case try get_user_meta(rf, path, user_id)
    Some(mt): Ok(mt.active)
    None: Ok(true)
  end
end

## Creates a user record + metadata row in an audited MoDB transaction (rejects duplicate email).
fn create_user(
  files: Files,
  path: Text,
  clock: Clock,
  rng: SecureRandom,
  email: Text,
  display_name: Text,
  role: Text,
  password_hash: Text,
  auth_provider: Text,
  oidc_subject: Option(Text),
  principal: Text
) : Result(UserView, StoreError)
  clean_email = email.trim.ascii_lowercase
  clean_name = if display_name.trim.empty?: clean_email else: display_name.trim
  clean_role = role.trim.ascii_lowercase
  clean_prov = if auth_provider.trim.empty?: "local" else: auth_provider.trim.ascii_lowercase
  return Error(Schema.StoreBadInput(reason: "email cannot be empty")) if clean_email.empty?
  if not ["viewer", "analyst", "operator", "admin"].contains?(clean_role)
    return Error(Schema.StoreBadInput(reason: "invalid role '#{role}'"))
  end
  now = clock.now
  suffix = rng.bytes(3).to_hex
  Ledger.locked(
    files,
    path,
    ledger_schema(),
    now,
    map_ledger,
    fn(db)
      st = Ledger.store(db)
      existing_pairs = try Table.all(st, users_table()).map_error(map_table)
      if existing_pairs.any?(fn(p) p.1.email.ascii_lowercase == clean_email end)
        return Error(Schema.StoreBadInput(reason: "user '#{clean_email}' already exists"))
      end
      seq = (try Table.get(st, counters_table(), "next_user_seq").map_error(map_table)) or 1
      uid = "usr_#{pad_seq6(seq)}_#{suffix}"
      urec = AdminUserRecord(
        id: uid,
        email: clean_email,
        display_name: clean_name,
        role: clean_role,
        password_hash: password_hash,
        created_at: now.to_text
      )
      mrec = UserMetaRecord(
        user_id: uid,
        active: true,
        auth_provider: clean_prov,
        oidc_subject: oidc_subject,
        last_login_at: None
      )
      meta = Ledger.WriteMeta(
        principal: principal,
        action: "user.create",
        reason: "create #{clean_role} user #{clean_email}",
        at: now
      )
      (_db2, view) = try Ledger.transact(
        db,
        meta,
        "create user #{clean_email} (#{clean_role})",
        Json.Object({"id": Json.String(uid), "email": Json.String(clean_email), "role": Json.String(clean_role)}),
        map_ledger,
        fn(tx)
          t1 = try Table.put(tx, users_table(), uid, urec).map_error(map_table)
          t2 = try Table.put(t1, user_meta_table(), uid, mrec).map_error(map_table)
          t3 = try Table.put(t2, counters_table(), "next_user_seq", seq + 1).map_error(map_table)
          Ok((t3, to_user_view(urec, Some(mrec))))
        end
      )
      Ok(view)
    end
  )
end

## JIT-provisions or updates login metadata for an OIDC/SSO authenticated user (preserves disabled/role).
fn upsert_oidc_user(
  files: Files,
  path: Text,
  clock: Clock,
  rng: SecureRandom,
  email: Text,
  display_name: Text,
  default_role: Text,
  provider: Text,
  subject: Text
) : Result(UserView, StoreError)
  clean_email = email.trim.ascii_lowercase
  clean_name = if display_name.trim.empty?: clean_email else: display_name.trim
  clean_role = if ["viewer", "analyst", "operator", "admin"].contains?(default_role.trim.ascii_lowercase)
    default_role.trim.ascii_lowercase
  else
    "viewer"
  end
  clean_prov = if provider.trim.empty?: "oidc" else: provider.trim.ascii_lowercase
  now = clock.now
  suffix = rng.bytes(3).to_hex
  Ledger.locked(
    files,
    path,
    ledger_schema(),
    now,
    map_ledger,
    fn(db)
      st = Ledger.store(db)
      u_pairs = try Table.all(st, users_table()).map_error(map_table)
      existing_opt = u_pairs.map(fn(p) p.1 end).find(fn(u) u.email.ascii_lowercase == clean_email end)
      case existing_opt
        Some(ex):
          old_meta_opt = try Table.get(st, user_meta_table(), ex.id).map_error(map_table)
          active_flag = case old_meta_opt
            Some(om): om.active
            None: true
          end
          next_name = if ex.display_name.trim.empty?: clean_name else: ex.display_name
          next_u = AdminUserRecord(
            id: ex.id,
            email: ex.email,
            display_name: next_name,
            role: ex.role,
            password_hash: ex.password_hash,
            created_at: ex.created_at
          )
          next_meta = UserMetaRecord(
            user_id: ex.id,
            active: active_flag,
            auth_provider: clean_prov,
            oidc_subject: Some(subject),
            last_login_at: Some(now.to_text)
          )
          meta = Ledger.WriteMeta(
            principal: clean_email,
            action: "user.oidc_login",
            reason: "OIDC login via #{clean_prov}",
            at: now
          )
          (_db2, view) = try Ledger.transact(
            db,
            meta,
            "OIDC login #{clean_email} (#{clean_prov})",
            Json.Object({"id": Json.String(ex.id), "provider": Json.String(clean_prov)}),
            map_ledger,
            fn(tx)
              t1 = try Table.put(tx, users_table(), ex.id, next_u).map_error(map_table)
              t2 = try Table.put(t1, user_meta_table(), ex.id, next_meta).map_error(map_table)
              Ok((t2, to_user_view(next_u, Some(next_meta))))
            end
          )
          Ok(view)
        None:
          seq = (try Table.get(st, counters_table(), "next_user_seq").map_error(map_table)) or 1
          uid = "usr_#{pad_seq6(seq)}_#{suffix}"
          urec = AdminUserRecord(
            id: uid,
            email: clean_email,
            display_name: clean_name,
            role: clean_role,
            password_hash: "",
            created_at: now.to_text
          )
          mrec = UserMetaRecord(
            user_id: uid,
            active: true,
            auth_provider: clean_prov,
            oidc_subject: Some(subject),
            last_login_at: Some(now.to_text)
          )
          meta = Ledger.WriteMeta(
            principal: clean_email,
            action: "user.oidc_provision",
            reason: "JIT provision #{clean_role} via #{clean_prov}",
            at: now
          )
          (_db2, view) = try Ledger.transact(
            db,
            meta,
            "OIDC JIT provision #{clean_email} (#{clean_role})",
            Json.Object({"id": Json.String(uid), "email": Json.String(clean_email), "role": Json.String(clean_role)}),
            map_ledger,
            fn(tx)
              t1 = try Table.put(tx, users_table(), uid, urec).map_error(map_table)
              t2 = try Table.put(t1, user_meta_table(), uid, mrec).map_error(map_table)
              t3 = try Table.put(t2, counters_table(), "next_user_seq", seq + 1).map_error(map_table)
              Ok((t3, to_user_view(urec, Some(mrec))))
            end
          )
          Ok(view)
      end
    end
  )
end

## Updates an existing user's RBAC role (`viewer`, `analyst`, `operator`, `admin`).
fn update_user_role(
  files: Files,
  path: Text,
  clock: Clock,
  user_id: Text,
  new_role: Text,
  principal: Text
) : Result(UserView, StoreError)
  clean_role = new_role.trim.ascii_lowercase
  if not ["viewer", "analyst", "operator", "admin"].contains?(clean_role)
    return Error(Schema.StoreBadInput(reason: "invalid role '#{new_role}'"))
  end
  now = clock.now
  Ledger.locked(
    files,
    path,
    ledger_schema(),
    now,
    map_ledger,
    fn(db)
      st = Ledger.store(db)
      ex = try (try Table.get(st, users_table(), user_id).map_error(map_table)).or_fail(
        Schema.RecordNotFound(kind: "user", id: user_id)
      )
      meta_opt = try Table.get(st, user_meta_table(), user_id).map_error(map_table)
      next_u = AdminUserRecord(
        id: ex.id,
        email: ex.email,
        display_name: ex.display_name,
        role: clean_role,
        password_hash: ex.password_hash,
        created_at: ex.created_at
      )
      meta = Ledger.WriteMeta(
        principal: principal,
        action: "user.role.update",
        reason: "change #{ex.email} role #{ex.role} -> #{clean_role}",
        at: now
      )
      (_db2, view) = try Ledger.transact(
        db,
        meta,
        "role #{ex.email}: #{ex.role} -> #{clean_role}",
        Json.Object({"id": Json.String(ex.id), "role": Json.String(clean_role)}),
        map_ledger,
        fn(tx)
          t1 = try Table.put(tx, users_table(), ex.id, next_u).map_error(map_table)
          Ok((t1, to_user_view(next_u, meta_opt)))
        end
      )
      Ok(view)
    end
  )
end

## Enables or disables a user account (preserving existing metadata and role).
fn set_user_active(
  files: Files,
  path: Text,
  clock: Clock,
  user_id: Text,
  active: Bool,
  principal: Text
) : Result(UserView, StoreError)
  now = clock.now
  Ledger.locked(
    files,
    path,
    ledger_schema(),
    now,
    map_ledger,
    fn(db)
      st = Ledger.store(db)
      ex = try (try Table.get(st, users_table(), user_id).map_error(map_table)).or_fail(
        Schema.RecordNotFound(kind: "user", id: user_id)
      )
      old_opt = try Table.get(st, user_meta_table(), user_id).map_error(map_table)
      next_m = case old_opt
        Some(om):
          UserMetaRecord(
            user_id: ex.id,
            active: active,
            auth_provider: om.auth_provider,
            oidc_subject: om.oidc_subject,
            last_login_at: om.last_login_at
          )
        None:
          UserMetaRecord(
            user_id: ex.id,
            active: active,
            auth_provider: "local",
            oidc_subject: None,
            last_login_at: None
          )
      end
      label = if active: "enable" else: "disable"
      meta = Ledger.WriteMeta(
        principal: principal,
        action: "user.status.update",
        reason: "#{label} user #{ex.email}",
        at: now
      )
      (_db2, view) = try Ledger.transact(
        db,
        meta,
        "#{label} user #{ex.email}",
        Json.Object({"id": Json.String(ex.id), "active": Json.Boolean(active)}),
        map_ledger,
        fn(tx)
          t1 = try Table.put(tx, user_meta_table(), ex.id, next_m).map_error(map_table)
          Ok((t1, to_user_view(ex, Some(next_m))))
        end
      )
      Ok(view)
    end
  )
end

## Records a user's `last_login_at` timestamp in `df_user_meta`.
fn touch_user_login(files: Files, path: Text, clock: Clock, user_id: Text, principal: Text) : Result(
  Unit,
  StoreError
)
  return Ok(Unit) if not files.read_only.exists?(path)
  now = clock.now
  Ledger.locked(
    files,
    path,
    ledger_schema(),
    now,
    map_ledger,
    fn(db)
      st = Ledger.store(db)
      case try Table.get(st, users_table(), user_id).map_error(map_table)
        None: Ok(Unit)
        Some(ex):
          old_opt = try Table.get(st, user_meta_table(), user_id).map_error(map_table)
          next_m = case old_opt
            Some(om):
              UserMetaRecord(
                user_id: ex.id,
                active: om.active,
                auth_provider: om.auth_provider,
                oidc_subject: om.oidc_subject,
                last_login_at: Some(now.to_text)
              )
            None:
              UserMetaRecord(
                user_id: ex.id,
                active: true,
                auth_provider: "local",
                oidc_subject: None,
                last_login_at: Some(now.to_text)
              )
          end
          meta = Ledger.WriteMeta(
            principal: principal,
            action: "user.login",
            reason: "session login for #{ex.email}",
            at: now
          )
          (_db2, _u) = try Ledger.transact(
            db,
            meta,
            "login #{ex.email}",
            Json.Object({"id": Json.String(ex.id)}),
            map_ledger,
            fn(tx)
              t1 = try Table.put(tx, user_meta_table(), ex.id, next_m).map_error(map_table)
              Ok((t1, Unit))
            end
          )
          Ok(Unit)
      end
    end
  )
end

## Lists all stored scoped API tokens with `secret_hash` redacted (`ReadFiles`-only).
fn list_api_tokens(rf: ReadFiles, path: Text) : Result(List(ApiTokenView), StoreError)
  return Ok([]) if not rf.exists?(path)
  Ledger.read_locked(
    rf,
    path,
    ledger_schema(),
    map_ledger,
    fn(db)
      pairs = try Table.all(Ledger.store(db), api_tokens_table()).map_error(map_table)
      Ok(pairs.map(fn(p) to_token_view(p.1) end).sort_by_desc(fn(t) (t.created_at, t.id) end))
    end
  )
end

## Looks up a raw `ApiTokenRecord` by token ID for `Arvo.ApiTokens.verify_token` (`ReadFiles`-only).
fn find_api_token_by_id(rf: ReadFiles, path: Text, token_id: Text) : Result(
  Option(ApiTokens.ApiTokenRecord),
  StoreError
)
  return Ok(None) if not rf.exists?(path)
  Ledger.read_locked(
    rf,
    path,
    ledger_schema(),
    map_ledger,
    fn(db) Table.get(Ledger.store(db), api_tokens_table(), token_id).map_error(map_table) end
  )
end

## Persists a newly minted `ApiTokens.ApiTokenRecord` in an audited MoDB transaction.
fn store_api_token(
  files: Files,
  path: Text,
  clock: Clock,
  tok: ApiTokens.ApiTokenRecord,
  principal: Text
) : Result(ApiTokenView, StoreError)
  now = clock.now
  Ledger.locked(
    files,
    path,
    ledger_schema(),
    now,
    map_ledger,
    fn(db)
      meta = Ledger.WriteMeta(
        principal: principal,
        action: "token.mint",
        reason: "mint token '#{tok.name}' (#{tok.prefix})",
        at: now
      )
      (_db2, view) = try Ledger.transact(
        db,
        meta,
        "mint token #{tok.id} (#{tok.name})",
        Json.Object({"id": Json.String(tok.id), "user_id": Json.String(tok.user_id), "prefix": Json.String(tok.prefix)}),
        map_ledger,
        fn(tx)
          t1 = try Table.put(tx, api_tokens_table(), tok.id, tok).map_error(map_table)
          Ok((t1, to_token_view(tok)))
        end
      )
      Ok(view)
    end
  )
end

## Immediately revokes an API token by setting `revoked_at` in MoDB.
fn revoke_api_token(
  files: Files,
  path: Text,
  clock: Clock,
  token_id: Text,
  principal: Text
) : Result(ApiTokenView, StoreError)
  now = clock.now
  Ledger.locked(
    files,
    path,
    ledger_schema(),
    now,
    map_ledger,
    fn(db)
      st = Ledger.store(db)
      ex = try (try Table.get(st, api_tokens_table(), token_id).map_error(map_table)).or_fail(
        Schema.RecordNotFound(kind: "api_token", id: token_id)
      )
      rev = ApiTokens.ApiTokenRecord(
        id: ex.id,
        user_id: ex.user_id,
        org_id: ex.org_id,
        name: ex.name,
        prefix: ex.prefix,
        secret_hash: ex.secret_hash,
        scopes: ex.scopes,
        grant_id: ex.grant_id,
        taint_policy_id: ex.taint_policy_id,
        expires_at: ex.expires_at,
        last_used_at: ex.last_used_at,
        revoked_at: Some(now),
        created_at: ex.created_at
      )
      meta = Ledger.WriteMeta(
        principal: principal,
        action: "token.revoke",
        reason: "revoke token '#{ex.name}' (#{ex.id})",
        at: now
      )
      (_db2, view) = try Ledger.transact(
        db,
        meta,
        "revoke token #{ex.id}",
        Json.Object({"id": Json.String(ex.id)}),
        map_ledger,
        fn(tx)
          t1 = try Table.put(tx, api_tokens_table(), ex.id, rev).map_error(map_table)
          Ok((t1, to_token_view(rev)))
        end
      )
      Ok(view)
    end
  )
end

## Lists all DanaBook -> DanaFlow bridge promotion proposals newest first (`ReadFiles`-only).
fn list_bridge_proposals(rf: ReadFiles, path: Text) : Result(
  List(BridgeProposalRecord),
  StoreError
)
  return Ok([]) if not rf.exists?(path)
  Ledger.read_locked(
    rf,
    path,
    ledger_schema(),
    map_ledger,
    fn(db)
      pairs = try Table.all(Ledger.store(db), bridge_proposals_table()).map_error(map_table)
      Ok(pairs.map(fn(p) p.1 end).sort_by_desc(fn(pr) (pr.proposed_at, pr.id) end))
    end
  )
end

## Looks up a single bridge proposal by ID (`ReadFiles`-only).
fn get_bridge_proposal(
  rf: ReadFiles,
  path: Text,
  id: Text
) : Result(Option(BridgeProposalRecord), StoreError)
  return Ok(None) if not rf.exists?(path)
  Ledger.read_locked(
    rf,
    path,
    ledger_schema(),
    map_ledger,
    fn(db) Table.get(Ledger.store(db), bridge_proposals_table(), id).map_error(map_table) end
  )
end

## Stages a new DanaBook notebook cell promotion proposal for operator review.
fn create_bridge_proposal(
  files: Files,
  path: Text,
  clock: Clock,
  rng: SecureRandom,
  asset_key: Text,
  kind: Text,
  title: Text,
  description: Text,
  source_code: Text,
  suggested_path: Text,
  tags: List(Text),
  schedule: Option(Text),
  notebook_id: Text,
  notebook_title: Text,
  cell_id: Text,
  source_danabook_url: Option(Text),
  principal: Text
) : Result(BridgeProposalRecord, StoreError)
  clean_key = asset_key.trim
  return Error(Schema.StoreBadInput(reason: "asset_key is required")) if clean_key.empty?
  return Error(Schema.StoreBadInput(reason: "source_code is required")) if source_code.trim.empty?
  clean_kind = if ["dana", "sql", "cmd"].contains?(kind.trim.ascii_lowercase)
    kind.trim.ascii_lowercase
  else
    "dana"
  end
  clean_tags = tags.map(fn(t) t.trim.ascii_lowercase end).filter(fn(t) not t.empty? end).unique
  clean_sched = case schedule
    Some(s) if not s.trim.empty?: Some(s.trim)
    Some(_) | None: None
  end
  now = clock.now
  suffix = rng.bytes(3).to_hex
  Ledger.locked(
    files,
    path,
    ledger_schema(),
    now,
    map_ledger,
    fn(db)
      st = Ledger.store(db)
      seq = (try Table.get(st, counters_table(), "next_bridge_seq").map_error(map_table)) or 1
      pid = "prop_#{pad_seq6(seq)}_#{suffix}"
      rec = BridgeProposalRecord(
        id: pid,
        status: "pending",
        asset_key: clean_key,
        kind: clean_kind,
        title: if title.trim.empty?: clean_key else: title.trim,
        description: description.trim,
        source_code: source_code,
        suggested_path: if suggested_path.trim.empty?: "assets/promoted/#{clean_key}.#{clean_kind}" else: suggested_path.trim,
        tags: clean_tags,
        schedule: clean_sched,
        notebook_id: notebook_id.trim,
        notebook_title: notebook_title.trim,
        cell_id: cell_id.trim,
        source_danabook_url: source_danabook_url,
        proposed_by: principal,
        proposed_at: now.to_text,
        reviewed_by: None,
        reviewed_at: None,
        review_note: None,
        written_files_json: "[]"
      )
      meta = Ledger.WriteMeta(
        principal: principal,
        action: "bridge.propose",
        reason: "stage DanaBook cell -> asset '#{clean_key}'",
        at: now
      )
      (_db2, out) = try Ledger.transact(
        db,
        meta,
        "bridge proposal #{pid} for '#{clean_key}'",
        Json.Object({"id": Json.String(pid), "asset_key": Json.String(clean_key)}),
        map_ledger,
        fn(tx)
          t1 = try Table.put(tx, bridge_proposals_table(), pid, rec).map_error(map_table)
          t2 = try Table.put(t1, counters_table(), "next_bridge_seq", seq + 1).map_error(map_table)
          Ok((t2, rec))
        end
      )
      Ok(out)
    end
  )
end

## Updates a staged bridge proposal status (`accepted` or `rejected`) with audit metadata.
fn update_bridge_proposal_status(
  files: Files,
  path: Text,
  clock: Clock,
  id: Text,
  status: Text,
  reviewed_by: Text,
  review_note: Option(Text),
  written_files_json: Text
) : Result(BridgeProposalRecord, StoreError)
  clean_status = status.trim.ascii_lowercase
  if not ["accepted", "rejected"].contains?(clean_status)
    return Error(Schema.StoreBadInput(reason: "invalid proposal status '#{status}'"))
  end
  now = clock.now
  Ledger.locked(
    files,
    path,
    ledger_schema(),
    now,
    map_ledger,
    fn(db)
      st = Ledger.store(db)
      ex = try (try Table.get(st, bridge_proposals_table(), id).map_error(map_table)).or_fail(
        Schema.RecordNotFound(kind: "bridge_proposal", id: id)
      )
      if ex.status != "pending"
        return Error(
          Schema.StoreBadInput(reason: "proposal '#{id}' is already #{ex.status}")
        )
      end
      nxt = BridgeProposalRecord(
        id: ex.id,
        status: clean_status,
        asset_key: ex.asset_key,
        kind: ex.kind,
        title: ex.title,
        description: ex.description,
        source_code: ex.source_code,
        suggested_path: ex.suggested_path,
        tags: ex.tags,
        schedule: ex.schedule,
        notebook_id: ex.notebook_id,
        notebook_title: ex.notebook_title,
        cell_id: ex.cell_id,
        source_danabook_url: ex.source_danabook_url,
        proposed_by: ex.proposed_by,
        proposed_at: ex.proposed_at,
        reviewed_by: Some(reviewed_by),
        reviewed_at: Some(now.to_text),
        review_note: review_note,
        written_files_json: written_files_json
      )
      meta = Ledger.WriteMeta(
        principal: reviewed_by,
        action: "bridge.#{clean_status}",
        reason: "#{clean_status} proposal '#{ex.id}' (#{ex.asset_key})",
        at: now
      )
      (_db2, out) = try Ledger.transact(
        db,
        meta,
        "bridge.#{clean_status} #{ex.id}",
        Json.Object({"id": Json.String(ex.id), "status": Json.String(clean_status)}),
        map_ledger,
        fn(tx)
          t1 = try Table.put(tx, bridge_proposals_table(), ex.id, nxt).map_error(map_table)
          Ok((t1, nxt))
        end
      )
      Ok(out)
    end
  )
end

fn must_ok_cp(res: Result(T, StoreError)) : T
  case res
    Ok(v): v
    Error(_): stop "control_plane failed"
  end
end

test "ControlPlane sync, wave claim/complete, crash recovery, Virtual Env rollback, FTS, and Worlds work end-to-end"
  files = Files.in_memory({
    "sql/stg.sql": "SELECT id FROM raw;"
  })
  clock = Clock.fixed(Time.parse("2026-11-28T20:00:00Z") or stop "clock")
  rng = SecureRandom.seeded(99)
  dbp = ".danaflow/test.modb"
  case files.make_folder(".danaflow")
    Ok(_): Unit
    Error(_): stop "mkdir"
  end

  m = case Config.parse_manifest_text(
    """
    [project]
    name = "cp-demo"

    [asset.raw]
    cmd = "echo raw"
    concurrency_key = "pg"

    [asset.stg]
    sql = "sql/stg.sql"
    deps = ["raw"]
    schedule = "0 2 * * *"
    """,
    Env.of({})
  )
    Ok(v): v
    Error(_): stop "manifest"
  end

  plan = case Dag.plan_execution(files.read_only, m, {}, [], None, false)
    Ok(p): p
    Error(_): stop "plan"
  end

  assets = must_ok_cp(sync_manifest(files, dbp, clock, m, plan, {}, "test"))
  assert assets.size == 2

  (run1, steps1) = must_ok_cp(
    queue_run(files, dbp, clock, rng, m, plan, "manual", "local", "prod", "live", None, Some("2026FA"), "epoch_1", "test")
  )
  assert steps1.size == 2

  claimed = must_ok_cp(claim_next_ready_steps(files, dbp, clock, 4))
  assert claimed.size == 1
  c_step = (claimed.get(0) or stop "c0").1
  assert c_step.asset_key == "raw"

  # While raw is running, stg (wave 1) cannot claim yet
  claimed_empty = must_ok_cp(claim_next_ready_steps(files, dbp, clock, 4))
  assert claimed_empty.empty?

  # Complete raw -> wave 1 stg claims cleanly
  (_r_mid, _s_done) = must_ok_cp(
    complete_step_run(files, dbp, clock, c_step.key, true, 0, 42, None, ["raw ok"], [], "{}", Some(120), Some(0), 0, Some("0.142"), [], [], [], [])
  )
  obs_raw = must_ok_cp(list_observations(files.read_only, dbp, "raw", 5))
  assert (obs_raw.first or stop "obs_raw").drift_psi_txt == Some("0.142")
  claimed2 = must_ok_cp(claim_next_ready_steps(files, dbp, clock, 4))
  assert claimed2.size == 1
  assert (claimed2.get(0) or stop "c1").1.asset_key == "stg"

  # Orphan crash recovery from epoch_2 marks run1 interrupted
  orphans = must_ok_cp(reconcile_orphaned_runs(files, dbp, clock, "epoch_2"))
  assert orphans.size == 1
  assert (orphans.get(0) or stop "o0").status == "interrupted"

  # Speculative Stage World -> diff -> propose -> land & Virtual Env rollback
  wm = must_ok_cp(fork_stage_world(files, dbp, clock, rng, "PR 42 Diff", "pr_42", run1.id, "ai"))
  _sd = must_ok_cp(stage_record_diff(files, dbp, clock, wm.world_id, "PR 42 Diff", "[{\"asset\":\"stg\",\"delta\":5}]", "[{\"asset_key\":\"stg\",\"target_table\":\"stg\",\"physical_table\":\"df_phys_stg__aa11\",\"fingerprint\":\"aa11\",\"materialization\":\"table\"}]"))
  staged_wm = (must_ok_cp(get_world_meta(files.read_only, dbp, wm.world_id))) or stop "staged_wm"
  assert staged_wm.status == "staged"
  assert staged_wm.bindings_json.contains?("df_phys_stg__aa11")
  _sp = must_ok_cp(stage_propose_promotion(files, dbp, clock, wm.world_id, "Safe +5 rows"))
  (v1, _lres) = must_ok_cp(
    land_and_promote_world(files, dbp, clock, wm.world_id, "prod", "[{\"asset_key\":\"stg\",\"target_table\":\"stg\",\"physical_table\":\"df_phys_stg__aa11\",\"fingerprint\":\"aa11\",\"materialization\":\"table\"}]", "admin")
  )
  assert v1.version == 1
  v2 = must_ok_cp(
    record_virtual_env_snapshot(files, dbp, clock, "prod", [EnvBinding(asset_key: "stg", target_table: "stg", physical_table: "df_phys_stg__bb22", fingerprint: "bb22", materialization: "table")], None, "admin")
  )
  assert v2.version == 2
  rb = must_ok_cp(rollback_virtual_env(files, dbp, clock, "prod", 1, "admin"))
  assert rb.version == 3
  assert rb.bindings_json.contains?("df_phys_stg__aa11")

  # Proof receipt & BM25 search
  proof = must_ok_cp(build_proof_receipt(files.read_only, dbp, run1.id))
  assert proof.bool_at("ledger_verified") == Some(true)
  hits = must_ok_cp(search_control_plane(files.read_only, dbp, "raw", 10))
  assert not hits.empty?

  # Governed BI dashboard card persistence & deletion
  card = must_ok_cp(
    save_dashboard_card(files, dbp, clock, rng, "GPA by Term", "avg_gpa", ["term"], "[]", "bar", 50, "admin")
  )
  listed = must_ok_cp(list_dashboards(files.read_only, dbp))
  assert listed.size == 1
  assert (listed.first or stop "card").title == "GPA by Term"
  assert must_ok_cp(delete_dashboard_card(files, dbp, clock, card.id, "admin"))
  assert must_ok_cp(list_dashboards(files.read_only, dbp)).empty?

  # Source ingestion state & watermark persistence + reset
  s1 = must_ok_cp(
    record_source_sync(
      files,
      dbp,
      clock,
      "api_events",
      "rest",
      "prod.api_events",
      "prod.api_events__quarantine",
      Some("2026-11-28T10:00:00Z"),
      "{\"id\":\"text\",\"amount\":\"float\"}",
      "[{\"kind\":\"type_mismatch\",\"column\":\"amount\"}]",
      15,
      2,
      true,
      None,
      Some(run1.id),
      "admin"
    )
  )
  assert s1.watermark == Some("2026-11-28T10:00:00Z")
  assert s1.total_quarantine_rows == 2

  # Failed sync preserves previous watermark and increments zero additional quarantine rows
  s2 = must_ok_cp(
    record_source_sync(
      files,
      dbp,
      clock,
      "api_events",
      "rest",
      "prod.api_events",
      "prod.api_events__quarantine",
      None,
      "{}",
      "[]",
      0,
      0,
      false,
      Some("strict drift error"),
      Some(run1.id),
      "admin"
    )
  )
  assert s2.watermark == Some("2026-11-28T10:00:00Z")
  assert s2.last_sync_status == "failed"
  assert must_ok_cp(list_source_states(files.read_only, dbp)).size == 1

  s3 = must_ok_cp(
    reset_source_watermark(
      files,
      dbp,
      clock,
      "api_events",
      "rest",
      "prod.api_events",
      "prod.api_events__quarantine",
      "admin"
    )
  )
  assert s3.watermark is None
end

test "ControlPlane sync_manifest is idempotent, preserves cached introspection, and snapshots match"
  files = Files.in_memory({"sql/stg.sql": "SELECT id FROM raw;"})
  clk1 = Clock.fixed(Time.parse("2026-11-28T20:00:00Z") or stop "clock1")
  clk2 = Clock.fixed(Time.parse("2026-11-28T20:01:00Z") or stop "clock2")
  rng = SecureRandom.seeded(77)
  dbp = ".danaflow/test_idem.modb"
  case files.make_folder(".danaflow")
    Ok(_): Unit
    Error(_): stop "mkdir"
  end

  m = case Config.parse_manifest_text(
    """
    [project]
    name = "cp-idem"

    [asset.raw]
    cmd = "echo raw"
    schedule = "0 2 * * *"

    [asset.stg]
    sql = "sql/stg.sql"
    deps = ["raw"]
    """,
    Env.of({})
  )
    Ok(v): v
    Error(_): stop "manifest"
  end

  plan = case Dag.plan_execution(files.read_only, m, {}, [], None, false)
    Ok(p): p
    Error(_): stop "plan"
  end

  var expl_lines = []
  var ln = 1
  while ln <= 55
    expl_lines = expl_lines.append("LINE #{ln}: SELECT id FROM raw;")
    ln += 1
  end
  long_explain = expl_lines.join("\n")
  intr_map = {
    "stg": AssetIntrospection(
      asset_key: "stg",
      policy_ok: true,
      diagnostics: [],
      columns: [
        Introspect.ColumnMeta(
          name: "student_person_id",
          ty: "Text",
          tags: ["pii", "ferpa"],
          schema_name: "stg"
        )
      ],
      privacy_tags: ["pii", "ferpa"],
      k_anonymity_cleared: true,
      pushdown_summary: "sql",
      explain_text: long_explain,
      column_edges: []
    )
  }

  synced1 = must_ok_cp(sync_manifest(files, dbp, clk1, m, plan, intr_map, "boot"))
  stg1 = synced1.find(fn(a) a.key == "stg" end) or stop "stg1"
  assert stg1.columns_json.contains?("student_person_id")
  assert stg1.privacy_tags == ["pii", "ferpa"]
  assert stg1.explain_text.lines.size <= 40

  rep1 = must_ok_cp(verify_ledger(files.read_only, dbp))

  # Resync at a later clock without introspection must not append ledger entries or wipe cached introspection
  synced2 = must_ok_cp(sync_manifest(files, dbp, clk2, m, plan, {}, "scheduler"))
  stg2 = synced2.find(fn(a) a.key == "stg" end) or stop "stg2"
  assert stg2.columns_json.contains?("student_person_id")
  assert stg2.privacy_tags == ["pii", "ferpa"]
  rep2 = must_ok_cp(verify_ledger(files.read_only, dbp))
  assert rep2.audit.entry_count == rep1.audit.entry_count

  # Single-pass snapshots match stored state
  (run1, _steps1) = must_ok_cp(
    queue_run(files, dbp, clk2, rng, m, plan, "manual", "local", "prod", "live", None, None, "ep1", "test")
  )
  gsnap = must_ok_cp(read_asset_graph_snapshot(files.read_only, dbp, 15))
  assert gsnap.assets.size == 2
  assert gsnap.runs.size == 1
  dsnap = must_ok_cp(read_asset_detail_snapshot(files.read_only, dbp, "stg"))
  assert dsnap.assets.size == 2
  assert dsnap.recent_steps.size == 1
  rsnap = must_ok_cp(read_runs_timeline_snapshot(files.read_only, dbp, Some(run1.id), 40))
  assert rsnap.selected_run.map(fn(r) r.id end) == Some(run1.id)
  assert rsnap.steps.size == 2
  ssnap = must_ok_cp(read_schedules_snapshot(files.read_only, dbp, 30))
  assert ssnap.schedules.size == 1
  govsnap = must_ok_cp(read_governance_snapshot(files.read_only, dbp, 40))
  assert govsnap.ledger_verified
  assert govsnap.assets.size == 2
  assert not govsnap.audit_feed.empty?

  # Contract status persistence round-trip
  crec = ContractStatusRecord(
    contract_key: "stg_sla",
    asset_key: "stg",
    virtual_env: "prod",
    status: "pass",
    severity: "block",
    freshness_ok: true,
    age_seconds: Some(60),
    freshness_sla_sec: Some(3600),
    row_count: Some(25),
    checks_passed: 3,
    checks_failed: 0,
    violations_json: "[]",
    blast_radius_json: "{}",
    last_verified_at: clk2.now.to_text,
    last_run_id: Some(run1.id),
    verified_by: "test"
  )
  _uc = must_ok_cp(upsert_contract_status(files, dbp, clk2, crec, "test"))
  listed_c = must_ok_cp(list_contract_statuses(files.read_only, dbp))
  assert listed_c.size == 1
  got_c = must_ok_cp(get_contract_status(files.read_only, dbp, "stg_sla")) or stop "get contract"
  assert got_c.status == "pass"

  # Copilot session persistence & clear round-trip
  cm1 = must_ok_cp(
    record_copilot_message(
      files,
      dbp,
      clk2,
      "ask",
      "Average GPA by department?",
      "Returned 2 groups cleanly.",
      "deterministic",
      Some("avg_gpa"),
      "{}",
      "[]",
      "prod",
      "test"
    )
  )
  cm2 = must_ok_cp(
    record_copilot_message(
      files,
      dbp,
      clk2,
      "triage",
      "Auto-triage",
      "Detected 1 breach",
      "deterministic",
      None,
      "{}",
      "[]",
      "prod",
      "test"
    )
  )
  cmsgs = must_ok_cp(list_copilot_messages(files.read_only, dbp, 10))
  assert cmsgs.size == 2
  assert (cmsgs.first or stop "cm2").id == cm2.id
  assert cm1.mode == "ask"
  cleared_n = must_ok_cp(clear_copilot_messages(files, dbp, clk2, "test"))
  assert cleared_n == 2
  assert must_ok_cp(list_copilot_messages(files.read_only, dbp, 10)).empty?

  # M10 Users, Scoped API Tokens (redacted), and Bridge Proposals round-trip
  u1 = must_ok_cp(
    create_user(
      files,
      dbp,
      clk2,
      rng,
      "Analyst@Acme.IO",
      "Dana Analyst",
      "analyst",
      "hash_placeholder",
      "local",
      None,
      "admin@danaflow.local"
    )
  )
  assert u1.email == "analyst@acme.io" and u1.role == "analyst" and u1.active
  u_oidc = must_ok_cp(
    upsert_oidc_user(
      files,
      dbp,
      clk2,
      rng,
      "sso@acme.io",
      "SSO Viewer",
      "viewer",
      "google",
      "sub_123"
    )
  )
  assert u_oidc.auth_provider == "google" and u_oidc.role == "viewer"
  u_role = must_ok_cp(update_user_role(files, dbp, clk2, u_oidc.id, "operator", "admin"))
  assert u_role.role == "operator"
  u_dis = must_ok_cp(set_user_active(files, dbp, clk2, u_oidc.id, false, "admin"))
  assert not u_dis.active
  assert not must_ok_cp(check_user_active(files.read_only, dbp, u_oidc.id))

  issued = case ApiTokens.mint_token(
    rng,
    clk2,
    u1.id,
    None,
    "ci-analyst",
    "df_live",
    ["assets:read", "metrics:query"],
    None,
    Some("role:analyst"),
    None
  )
    Ok(v): v
    Error(_e): stop "mint token failed"
  end
  tv = must_ok_cp(store_api_token(files, dbp, clk2, issued.record, "admin"))
  assert tv.role == "analyst" and tv.prefix == "df_live"
  assert tv.revoked_at is None
  tok_got = must_ok_cp(find_api_token_by_id(files.read_only, dbp, issued.record.id)) or stop "tok"
  parsed_tok = ApiTokens.parse_raw_token(issued.plaintext_token) or stop "parse tok"
  assert ApiTokens.verify_token(tok_got, parsed_tok, clk2.now)
  tv_rev = must_ok_cp(revoke_api_token(files, dbp, clk2, issued.record.id, "admin"))
  assert tv_rev.revoked_at is Some(_)
  tok_rev = must_ok_cp(find_api_token_by_id(files.read_only, dbp, issued.record.id)) or stop "tok rev"
  assert not ApiTokens.verify_token(tok_rev, parsed_tok, clk2.now)

  prop1 = must_ok_cp(
    create_bridge_proposal(
      files,
      dbp,
      clk2,
      rng,
      "course_summary",
      "dana",
      "Course Summary",
      "Promoted from DanaBook",
      "source s from duckdb(\"lake.duckdb\")\nexport s to table course_summary\n",
      "assets/promoted/course_summary.dana",
      ["aggregate"],
      Some("0 6 * * *"),
      "nb_1",
      "Exploration",
      "cell_1",
      Some("http://127.0.0.1:8090/notebooks/nb_1"),
      "analyst@acme.io"
    )
  )
  assert prop1.status == "pending" and prop1.asset_key == "course_summary"
  prop_acc = must_ok_cp(
    update_bridge_proposal_status(
      files,
      dbp,
      clk2,
      prop1.id,
      "accepted",
      "operator@acme.io",
      Some("Looks clean"),
      "[\"assets/promoted/course_summary.dana\"]"
    )
  )
  assert prop_acc.status == "accepted"
  govsnap2 = must_ok_cp(read_governance_snapshot(files.read_only, dbp, 40))
  assert govsnap2.users.size >= 2
  assert govsnap2.api_tokens.size == 1
  assert govsnap2.bridge_proposals.size == 1
end
