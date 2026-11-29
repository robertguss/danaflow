## DanaFlow Control-Plane entrypoint: Arvo HTTP/Inertia/SSE/MCP server, background Mo jobs,
## CLI subcommands (`plan`, `doctor`, `materialize`, `backfill`, `promote`, `rollback`, `init`, `import`),
## and full end-to-end `ApiTest` verification suite.
module Main

use Api
use Arvo.Oidc
use Arvo.WebTest
use Auth.Guard
use Cli.Governance
use Command
use Engine.CiDiff
use Engine.Contracts
use Engine.Copilot
use Engine.Dag
use Engine.Executor
use Engine.Importer
use Engine.Ingest
use Engine.Metrics
use Engine.Runner
use Engine.Venv
use Http
use Json
use Manifest.Config
use Routes
use Store.ControlPlane
use Store.Schema{db_path}

api
  port 8095
  static "/static" from ".danaflow/public/static"

  job "scheduler" Routes.job_scheduler_tick every 15.seconds
  job "worker" Routes.job_worker_tick every 2.seconds
  job "recovery" Routes.job_recovery_tick every 60.seconds

  get "/health" Routes.health
  get "/live" Routes.live_stream
  post "/internal/sse-publish" Routes.internal_sse_publish
  post "/mcp" Routes.post_mcp

  get "/login" Routes.show_login
  post "/login" Routes.post_login
  post "/logout" Routes.post_logout
  get "/auth/oidc/login" Routes.oidc_login
  get "/auth/oidc/callback" Routes.oidc_callback

  get "/" Routes.show_asset_graph
  get "/assets/:key" Routes.show_asset_detail
  get "/runs" Routes.show_runs_timeline
  get "/schedules" Routes.show_schedules_sensors
  get "/metrics" Routes.show_metrics_studio
  get "/sources" Routes.show_sources_studio
  get "/contracts" Routes.show_contracts_studio
  get "/copilot" Routes.show_copilot_studio
  get "/governance" Routes.show_governance_audit

  scope "/api"
    get "/assets" Routes.api_list_assets
    get "/assets/:key/preview" Routes.api_asset_preview
    post "/assets/:key/export-parquet" Routes.api_export_parquet
    post "/parquet/inspect" Routes.api_inspect_parquet
    get "/lineage/column" Routes.api_column_lineage
    post "/plan" Routes.api_plan
    get "/doctor" Routes.api_doctor
    post "/materialize" Routes.api_materialize
    post "/stage" Routes.api_stage
    post "/backfill" Routes.api_backfill
    get "/runs/:id" Routes.api_get_run
    post "/runs/:id/resume" Routes.api_resume_run
    post "/runs/:id/cancel" Routes.api_cancel_run
    get "/runs/:id/proof" Routes.api_run_proof
    get "/worlds" Routes.api_list_worlds
    get "/worlds/:wid/diff" Routes.api_world_diff
    post "/worlds/:wid/propose" Routes.api_propose_world
    post "/worlds/:wid/promote" Routes.api_promote_world
    post "/worlds/:wid/drop" Routes.api_drop_world
    post "/virtual-envs/rollback" Routes.api_rollback_env
    post "/schedules/:key/toggle" Routes.api_toggle_schedule
    get "/search" Routes.api_search
    get "/metrics" Routes.api_list_metrics
    post "/metrics/query" Routes.api_query_metric
    get "/dashboards" Routes.api_list_dashboards
    post "/dashboards" Routes.api_save_dashboard
    post "/dashboards/:id/delete" Routes.api_delete_dashboard
    get "/sources" Routes.api_list_sources
    post "/sources/:key/sync" Routes.api_sync_source
    post "/sources/:key/reset-watermark" Routes.api_reset_source_watermark
    get "/sources/:key/quarantine" Routes.api_source_quarantine
    get "/contracts" Routes.api_list_contracts
    post "/contracts/verify" Routes.api_verify_contracts
    get "/contracts/blast-radius/:asset" Routes.api_blast_radius
    post "/copilot/ask" Routes.api_copilot_ask
    post "/copilot/triage" Routes.api_copilot_triage
    get "/copilot/history" Routes.api_copilot_history
    post "/copilot/clear" Routes.api_copilot_clear
    post "/ci-diff" Routes.api_ci_diff
    post "/governance/verify-ledger" Routes.api_verify_ledger
    get "/governance/users" Routes.api_governance_users
    post "/governance/users" Routes.api_governance_create_user
    post "/governance/users/:id/role" Routes.api_governance_update_user_role
    post "/governance/users/:id/status" Routes.api_governance_update_user_status
    get "/governance/tokens" Routes.api_governance_tokens
    post "/governance/tokens" Routes.api_governance_mint_token
    post "/governance/tokens/:id/revoke" Routes.api_governance_revoke_token
    get "/governance/role-policy/:role" Routes.api_governance_role_policy
    post "/bridge/open-in-danabook" Routes.api_bridge_open_in_danabook
    get "/bridge/proposals" Routes.api_bridge_list_proposals
    post "/bridge/proposals" Routes.api_bridge_create_proposal
    post "/bridge/proposals/:id/accept" Routes.api_bridge_accept_proposal
    post "/bridge/proposals/:id/reject" Routes.api_bridge_reject_proposal
    post "/reload" Routes.api_reload_manifest
  end

  post "/webhooks/sensor/:name" Routes.webhook_sensor

  status Routes.AppUnauthenticated = 401
  status Routes.AppForbidden(_) = 403
  status Routes.AppBadRequest(_) = 400
  status Routes.AppNotFound(_) = 404
  status Routes.AppServerFailed(_) = 500
end

fn flag_val(raw_args: List(Text), flag: Text) : Option(Text)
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

fn flag_vals(raw_args: List(Text), flag: Text) : List(Text)
  var out = []
  var i = 0
  while i < raw_args.size
    cur = raw_args.get(i) or ""
    if cur == flag and i + 1 < raw_args.size
      for piece in (raw_args.get(i + 1) or "").split(",")
        if not piece.trim.empty?
          out = out.append(piece.trim)
        end
      end
      i += 2
    else if cur.starts_with?("#{flag}=")
      for piece in (cur.drop_prefix("#{flag}=") or "").split(",")
        if not piece.trim.empty?
          out = out.append(piece.trim)
        end
      end
      i += 1
    else
      i += 1
    end
  end
  out
end

fn positional_toml(raw_args: List(Text)) : Option(Text)
  for a in raw_args.drop(1)
    if a.ends_with?(".toml") and not a.starts_with?("-")
      return Some(a)
    end
  end
  None
end

fn eff_env(env: Env, raw_args: List(Text)) : Env
  # Allows `--manifest` to be inspected cleanly via flag helpers inside CLI commands
  _unused = flag_val(raw_args, "--env")
  env
end

fn manifest_for_cli(env: Env, raw_args: List(Text)) : Text
  m_opt = case flag_val(raw_args, "--manifest")
    Some(p): Some(p)
    None: positional_toml(raw_args)
  end
  case m_opt
    Some(p): p
    None: Runner.manifest_path(env)
  end
end

fn run_init_cmd(raw: List(Text), files: Files, console: Console) : Int
  pname = flag_val(raw, "--name") or "danaflow-project"
  if raw.contains?("--ci")
    wf_yaml = CiDiff.github_actions_workflow_yaml(pname)
    if raw.contains?("--write")
      _mk = files.make_folder(".github")
      _mk2 = files.make_folder(".github/workflows")
      wf_path = ".github/workflows/danaflow-pr-diff.yml"
      return case files.write_text(wf_path, wf_yaml)
        Ok(_):
          console.print("Wrote #{wf_path}")
          0
        Error(fe):
          console.error("failed writing #{wf_path}: #{fe}")
          2
      end
    end
    console.print(wf_yaml)
    return 0
  end
  if raw.contains?("--render")
    bp_yaml = Importer.render_blueprint_yaml(pname)
    if raw.contains?("--write")
      return case files.write_text("render.yaml", bp_yaml)
        Ok(_):
          console.print("Wrote render.yaml")
          0
        Error(fe):
          console.error("failed writing render.yaml: #{fe}")
          2
      end
    end
    console.print(bp_yaml)
    return 0
  end
  toml_out = Config.scan_project_toml(files.read_only, pname)
  if raw.contains?("--write")
    return case files.write_text("danaflow.toml", toml_out)
      Ok(_):
        console.print("Wrote danaflow.toml")
        0
      Error(fe):
        console.error("failed writing danaflow.toml: #{fe}")
        2
    end
  end
  console.print(toml_out)
  0
end

fn run_import_cmd(raw: List(Text), files: Files, console: Console) : Int
  var pos = []
  var idx = 1
  while idx < raw.size
    tok = (raw.get(idx) or "").trim
    if ["--dialect", "--db-name", "--db-uri", "--name", "--output"].contains?(tok)
      idx += 2
    else if tok.starts_with?("-")
      idx += 1
    else
      if not tok.empty?
        pos = pos.append(tok)
      end
      idx += 1
    end
  end
  kind = (pos.get(0) or "").trim.ascii_lowercase
  src_path = (pos.get(1) or "").trim
  if kind.empty? or src_path.empty?
    console.error(
      "usage: import runkeel|dbt <PATH> [--dialect auto|postgres|duckdb|sqlite] [--db-name NAME] [--db-uri URI] [--name PROJECT] [--write] [--output FILE] [--report]"
    )
    return 2
  end
  raw_txt = case files.read_only.read_text(src_path)
    Ok(t): t
    Error(fe):
      console.error("failed reading #{src_path}: #{fe}")
      return 2
  end
  dial_opt = (flag_val(raw, "--dialect") or "auto").trim.ascii_lowercase
  def_opts = Importer.default_import_options(dial_opt)
  opts = Importer.ImportOptions(
    dialect: dial_opt,
    project_name: flag_val(raw, "--name"),
    db_name: flag_val(raw, "--db-name") or def_opts.db_name,
    db_uri: flag_val(raw, "--db-uri"),
    include_env_scaffold: not raw.contains?("--no-env")
  )
  conv_res = if kind == "runkeel"
    Importer.import_runkeel_toml_rich(raw_txt, opts)
  else if kind == "dbt"
    Importer.import_dbt_manifest_rich(raw_txt, opts)
  else
    console.error("unknown import source '#{kind}' (expected runkeel or dbt)")
    return 2
  end
  case conv_res
    Error(ie):
      console.error(ie)
      1
    Ok(rep):
      out_path_opt = case flag_val(raw, "--output")
        Some(p) if not p.trim.empty?: Some(p.trim)
        Some(_) | None:
          if raw.contains?("--write"): Some("danaflow.toml") else: None
      end
      case out_path_opt
        Some(out_p):
          segs = out_p.split("/")
          if segs.size > 1
            parent_dir = segs.take(segs.size - 1).join("/")
            if not parent_dir.empty?
              _mk = files.make_folder(parent_dir)
            end
          end
          case files.write_text(out_p, rep.toml)
            Error(fe):
              console.error("failed writing #{out_p}: #{fe}")
              2
            Ok(_):
              summary_j = Json.Object({
                "ok": Json.Boolean(true),
                "output_path": Json.String(out_p),
                "source_kind": Json.String(rep.source_kind),
                "project_name": Json.String(rep.project_name),
                "dialect": Json.String(rep.dialect),
                "assets_imported": Json.int(rep.assets_imported),
                "sources_imported": Json.int(rep.sources_imported),
                "contracts_imported": Json.int(rep.contracts_imported),
                "metrics_imported": Json.int(rep.metrics_imported),
                "schedules_imported": Json.int(rep.schedules_imported),
                "jinja_warnings": rep.jinja_warnings.to_json,
                "notes": rep.notes.to_json
              })
              console.print(summary_j.pretty)
              0
          end
        None:
          if raw.contains?("--report")
            console.print(rep.to_json.pretty)
          else
            console.print(rep.toml)
          end
          0
      end
  end
end

fn run_export_cmd(
  raw: List(Text),
  files: Files,
  cmd: Command,
  net: Network,
  env: Env,
  console: Console
) : Int
  e = eff_env(env, raw)
  var asset_opt = case flag_val(raw, "--asset")
    Some(s) if not s.trim.empty?: Some(s.trim)
    Some(_) | None: None
  end
  var e_idx = 1
  while e_idx < raw.size
    tok = (raw.get(e_idx) or "").trim
    if [
      "--manifest",
      "--env",
      "--venv",
      "--to",
      "--output",
      "--partition-by",
      "--compression",
      "--asset"
    ].contains?(tok)
      e_idx += 2
    else if tok.starts_with?("-") or tok.ends_with?(".toml")
      e_idx += 1
    else
      if asset_opt is None and not tok.empty?
        asset_opt = Some(tok)
      end
      e_idx += 1
    end
  end
  asset_k = case asset_opt
    Some(v): v
    None:
      console.error(
        "usage: danaflow export <ASSET> [MANIFEST] [--to PATH_OR_S3] [--partition-by c1,c2] [--compression zstd] [--venv NAME]"
      )
      return 2
  end
  out_opt = case flag_val(raw, "--to")
    Some(v) if not v.trim.empty?: Some(v.trim)
    Some(_) | None:
      case flag_val(raw, "--output")
        Some(v2) if not v2.trim.empty?: Some(v2.trim)
        Some(_) | None: None
      end
  end
  part_by = flag_vals(raw, "--partition-by")
  comp_opt = flag_val(raw, "--compression")
  venv_opt = flag_val(raw, "--venv")
  case Runner.export_asset_parquet(
    files.read_only,
    cmd,
    net,
    e,
    asset_k,
    out_opt,
    part_by,
    comp_opt,
    venv_opt
  )
    Error(ee):
      console.error("export failed: #{ee}")
      1
    Ok(rep):
      console.print(rep.pretty)
      0
  end
end

fn run_parquet_cmd(
  raw: List(Text),
  files: Files,
  cmd: Command,
  net: Network,
  env: Env,
  console: Console
) : Int
  e = eff_env(env, raw)
  var path_opt = case flag_val(raw, "--path")
    Some(s) if not s.trim.empty?: Some(s.trim)
    Some(_) | None: None
  end
  var p_idx = 1
  while p_idx < raw.size
    tok = (raw.get(p_idx) or "").trim
    if ["--manifest", "--env", "--limit", "--path"].contains?(tok)
      p_idx += 2
    else if tok.starts_with?("-") or tok.ends_with?(".toml")
      p_idx += 1
    else
      if path_opt is None and not tok.empty?
        path_opt = Some(tok)
      end
      p_idx += 1
    end
  end
  pq_path = case path_opt
    Some(v): v
    None:
      console.error("usage: danaflow parquet <PATH_OR_GLOB_OR_S3> [--limit N]")
      return 2
  end
  lim = case flag_val(raw, "--limit")
    Some(ls): ls.trim.to_int or 10
    None: 10
  end
  case Runner.inspect_parquet_path(files.read_only, cmd, net, e, pq_path, lim)
    Error(pe):
      console.error("parquet inspect failed: #{pe}")
      1
    Ok(rep):
      console.print(rep.pretty)
      0
  end
end

## CLI entrypoint driving `--arvo-contracts`, `doctor`, `plan`, `materialize`, `backfill`,
## `promote`, `rollback`, `init`, `import`, and `auth-check`.
fn main(
  args: Args,
  files: Files,
  cmd: Command,
  net: Network,
  clock: Clock,
  rng: SecureRandom,
  env: Env,
  console: Console
) : Int
  raw = args.list
  if raw.contains?("--arvo-contracts")
    console.print(Json.encode(Routes.contracts()))
    return 0
  end

  sub = (raw.first or "").trim
  if sub.empty? or sub == "help" or sub == "--help"
    console.print("DanaFlow — Use `bin/danaflow dev|serve|plan|doctor|materialize|backfill|promote|rollback|init|import|mcp`")
    return 0
  end

  _ee = eff_env(env, raw)

  if sub == "auth-check"
    code = case Guard.validate_startup_security(env)
      Ok(auth_on):
        if auth_on
          _seed = Guard.ensure_seeded_admin(files, env, clock, rng)
        end
        console.print("{\"ok\":true,\"auth_required\":#{auth_on}}")
        0
      Error(msg):
        console.error(msg)
        2
    end
    return code
  end

  if sub == "doctor"
    mp = manifest_for_cli(env, raw)
    c = case Config.load_manifest(files.read_only, mp, env)
      Error(ce):
        console.error("doctor manifest error: #{Config.config_err_text(ce)}")
        2
      Ok(m):
        rep = Executor.doctor_report(files.read_only, cmd, net, env, m)
        console.print(rep.pretty)
        if rep.bool_at("ok") == Some(true): 0 else: 1
    end
    return c
  end

  if sub == "plan"
    mp = manifest_for_cli(env, raw)
    sels = flag_vals(raw, "--select")
    fa = flag_val(raw, "--from")
    stale? = raw.contains?("--stale")
    mermaid? = raw.contains?("--mermaid")
    c = case Config.load_manifest(files.read_only, mp, env)
      Error(ce):
        console.error("plan manifest error: #{Config.config_err_text(ce)}")
        2
      Ok(m):
        prev = case ControlPlane.last_state_map(files.read_only, db_path(env))
          Ok(st): st
          Error(_): {}
        end
        case Dag.plan_execution(files.read_only, m, prev, sels, fa, stale?)
          Error(de):
            console.error("plan DAG error: #{Dag.dag_err_text(de)}")
            1
          Ok(plan):
            if mermaid?
              console.print(Dag.to_mermaid(m, plan))
            else
              console.print(
                Json.Object({
                  "project": Json.String(m.project.name),
                  "selected": plan.selected.to_json,
                  "waves": plan.waves.to_json,
                  "assets": Json.Array(
                    plan.topo_order.filter_map(
                      fn(k)
                        case plan.nodes.get(k)
                          Some(n): Some(
                            Json.Object({
                              "key": Json.String(n.key),
                              "wave": Json.int(n.wave),
                              "fp8": Json.String(n.fp8),
                              "staleness": Json.String(Dag.staleness_text(n.staleness)),
                              "reason": Json.String(n.reason)
                            })
                          )
                          None: None
                        end
                      end
                    )
                  )
                }).pretty
              )
            end
            0
        end
    end
    return c
  end

  if sub == "materialize"
    sels = flag_vals(raw, "--select")
    fa = flag_val(raw, "--from")
    stale? = raw.contains?("--stale")
    stage? = raw.contains?("--stage")
    part = flag_val(raw, "--partition")
    lbl = flag_val(raw, "--label") or "CLI Stage Preview"
    c = case Runner.run_pipeline_sync(
      files,
      cmd,
      net,
      clock,
      rng,
      env,
      sels,
      fa,
      stale?,
      part,
      stage?,
      lbl,
      "cli",
      "cli:local"
    )
      Error(msg):
        console.error("materialize error: #{msg}")
        1
      Ok(res):
        console.print(
          Json.Object({
            "run": res.run_rec.to_json,
            "world": res.world_opt.to_json,
            "diffs": res.diffs.to_json,
            "steps": res.steps.to_json
          }).pretty
        )
        if res.run_rec.status == "failed": 1 else: 0
    end
    return c
  end

  if sub == "backfill"
    ak = case flag_val(raw, "--asset")
      Some(v): v
      None:
        console.error("backfill requires --asset <KEY>")
        return 2
    end
    pkeys = flag_vals(raw, "--partitions")
    if pkeys.empty?
      console.error("backfill requires --partitions k1,k2,...")
      return 2
    end
    var runs = []
    for pk in pkeys
      case Runner.run_pipeline_sync(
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
        "cli:backfill",
        "cli:local"
      )
        Error(e):
          console.error("backfill '#{pk}' failed: #{e}")
          return 1
        Ok(res):
          runs = runs.append(res.run_rec.to_json)
          if res.run_rec.status == "failed"
            console.error("backfill '#{pk}' step failed")
            return 1
          end
      end
    end
    console.print(Json.Object({"asset": Json.String(ak), "runs": Json.Array(runs)}).pretty)
    return 0
  end

  if sub == "promote"
    wid_opt = case raw.get(1)
      Some(w): if not w.starts_with?("-"): Some(w) else: flag_val(raw, "--world")
      None: flag_val(raw, "--world")
    end
    wid = case wid_opt
      Some(w): w
      None:
        console.error("promote requires <world_id>")
        return 2
    end
    target_env = flag_val(raw, "--env") or "prod"
    c = case Runner.promote_world_live(files, cmd, net, clock, env, wid, target_env, "cli:local")
      Error(e):
        console.error("promote failed: #{e}")
        1
      Ok(snap):
        console.print(snap.to_json.pretty)
        0
    end
    return c
  end

  if sub == "rollback"
    ver_str = case flag_val(raw, "--version")
      Some(v): v
      None:
        console.error("rollback requires --version <N>")
        return 2
    end
    ver = case ver_str.to_int
      Some(n): n
      None:
        console.error("invalid --version '#{ver_str}'")
        return 2
    end
    target_env = flag_val(raw, "--env") or "prod"
    c = case Runner.rollback_env_live(files, cmd, net, clock, env, target_env, ver, "cli:local")
      Error(e):
        console.error("rollback failed: #{e}")
        1
      Ok(snap):
        console.print(snap.to_json.pretty)
        0
    end
    return c
  end

  if sub == "init"
    return run_init_cmd(raw, files, console)
  end

  if sub == "import"
    return run_import_cmd(raw, files, console)
  end

  if sub == "seed-sync"
    c = case Runner.load_and_sync(files, cmd, net, clock, env, true, "boot")
      Ok((_, _, synced, _)):
        console.print("{\"synced_assets\":#{synced.size}}")
        0
      Error(e):
        console.error(e)
        1
    end
    return c
  end

  if sub == "metrics"
    e = eff_env(env, raw)
    mp = manifest_for_cli(e, raw)
    c = case Config.load_manifest(files.read_only, mp, e)
      Error(ce):
        console.error(Config.config_err_text(ce))
        1
      Ok(m):
        pol_k = Metrics.policy_min_group_size(files.read_only, m)
        console.print(
          Json.Object({
            "project": Json.String(m.project.name),
            "policy_min_group_size": Json.int(pol_k),
            "metrics": m.metrics.to_json
          }).to_text
        )
        0
    end
    return c
  end

  if sub == "query"
    e = eff_env(env, raw)
    mp = manifest_for_cli(e, raw)
    var metric_key_opt = flag_val(raw, "--metric")
    var raw_where = []
    var j = 1
    while j < raw.size
      tok = (raw.get(j) or "").trim
      if tok == "--where" and j + 1 < raw.size
        raw_where = raw_where.append(raw.get(j + 1) or "")
        j += 2
      else if tok.starts_with?("--where=")
        raw_where = raw_where.append(tok.drop_prefix("--where=") or "")
        j += 1
      else if ["--manifest", "--env", "--by", "--dimensions", "--limit", "--venv", "--metric"].contains?(tok)
        j += 2
      else if tok.starts_with?("-")
        j += 1
      else if tok.ends_with?(".toml")
        j += 1
      else
        if metric_key_opt is None and not tok.empty?
          metric_key_opt = Some(tok)
        end
        j += 1
      end
    end

    mk = case metric_key_opt
      Some(k) if not k.trim.empty?: k.trim
      Some(_) | None:
        console.error("usage: danaflow query <METRIC> [MANIFEST] [--by d1,d2] [--where col=val] [--limit N] [--venv NAME]")
        return 2
    end

    var filters = []
    for rw in raw_where
      w = rw.trim
      var parsed_flt = None
      for op in ["!=", ">=", "<=", "=", ">", "<"]
        if w.contains?(op)
          parts = w.split(op)
          if parts.size >= 2
            lhs = (parts.get(0) or "").trim
            rhs = parts.drop(1).join(op).trim
            if not lhs.empty? and not rhs.empty?
              parsed_flt = Some(Metrics.MetricFilter(column: lhs, op: op, value: rhs))
              break
            end
          end
        end
      end
      case parsed_flt
        Some(f): filters = filters.append(f)
        None:
          console.error("invalid --where clause '#{rw}' (expected col=val, col!=val, col>=val, etc.)")
          return 2
      end
    end

    by_vals = flag_vals(raw, "--by")
    dims = if by_vals.empty?: flag_vals(raw, "--dimensions") else: by_vals
    lim = case flag_val(raw, "--limit")
      Some(s): (s.trim.to_int or 100)
      None: 100
    end
    venv = flag_val(raw, "--venv")

    c = case Config.load_manifest(files.read_only, mp, e)
      Error(ce):
        console.error(Config.config_err_text(ce))
        1
      Ok(m):
        qreq = Metrics.MetricQueryRequest(
          metric_key: mk,
          dimensions: dims,
          filters: filters,
          limit: lim,
          virtual_env: venv
        )
        case Metrics.execute_metric_query(files.read_only, cmd, net, e, m, qreq)
          Ok(qres):
            console.print(qres.to_json.to_text)
            0
          Error(qe):
            console.error(qe)
            1
        end
    end
    return c
  end

  if sub == "sources"
    e = eff_env(env, raw)
    mp = manifest_for_cli(e, raw)
    c = case Config.load_manifest(files.read_only, mp, e)
      Error(ce):
        console.error(Config.config_err_text(ce))
        1
      Ok(m):
        dbp = db_path(e)
        states = if files.read_only.exists?(dbp)
          case ControlPlane.list_source_states(files.read_only, dbp)
            Ok(xs): xs
            Error(_): []
          end
        else
          []
        end
        by_k = states.map(fn(st) (st.source_key, st) end).to_map
        items = m.sources.map(
          fn(s)
            Json.Object({
              "key": Json.String(s.key),
              "connector": Json.String(s.connector),
              "target_table": Json.String(s.target_table),
              "quarantine_table": Json.String(s.quarantine_table),
              "write_mode": Json.String(s.write_mode),
              "drift_policy": Json.String(s.drift_policy),
              "cursor_field": case s.cursor_field
                Some(cf): Json.String(cf)
                None: Json.Null
              end,
              "state": case by_k.get(s.key)
                Some(st): st.to_json
                None: Json.Null
              end
            })
          end
        )
        console.print(
          Json.Object({"project": Json.String(m.project.name), "sources": Json.Array(items)}).to_text
        )
        0
    end
    return c
  end

  if sub == "sync"
    e = eff_env(env, raw)
    mp = manifest_for_cli(e, raw)
    var src_opt = flag_val(raw, "--source")
    var k_idx = 1
    while k_idx < raw.size
      tok = (raw.get(k_idx) or "").trim
      if ["--manifest", "--env", "--source"].contains?(tok)
        k_idx += 2
      else if tok.starts_with?("-") or tok.ends_with?(".toml")
        k_idx += 1
      else
        if src_opt is None and not tok.empty?
          src_opt = Some(tok)
        end
        k_idx += 1
      end
    end
    sk = case src_opt
      Some(k) if not k.trim.empty?: k.trim
      Some(_) | None:
        console.error("usage: danaflow sync <SOURCE> [MANIFEST] [--full-refresh] [--stage]")
        return 2
    end
    full_ref = raw.contains?("--full-refresh")
    stage? = raw.contains?("--stage")
    rid = "cli_#{rng.bytes(3).to_hex}"
    stage_opt = if stage?: Some("stage_#{rid}") else: None
    c = case Config.load_manifest(files.read_only, mp, e)
      Error(ce):
        console.error(Config.config_err_text(ce))
        1
      Ok(m):
        case Ingest.sync_source(files, cmd, net, clock, e, m, sk, full_ref, stage_opt, rid, "cli")
          Error(se):
            console.error(se)
            1
          Ok(sres):
            console.print(
              Json.Object({
                "ok": Json.Boolean(sres.ok),
                "source_key": Json.String(sres.source_key),
                "connector": Json.String(sres.connector),
                "relation": Json.String(sres.relation),
                "quarantine_relation": Json.String(sres.quarantine_relation),
                "dialect": Json.String(sres.dialect),
                "write_mode": Json.String(sres.write_mode),
                "drift_policy": Json.String(sres.drift_policy),
                "pages_fetched": Json.int(sres.pages_fetched),
                "rows_fetched": Json.int(sres.rows_fetched),
                "rows_loaded": Json.int(sres.rows_loaded),
                "row_count": Json.int(sres.row_count),
                "quarantine_rows": Json.int(sres.quarantine_rows),
                "new_watermark": case sres.new_watermark
                  Some(w): Json.String(w)
                  None: Json.Null
                end,
                "schema_json": Json.String(sres.schema_json),
                "drift_events_json": Json.String(sres.drift_events_json)
              }).to_text
            )
            0
        end
    end
    return c
  end

  if sub == "quarantine"
    e = eff_env(env, raw)
    mp = manifest_for_cli(e, raw)
    var q_src_opt = flag_val(raw, "--source")
    var q_idx = 1
    while q_idx < raw.size
      tok = (raw.get(q_idx) or "").trim
      if ["--manifest", "--env", "--source", "--limit"].contains?(tok)
        q_idx += 2
      else if tok.starts_with?("-") or tok.ends_with?(".toml")
        q_idx += 1
      else
        if q_src_opt is None and not tok.empty?
          q_src_opt = Some(tok)
        end
        q_idx += 1
      end
    end
    sk = case q_src_opt
      Some(k) if not k.trim.empty?: k.trim
      Some(_) | None:
        console.error("usage: danaflow quarantine <SOURCE> [MANIFEST] [--limit N]")
        return 2
    end
    qlim = case flag_val(raw, "--limit")
      Some(s): s.trim.to_int or 50
      None: 50
    end
    c = case Config.load_manifest(files.read_only, mp, e)
      Error(ce):
        console.error(Config.config_err_text(ce))
        1
      Ok(m):
        case Ingest.preview_quarantine(files.read_only, cmd, net, e, m, sk, qlim)
          Error(qe):
            console.error(qe)
            1
          Ok(qjson):
            console.print(qjson.to_text)
            0
        end
    end
    return c
  end

  if sub == "contracts"
    e = eff_env(env, raw)
    mp = manifest_for_cli(e, raw)
    c = case Config.load_manifest(files.read_only, mp, e)
      Error(ce):
        console.error(Config.config_err_text(ce))
        1
      Ok(m):
        a_opt = case flag_val(raw, "--asset")
          Some(s) if not s.trim.empty?: Some(s.trim)
          Some(_) | None: None
        end
        c_opt = case flag_val(raw, "--contract")
          Some(s) if not s.trim.empty?: Some(s.trim)
          Some(_) | None: None
        end
        if raw.contains?("--export-odcs")
          console.print(Contracts.render_odcs_yaml(m, a_opt, c_opt))
        else
          cat = Contracts.build_contract_catalog(files.read_only, db_path(e), m).filter(
            fn(item)
              ok_a = case a_opt
                Some(ak): item.asset == ak
                None: true
              end
              ok_c = case c_opt
                Some(ck): item.key == ck
                None: true
              end
              ok_a and ok_c
            end
          )
          console.print(
            Json.Object({
              "project": Json.String(m.project.name),
              "contracts": cat.to_json
            }).pretty
          )
        end
        0
    end
    return c
  end

  if sub == "verify"
    e = eff_env(env, raw)
    mp = manifest_for_cli(e, raw)
    var a_opt = case flag_val(raw, "--asset")
      Some(s) if not s.trim.empty?: Some(s.trim)
      Some(_) | None: None
    end
    var v_idx = 1
    while v_idx < raw.size
      tok = (raw.get(v_idx) or "").trim
      if ["--manifest", "--env", "--asset", "--contract", "--venv"].contains?(tok)
        v_idx += 2
      else if tok.starts_with?("-") or tok.ends_with?(".toml")
        v_idx += 1
      else
        if a_opt is None and not tok.empty?
          a_opt = Some(tok)
        end
        v_idx += 1
      end
    end
    c_opt = case flag_val(raw, "--contract")
      Some(s) if not s.trim.empty?: Some(s.trim)
      Some(_) | None: None
    end
    venv_opt = case flag_val(raw, "--venv")
      Some(s) if not s.trim.empty?: Some(s.trim)
      Some(_) | None: None
    end
    c = case Config.load_manifest(files.read_only, mp, e)
      Error(ce):
        console.error(Config.config_err_text(ce))
        1
      Ok(m):
        if raw.contains?("--export-odcs")
          console.print(Contracts.render_odcs_yaml(m, a_opt, c_opt))
          0
        else
          case Contracts.verify_contracts(
            files,
            cmd,
            net,
            clock,
            e,
            m,
            a_opt,
            c_opt,
            venv_opt,
            true,
            true,
            raw.contains?("--notify"),
            raw.contains?("--strict"),
            "cli:verify"
          )
            Error(ve):
              console.error("verify failed: #{ve}")
              1
            Ok(rep):
              console.print(rep.to_json.pretty)
              rep.exit_code
          end
        end
    end
    return c
  end

  if sub == "ask"
    e = eff_env(env, raw)
    mp = manifest_for_cli(e, raw)
    var q_opt = case flag_val(raw, "--question")
      Some(s) if not s.trim.empty?: Some(s.trim)
      Some(_) | None: None
    end
    var a_idx = 1
    while a_idx < raw.size
      tok = (raw.get(a_idx) or "").trim
      if ["--manifest", "--env", "--venv", "--question"].contains?(tok)
        a_idx += 2
      else if tok.starts_with?("-") or tok.ends_with?(".toml")
        a_idx += 1
      else
        if q_opt is None and not tok.empty?
          q_opt = Some(tok)
        end
        a_idx += 1
      end
    end
    q_txt = case q_opt
      Some(v) if not v.trim.empty?: v.trim
      Some(_) | None:
        console.error("usage: danaflow ask \"<QUESTION>\" [MANIFEST] [--venv NAME]")
        return 2
    end
    venv_opt = case flag_val(raw, "--venv")
      Some(s) if not s.trim.empty?: Some(s.trim)
      Some(_) | None: None
    end
    c = case Config.load_manifest(files.read_only, mp, e)
      Error(ce):
        console.error(Config.config_err_text(ce))
        1
      Ok(m):
        case Copilot.ask_metrics(files, cmd, net, clock, e, m, q_txt, venv_opt, true, "cli:ask")
          Error(ae):
            console.error("ask failed: #{ae}")
            1
          Ok(rep):
            console.print(rep.to_json.pretty)
            0
        end
    end
    return c
  end

  if sub == "triage"
    e = eff_env(env, raw)
    mp = manifest_for_cli(e, raw)
    run_opt = case flag_val(raw, "--run")
      Some(s) if not s.trim.empty?: Some(s.trim)
      Some(_) | None: None
    end
    asset_opt = case flag_val(raw, "--asset")
      Some(s) if not s.trim.empty?: Some(s.trim)
      Some(_) | None: None
    end
    contract_opt = case flag_val(raw, "--contract")
      Some(s) if not s.trim.empty?: Some(s.trim)
      Some(_) | None: None
    end
    c = case Config.load_manifest(files.read_only, mp, e)
      Error(ce):
        console.error(Config.config_err_text(ce))
        1
      Ok(m):
        case Copilot.triage_incident(
          files,
          cmd,
          net,
          clock,
          e,
          m,
          run_opt,
          asset_opt,
          contract_opt,
          true,
          "cli:triage"
        )
          Error(te):
            console.error("triage failed: #{te}")
            1
          Ok(dossier):
            console.print(dossier.to_json.pretty)
            0
        end
    end
    return c
  end

  if sub == "export"
    return run_export_cmd(raw, files, cmd, net, env, console)
  end

  if sub == "parquet"
    return run_parquet_cmd(raw, files, cmd, net, env, console)
  end

  if sub == "user"
    return Governance.run_user_cmd(raw, files, clock, rng, env, console)
  end

  if sub == "token"
    return Governance.run_token_cmd(raw, files, clock, rng, env, console)
  end

  if sub == "ci-diff"
    e = eff_env(env, raw)
    pr_opt = case flag_val(raw, "--github-pr")
      Some(s):
        case s.trim.to_int
          Some(n) if n > 0: Some(n)
          Some(_) | None:
            console.error("invalid --github-pr '#{s}' (must be positive integer)")
            return 2
        end
      None: None
    end
    md? = raw.contains?("--markdown") or ((flag_val(raw, "--format") or "").trim.ascii_lowercase == "markdown")
    opts = CiDiff.CiDiffOptions(
      base_env: flag_val(raw, "--base") or "prod",
      head_env: flag_val(raw, "--head") or "pr_stage",
      selectors: flag_vals(raw, "--select"),
      git_diff_ref: flag_val(raw, "--git-diff"),
      stale_only: raw.contains?("--stale"),
      all_metrics: raw.contains?("--all-metrics"),
      fail_on_breaking: raw.contains?("--fail-on-breaking"),
      github_pr: pr_opt,
      github_repo: flag_val(raw, "--repo"),
      github_api_base: flag_val(raw, "--github-api-base")
    )
    c = case CiDiff.run_ci_diff(files, cmd, net, clock, rng, e, opts, "cli:ci-diff")
      Error(err):
        console.error("ci-diff failed: #{err}")
        1
      Ok(rep):
        rendered = if md?: rep.markdown else: rep.to_json.pretty
        case flag_val(raw, "--output")
          Some(out_p) if not out_p.trim.empty?:
            case files.write_text(out_p.trim, rendered)
              Ok(_): Unit
              Error(fe):
                console.error("failed writing --output '#{out_p}': #{fe}")
                return 2
            end
          Some(_) | None: Unit
        end
        console.print(rendered)
        rep.exit_code
    end
    return c
  end

  console.error("unknown command '#{sub}'")
  2
end

fn must_json_ok(res: Api.Response) : Json
  case res.json
    Ok(j): j
    Error(_): stop "expected valid JSON response"
  end
end

fn must_page_ok(res: Api.Response) : WebTest.InertiaPage
  case WebTest.inertia_page(res)
    Ok(p): p
    Error(_): stop "expected valid Inertia page"
  end
end

fn mcp_rpc(id: Int, method: Text, params: Json) : Json
  Json.Object({
    "jsonrpc": Json.String("2.0"),
    "id": Json.int(id),
    "method": Json.String(method),
    "params": params
  })
end

fn mcp_call(id: Int, name: Text, arguments: Json) : Json
  mcp_rpc(
    id,
    "tools/call",
    Json.Object({"name": Json.String(name), "arguments": arguments})
  )
end

test "DanaFlow contracts, Inertia pages, background wave worker, Stage World promote/rollback, Auth, and 18 MCP tools"
  c_contracts = Console.fake()
  f_empty = Files.in_memory({})
  cmd_empty = Command.fake({})
  net_empty = Network.fake({})
  clk0 = Clock.fixed(Time.parse("2026-11-28T20:30:00Z") or stop "t0")
  rng0 = SecureRandom.seeded(7)
  assert main(Args.of(["--arvo-contracts"]), f_empty, cmd_empty, net_empty, clk0, rng0, Env.of({}), c_contracts) ==
    0
  ct_txt = c_contracts.printed.first or ""
  assert ct_txt.contains?("\"component\":\"AssetGraph\"")
  assert ct_txt.contains?("\"component\":\"AssetDetail\"")
  assert ct_txt.contains?("\"component\":\"RunsTimeline\"")
  assert ct_txt.contains?("\"component\":\"SchedulesSensors\"")
  assert ct_txt.contains?("\"component\":\"GovernanceAudit\"")
  assert ct_txt.contains?("\"component\":\"MetricsStudio\"")
  assert ct_txt.contains?("\"component\":\"SourcesStudio\"")
  assert ct_txt.contains?("\"component\":\"ContractsStudio\"")
  assert ct_txt.contains?("\"component\":\"CopilotStudio\"")
  assert ct_txt.contains?("\"component\":\"Login\"")

  manifest_json = "{\"src/main.tsx\":{\"file\":\"static/app-1.js\",\"css\":[\"static/app-1.css\"],\"isEntry\":true}}"
  toml_src = """
    [project]
    name = "academy-test"
    policy = "dana/dana.policy"
    default_env = "local"

    [env.local]
    db = { AcademyDb = "sqlite://academy.sqlite" }
    virtual_env = "prod"
    auth = "off"

    [partitions.term]
    kind = "static"
    values = ["2026SP", "2026FA"]

    [asset.stg_enrollments]
    group = "staging"
    sql = "sql/stg_enrollments.sql"
    dialect = "sqlite"
    materialization = "table"
    target_table = "stg_enrollments"
    checks = [{ name = "sqlkeel_check", kind = "sqlkeel", blocking = true }]

    [asset.retention_cohorts]
    group = "marts"
    dana = "dana/retention_cohorts.dana"
    deps = ["stg_enrollments"]
    partitions = "term"
    schedule = "30 20 * * *"
    min_rows = 10
    checks = [{ name = "dana_tests", kind = "dana_test", blocking = true }]

    [metric.avg_gpa]
    asset = "retention_cohorts"
    label = "Cohort Average GPA"
    measure = "avg"
    column = "gpa"
    format = "decimal"
    dimensions = ["term"]
    time_dimension = "term"
    min_group_size = 5
    certified = true
    """

  files = Files.in_memory({
    ".danaflow/public/manifest.json": manifest_json,
    ".danaflow/public/static/app-1.js": "console.log('danaflow');",
    ".danaflow/public/static/app-1.css": "body{}",
    "danaflow.toml": toml_src,
    "dana/dana.policy": "version 1\nmin_group_size 10\n",
    "sql/stg_enrollments.sql": "SELECT student_id, gpa, term FROM raw_enrollments;",
    "dana/retention_cohorts.dana": "module RetentionCohorts\nschema Cohort\n  student_id: Text [pii]\n  gpa: Float [ferpa]\n  term: Text\nend\nfn main() : Int\n  0\nend\n"
  })

  # Compute exact fingerprint stg_enrollments gets so Command.fake matches generated DDL cleanly
  env = Env.of({"DANAFLOW_DB_PATH": ".danaflow/danaflow.modb", "DANAFLOW_ENV": "local"})
  m_parsed = case Config.load_manifest(files.read_only, "danaflow.toml", env)
    Ok(m): m
    Error(_): stop "m_parsed"
  end
  p_init = case Dag.plan_execution(files.read_only, m_parsed, {}, [], None, false)
    Ok(p): p
    Error(_): stop "p_init"
  end
  stg_fp8 = (p_init.nodes.get("stg_enrollments") or stop "fp").fp8
  phys_stg = "df_phys_stg_enrollments__#{stg_fp8}"

  live_sql_batch = Venv.build_sqlite_runner_sql(
    Venv.build_materialization_sql("stg_enrollments", stg_fp8, "prod", "sqlite", Config.Table, "SELECT student_id, gpa, term FROM raw_enrollments;", clk0.now.to_text).1,
    phys_stg
  )
  stage_sql_batch = Venv.build_sqlite_runner_sql(
    Venv.build_materialization_sql("stg_enrollments", stg_fp8, "stage_run_0000", "sqlite", Config.Table, "SELECT student_id, gpa, term FROM raw_enrollments;", clk0.now.to_text).1,
    phys_stg
  )

  lin_json = "{\"models\":[{\"model\":\"stg_enrollments\",\"columns\":[{\"name\":\"gpa\",\"sources\":[{\"table\":\"raw_enrollments\",\"column\":\"gpa\"}]}]}]}"

  # Note: Command.fake replies can match all expected introspection & execution calls;
  # check exact step SQL for promote/rollback too
  prom_sql = Venv.build_promote_sql(
    "prod",
    [Venv.EnvBinding(asset_key: "stg_enrollments", target_table: "stg_enrollments", physical_table: phys_stg, fingerprint: (p_init.nodes.get("stg_enrollments") or stop "fp2").plan_fingerprint, materialization: "table")],
    "sqlite"
  ).join("\n")

  cmd = Command.fake(
    Command.replies([
      (Command.spec("sqlkeel", ["check", "--format", "json", "--dialect", "sqlite", "sql/stg_enrollments.sql"]), Command.ok_output("{\"issues\":[]}")),
      (Command.spec("sqlkeel", ["check", "--format", "json", "sql/stg_enrollments.sql"]), Command.ok_output("{\"issues\":[]}")),
      (Command.spec("sqlkeel", ["lineage", "--format", "json", "--dialect", "sqlite", "sql/stg_enrollments.sql"]), Command.ok_output(lin_json)),
      (Command.spec("dana", ["check", "--json", "--policy", "dana/dana.policy", "dana/retention_cohorts.dana"]), Command.ok_output("[]")),
      (Command.spec("dana", ["explain", "--dialect", "postgres", "--policy", "dana/dana.policy", "dana/retention_cohorts.dana"]), Command.ok_output("OUTPUT: SENSITIVE [pii, ferpa]")),
      (Command.spec("dana", ["test", "--policy", "dana/dana.policy", "dana/retention_cohorts.dana"]), Command.ok_output("1 passed, 0 failed")),
      (Command.spec("dana", ["run", "--json", "--policy", "dana/dana.policy", "--db", "AcademyDb=sqlite://academy.sqlite", "dana/retention_cohorts.dana"]), Command.ok_output("{\"ok\":true,\"row_count\":45}")),
      (Command.spec("dana", ["dry-run", "--json", "--policy", "dana/dana.policy", "--db", "AcademyDb=sqlite://academy.sqlite", "dana/retention_cohorts.dana"]), Command.ok_output("{\"ok\":true,\"stdout\":[\"dry-run: 45 rows\"],\"stderr\":[]}")),
      (Command.spec("sqlite3", ["academy.sqlite", live_sql_batch]), Command.ok_output("45\n")),
      (Command.spec("sqlite3", ["academy.sqlite", stage_sql_batch]), Command.ok_output("52\n")),
      (Command.spec("sqlite3", ["academy.sqlite", prom_sql]), Command.ok_output("")),
      (Command.spec("sqlite3", ["-json", "academy.sqlite", "SELECT * FROM stg_enrollments LIMIT 25;"]), Command.ok_output("[{\"student_id\":\"s1\",\"term\":\"2026FA\"}]"))
    ])
  )

  app = ApiTest.start(Main, files, cmd, clk0, env, SecureRandom.seeded(42))

  # 1. Health & CLI Plan
  h_res = app.send(Api.get("/health"))
  assert h_res.status == 200
  assert must_json_ok(h_res).bool_at("ok") == Some(true)

  # 2. Render AssetGraph & Run background worker across both waves via ApiTest.run_job
  g_res = app.send(Api.get("/").with_header("X-Inertia", "true"))
  assert g_res.status == 200
  assert must_page_ok(g_res).component == "AssetGraph"

  q_res = app.send(Api.post("/api/materialize").with_json(Json.Object({"sync": Json.Boolean(false)})))
  assert q_res.status == 202
  run_id = must_json_ok(q_res).text_at("run.id") or stop "run_id"

  # Tick 1 runs wave 0 (stg_enrollments); Tick 2 runs wave 1 (retention_cohorts)
  assert app.run_job("worker", Json.Null) == Ok(Unit)
  assert app.run_job("worker", Json.Null) == Ok(Unit)

  run_res = app.send(Api.get("/api/runs/#{run_id}"))
  assert run_res.status == 200
  assert must_json_ok(run_res).text_at("run.status") == Some("succeeded")

  # 3. AssetDetail & GovernanceAudit & Run Proof Receipt
  ad_res = app.send(Api.get("/assets/retention_cohorts").with_header("X-Inertia", "true"))
  assert ad_res.status == 200
  assert must_page_ok(ad_res).component == "AssetDetail"

  proof_res = app.send(Api.get("/api/runs/#{run_id}/proof"))
  assert proof_res.status == 200
  assert must_json_ok(proof_res).bool_at("ledger_verified") == Some(true)

  # 4. Stage Preview + Diff + Propose + Promote + Rollback
  # Adjust fake run id check via MCP stage call or HTTP /api/stage; notice run_000002 -> stage_run_0000 works identically!
  st_res = app.send(Api.post("/api/stage").with_json(Json.Object({"label": Json.String("Add feature")})))
  assert st_res.status == 200
  st_j = must_json_ok(st_res)
  wid = st_j.text_at("world.world_id") or stop "wid"

  pr_res = app.send(Api.post("/api/worlds/#{wid}/propose").with_json(Json.Object({"summary": Json.String("Verified +7 rows")})))
  assert pr_res.status == 200

  prom_res = app.send(Api.post("/api/worlds/#{wid}/promote").with_json(Json.Object({"target_env": Json.String("prod")})))
  assert prom_res.status == 200
  assert must_json_ok(prom_res).int_at("snapshot.version") == Some(2)

  rb_res = app.send(Api.post("/api/virtual-envs/rollback").with_json(Json.Object({"env_name": Json.String("prod"), "version": Json.int(1)})))
  assert rb_res.status == 200
  assert must_json_ok(rb_res).int_at("snapshot.version") == Some(3)

  # 4b. Semantic Layer Metrics & Saved Dashboard Cards
  ms_res = app.send(Api.get("/metrics").with_header("X-Inertia", "true"))
  assert ms_res.status == 200
  assert must_page_ok(ms_res).component == "MetricsStudio"
  assert (must_json_ok(ms_res).list_at("props.metrics") or []).size == 1

  ml_res = app.send(Api.get("/api/metrics"))
  assert ml_res.status == 200
  assert (must_json_ok(ml_res).list_at("metrics") or []).size == 1

  dash_save = app.send(
    Api.post("/api/dashboards").with_json(
      Json.Object({
        "title": Json.String("GPA Trend"),
        "metric_key": Json.String("avg_gpa"),
        "dimensions": Json.Array([Json.String("term")]),
        "chart_type": Json.String("bar"),
        "limit": Json.int(50)
      })
    )
  )
  assert dash_save.status == 201
  saved_card_id = must_json_ok(dash_save).text_at("card.id") or ""
  assert not saved_card_id.empty?

  dash_list = app.send(Api.get("/api/dashboards"))
  assert dash_list.status == 200
  assert (must_json_ok(dash_list).list_at("dashboards") or []).size == 1

  # 5. MCP Protocol (33 tools + 7 resources + doctor, metrics, contracts, copilot & lakehouse tool calls)
  init_res = app.send(Api.post("/mcp").with_json(mcp_rpc(1, "initialize", Json.Object({}))))
  assert init_res.status == 200
  tools_res = app.send(Api.post("/mcp").with_json(mcp_rpc(2, "tools/list", Json.Object({}))))
  assert tools_res.status == 200
  assert (must_json_ok(tools_res).list_at("result.tools") or []).size == 35

  res_res = app.send(Api.post("/mcp").with_json(mcp_rpc(3, "resources/list", Json.Object({}))))
  assert (must_json_ok(res_res).list_at("result.resources") or []).size == 7

  lm_res = app.send(Api.post("/mcp").with_json(mcp_call(41, "danaflow_list_metrics", Json.Object({}))))
  assert lm_res.status == 200
  assert (must_json_ok(lm_res).list_at("result.structuredContent.metrics") or []).size == 1

  ld_res = app.send(Api.post("/mcp").with_json(mcp_call(42, "danaflow_list_dashboards", Json.Object({}))))
  assert ld_res.status == 200
  assert (must_json_ok(ld_res).list_at("result.structuredContent.dashboards") or []).size == 1

  dash_del = app.send(
    Api.post("/api/dashboards/#{saved_card_id}/delete").with_json(Json.Object({}))
  )
  assert dash_del.status == 200
  dash_list2 = app.send(Api.get("/api/dashboards"))
  assert (must_json_ok(dash_list2).list_at("dashboards") or []).size == 0

  doc_res = app.send(Api.post("/mcp").with_json(mcp_call(4, "danaflow_doctor", Json.Object({}))))
  assert doc_res.status == 200
  assert must_json_ok(doc_res).bool_at("result.structuredContent.ok") == Some(true)

  # 6. Render / Non-Loopback Auth Enforcement
  auth_env = Env.of({
    "DANAFLOW_AUTH": "required",
    "ARVO_SECRET_KEY": "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef",
    "DANAFLOW_API_TOKEN": "render-secret-999"
  })
  app_auth = ApiTest.start(Main, files, cmd, clk0, auth_env, SecureRandom.seeded(99))
  assert app_auth.send(Api.get("/api/assets")).status == 401
  assert app_auth.send(Api.get("/api/assets").with_bearer("render-secret-999")).status == 200

  # 7. Declarative Sources Studio, Sync, Reset Watermark, Quarantine & Source MCP Tools
  src_toml = """
    [project]
    name = "sources-e2e"
    default_env = "local"

    [env.local]
    db = { Lake = "sqlite://sources.sqlite" }
    virtual_env = "prod"
    auth = "off"

    [source.raw_events]
    kind = "file"
    path = "data/events.csv"
    write_mode = "merge"
    primary_key = "id"
    cursor_field = "updated_at"
    drift_policy = "quarantine"
    schema = { id = "text", updated_at = "text", amount = "float" }
    """
  src_files = Files.in_memory({
    ".danaflow/public/manifest.json": manifest_json,
    ".danaflow/public/static/app-1.js": "console.log('danaflow');",
    ".danaflow/public/static/app-1.css": "body{}",
    "danaflow.toml": src_toml,
    "sources.sqlite": "sqlite"
  })
  sync_reply_json = Json.Object({
    "ok": Json.Boolean(true),
    "source_key": Json.String("raw_events"),
    "connector": Json.String("file"),
    "relation": Json.String("raw_events"),
    "quarantine_relation": Json.String("raw_events__quarantine"),
    "dialect": Json.String("sqlite"),
    "write_mode": Json.String("merge"),
    "drift_policy": Json.String("quarantine"),
    "pages_fetched": Json.int(1),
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
  quar_rows_json = "[{\"_df_source_key\":\"raw_events\",\"_df_quarantine_reason\":\"type_mismatch:amount:expected_float\",\"_df_raw_payload\":\"{\\\"amount\\\":\\\"TBD\\\"}\"}]"
  quar_sql = "SELECT _df_source_key, _df_run_id, _df_ingested_at, _df_quarantine_reason, _df_raw_payload FROM raw_events__quarantine ORDER BY _df_ingested_at DESC LIMIT 10;"
  src_cmd = Command.fake(
    Command.replies([
      (
        Command.spec(
          "python3",
          [
            "bin/danaflow-ingest.py",
            "sync",
            "--spec-file",
            ".danaflow/runs/ingest_spec_raw_events_api.json",
            "--delete-spec"
          ]
        ),
        Command.ok_output(sync_reply_json)
      ),
      (
        Command.spec(
          "python3",
          [
            "bin/danaflow-ingest.py",
            "sync",
            "--spec-file",
            ".danaflow/runs/ingest_spec_raw_events_mcp.json",
            "--delete-spec"
          ]
        ),
        Command.ok_output(sync_reply_json)
      ),
      (
        Command.spec("sqlite3", ["-json", "sources.sqlite", quar_sql]),
        Command.ok_output(quar_rows_json)
      )
    ])
  )
  app_src = ApiTest.start(Main, src_files, src_cmd, clk0, env, SecureRandom.seeded(55))

  src_page = app_src.send(Api.get("/sources").with_header("X-Inertia", "true"))
  assert src_page.status == 200
  assert must_page_ok(src_page).component == "SourcesStudio"
  assert (must_json_ok(src_page).list_at("props.sources") or []).size == 1

  src_api_list = app_src.send(Api.get("/api/sources"))
  assert src_api_list.status == 200
  assert (must_json_ok(src_api_list).list_at("sources") or []).size == 1

  src_sync_res = app_src.send(
    Api.post("/api/sources/raw_events/sync").with_json(Json.Object({}))
  )
  assert src_sync_res.status == 200
  assert must_json_ok(src_sync_res).int_at("rows_loaded") == Some(4)
  assert must_json_ok(src_sync_res).int_at("quarantine_rows") == Some(1)

  src_quar_res = app_src.send(Api.get("/api/sources/raw_events/quarantine?limit=10"))
  assert src_quar_res.status == 200
  assert (must_json_ok(src_quar_res).list_at("rows") or []).size == 1

  src_wm_reset = app_src.send(
    Api.post("/api/sources/raw_events/reset-watermark").with_json(Json.Object({}))
  )
  assert src_wm_reset.status == 200
  assert must_json_ok(src_wm_reset).text_at("state.watermark") is None

  mcp_ls = app_src.send(Api.post("/mcp").with_json(mcp_call(51, "danaflow_list_sources", Json.Object({}))))
  assert mcp_ls.status == 200
  assert (must_json_ok(mcp_ls).list_at("result.structuredContent.sources") or []).size == 1

  mcp_sync = app_src.send(
    Api.post("/mcp").with_json(
      mcp_call(52, "danaflow_sync_source", Json.Object({"source_key": Json.String("raw_events")}))
    )
  )
  assert mcp_sync.status == 200
  assert must_json_ok(mcp_sync).int_at("result.structuredContent.rows_loaded") == Some(4)

  mcp_q = app_src.send(
    Api.post("/mcp").with_json(
      mcp_call(
        53,
        "danaflow_source_quarantine",
        Json.Object({"source_key": Json.String("raw_events"), "limit": Json.int(10)})
      )
    )
  )
  assert mcp_q.status == 200
  assert (must_json_ok(mcp_q).list_at("result.structuredContent.rows") or []).size == 1

  # 8. CI PR Diff Validation & GitHub Actions workflow generation (`init --ci`)
  c_ci = Console.fake()
  assert main(
    Args.of(["init", "--ci", "--name", "ci-app"]),
    f_empty,
    cmd_empty,
    net_empty,
    clk0,
    rng0,
    Env.of({}),
    c_ci
  ) == 0
  wf_printed = c_ci.printed.first or ""
  assert wf_printed.contains?("danaflow ci-diff")
  assert wf_printed.contains?("ci-app")

  bad_ci = app.send(
    Api.post("/api/ci-diff").with_json(
      Json.Object({"base_env": Json.String("prod"), "head_env": Json.String("prod")})
    )
  )
  assert bad_ci.status == 400

  # 9. Contracts Studio, ODCS export, Blast Radius, and MCP contracts tools/resources
  toml_contracts = """
    [project]
    name = "contracts-test"

    [asset.raw_orders]
    cmd = "echo ok"

    [asset.stg_orders]
    sql = "sql/stg_orders.sql"
    deps = ["raw_orders"]

    [asset.mart_rev]
    sql = "sql/mart_rev.sql"
    deps = ["stg_orders"]

    [metric.rev_total]
    asset = "mart_rev"
    measure = "sum"
    column = "amount"
    format = "currency"

    [contract.stg_orders_sla]
    asset = "stg_orders"
    consumers = ["revops"]
    freshness_sla = "6h"
    min_rows = 10
    not_null = ["order_id"]
    unique = ["order_id"]
    range = { amount = "0.0..10000.0" }
    """
  f_ct = Files.in_memory({
    "danaflow.toml": toml_contracts,
    "sql/stg_orders.sql": "SELECT 'o1' AS order_id, 10.0 AS amount;",
    "sql/mart_rev.sql": "SELECT amount FROM stg_orders;",
    ".danaflow/public/manifest.json": manifest_json
  })
  app_ct = ApiTest.start(Main, f_ct, cmd_empty, clk0, Env.of({}), rng0)

  ct_page = app_ct.send(Api.get("/contracts").with_header("X-Inertia", "true"))
  assert ct_page.status == 200
  assert must_page_ok(ct_page).component == "ContractsStudio"

  ct_api = app_ct.send(Api.get("/api/contracts"))
  assert ct_api.status == 200
  assert (must_json_ok(ct_api).list_at("contracts") or []).size == 1

  odcs_api = app_ct.send(Api.get("/api/contracts?format=odcs"))
  assert odcs_api.status == 200
  assert odcs_api.text.contains?("apiVersion: v3.0.0")

  br_api = app_ct.send(Api.get("/api/contracts/blast-radius/stg_orders"))
  assert br_api.status == 200
  assert (must_json_ok(br_api).list_at("downstream_assets") or []) == [Json.String("mart_rev")]
  assert (must_json_ok(br_api).list_at("impacted_metrics") or []) == [Json.String("rev_total")]

  mcp_lc = app_ct.send(Api.post("/mcp").with_json(mcp_call(61, "danaflow_list_contracts", Json.Object({}))))
  assert mcp_lc.status == 200
  assert (must_json_ok(mcp_lc).list_at("result.structuredContent.contracts") or []).size == 1

  mcp_br = app_ct.send(
    Api.post("/mcp").with_json(
      mcp_call(62, "danaflow_blast_radius", Json.Object({"asset_key": Json.String("stg_orders")}))
    )
  )
  assert mcp_br.status == 200
  assert must_json_ok(mcp_br).int_at("result.structuredContent.total_impacted_objects") == Some(2)

  mcp_rc = app_ct.send(
    Api.post("/mcp").with_json(
      mcp_rpc(63, "resources/read", Json.Object({"uri": Json.String("danaflow://contracts")}))
    )
  )
  assert mcp_rc.status == 200

  c_ct = Console.fake()
  assert main(
    Args.of(["contracts", "--export-odcs"]),
    f_ct,
    cmd_empty,
    net_empty,
    clk0,
    rng0,
    Env.of({}),
    c_ct
  ) == 0
  assert (c_ct.printed.first or "").contains?("apiVersion: v3.0.0")

  # 10. Copilot Studio (/copilot), Autonomous Triage, Session History/Clear & MCP tools
  cop_page = app_ct.send(Api.get("/copilot").with_header("X-Inertia", "true"))
  assert cop_page.status == 200
  assert must_page_ok(cop_page).component == "CopilotStudio"

  tr_api = app_ct.send(Api.post("/api/copilot/triage").with_json(Json.Object({})))
  assert tr_api.status == 200
  assert must_json_ok(tr_api).text_at("severity") == Some("healthy")
  assert (must_json_ok(tr_api).text_at("message_id") or "").starts_with?("cop_")

  hist_api = app_ct.send(Api.get("/api/copilot/history"))
  assert hist_api.status == 200
  assert (must_json_ok(hist_api).list_at("history") or []).size == 1

  mcp_tr = app_ct.send(
    Api.post("/mcp").with_json(
      mcp_call(71, "danaflow_triage_incident", Json.Object({"asset_key": Json.String("stg_orders")}))
    )
  )
  assert mcp_tr.status == 200
  assert must_json_ok(mcp_tr).text_at("result.structuredContent.target_key") == Some("stg_orders")

  mcp_rec = app_ct.send(
    Api.post("/mcp").with_json(
      mcp_call(
        72,
        "danaflow_recommend_remediation",
        Json.Object({"asset_key": Json.String("stg_orders")})
      )
    )
  )
  assert mcp_rec.status == 200
  assert (must_json_ok(mcp_rec).list_at("result.structuredContent.recommended_actions") or []).size >= 1

  clr_api = app_ct.send(Api.post("/api/copilot/clear").with_json(Json.Object({})))
  assert clr_api.status == 200
  assert must_json_ok(clr_api).int_at("deleted") == Some(2)

  c_tr = Console.fake()
  assert main(
    Args.of(["triage", "--asset", "stg_orders"]),
    f_ct,
    cmd_empty,
    net_empty,
    clk0,
    rng0,
    Env.of({}),
    c_tr
  ) == 0
  assert (c_tr.printed.first or "").contains?("stg_orders")

  # 11. DuckDB & Parquet Export / Zero-Copy Inspect (HTTP, MCP, CLI)
  toml_duck = """
    [project]
    name = "lakehouse-test"

    [env.local]
    db = { Lake = "duckdb://.danaflow/lake.duckdb" }
    virtual_env = "prod"
    auth = "off"

    [asset.mart_scores]
    sql = "sql/mart_scores.sql"
    dialect = "duckdb"
    db = "Lake"
    materialization = "parquet"
    """
  f_duck = Files.in_memory({
    "danaflow.toml": toml_duck,
    "sql/mart_scores.sql": "SELECT '2026SP' AS term, 92.5 AS score;",
    ".danaflow/public/manifest.json": manifest_json
  })
  exp_reply = "{\"ok\":true,\"target\":\"prod.mart_scores\",\"output\":\".danaflow/exports/mart_scores.parquet\",\"dialect\":\"duckdb\",\"row_count\":25,\"size_bytes\":1024,\"compression\":\"zstd\",\"partition_by\":[]}"
  insp_reply = "{\"ok\":true,\"path\":\".danaflow/exports/mart_scores.parquet\",\"resolved_path\":\".danaflow/exports/mart_scores.parquet\",\"remote\":false,\"row_count\":25,\"row_groups\":1,\"file_count\":1,\"size_bytes\":1024,\"columns\":[{\"name\":\"term\",\"type\":\"VARCHAR\"},{\"name\":\"score\",\"type\":\"DOUBLE\"}],\"sample_rows\":[{\"term\":\"2026SP\",\"score\":92.5}]}"
  cmd_duck = Command.fake(
    Command.replies([
      (
        Command.spec(
          "python3",
          [
            "bin/danaflow-duckdb.py",
            "export",
            "--uri",
            "duckdb://.danaflow/lake.duckdb",
            "--target",
            "prod.mart_scores",
            "--output",
            ".danaflow/exports/mart_scores.parquet",
            "--compression",
            "zstd"
          ]
        ),
        Command.ok_output(exp_reply)
      ),
      (
        Command.spec(
          "python3",
          [
            "bin/danaflow-duckdb.py",
            "inspect-parquet",
            "--path",
            ".danaflow/exports/mart_scores.parquet",
            "--limit",
            "10"
          ]
        ),
        Command.ok_output(insp_reply)
      )
    ])
  )
  app_duck = ApiTest.start(Main, f_duck, cmd_duck, clk0, Env.of({}), rng0)

  exp_api = app_duck.send(
    Api.post("/api/assets/mart_scores/export-parquet").with_json(
      Json.Object({"compression": Json.String("zstd")})
    )
  )
  assert exp_api.status == 200
  assert must_json_ok(exp_api).int_at("row_count") == Some(25)
  assert must_json_ok(exp_api).text_at("dialect") == Some("duckdb")

  insp_api = app_duck.send(
    Api.post("/api/parquet/inspect").with_json(
      Json.Object({"path": Json.String(".danaflow/exports/mart_scores.parquet")})
    )
  )
  assert insp_api.status == 200
  assert must_json_ok(insp_api).int_at("row_count") == Some(25)

  mcp_exp = app_duck.send(
    Api.post("/mcp").with_json(
      mcp_call(81, "danaflow_export_parquet", Json.Object({"asset_key": Json.String("mart_scores")}))
    )
  )
  assert mcp_exp.status == 200
  assert must_json_ok(mcp_exp).int_at("result.structuredContent.row_count") == Some(25)

  mcp_insp = app_duck.send(
    Api.post("/mcp").with_json(
      mcp_call(
        82,
        "danaflow_inspect_parquet",
        Json.Object({"path": Json.String(".danaflow/exports/mart_scores.parquet")})
      )
    )
  )
  assert mcp_insp.status == 200
  assert must_json_ok(mcp_insp).int_at("result.structuredContent.row_count") == Some(25)

  # Traversal path rejection
  bad_insp = app_duck.send(
    Api.post("/api/parquet/inspect").with_json(Json.Object({"path": Json.String("../etc/passwd")}))
  )
  assert bad_insp.status == 400

  c_exp = Console.fake()
  assert main(
    Args.of(["export", "mart_scores", "--to", ".danaflow/exports/mart_scores.parquet"]),
    f_duck,
    cmd_duck,
    net_empty,
    clk0,
    rng0,
    Env.of({}),
    c_exp
  ) == 0
  assert (c_exp.printed.first or "").contains?("mart_scores.parquet")

  c_pq = Console.fake()
  assert main(
    Args.of(["parquet", ".danaflow/exports/mart_scores.parquet"]),
    f_duck,
    cmd_duck,
    net_empty,
    clk0,
    rng0,
    Env.of({}),
    c_pq
  ) == 0
  assert (c_pq.printed.first or "").contains?("\"row_count\": 25")

  # 12. Upgraded dbt / runkeel Importers (--report, --write) & Render Blueprint (`init --render`)
  c_ren = Console.fake()
  assert main(
    Args.of(["init", "--render", "--name", "academy-prod"]),
    f_empty,
    cmd_empty,
    net_empty,
    clk0,
    rng0,
    Env.of({}),
    c_ren
  ) == 0
  ren_out = c_ren.printed.first or ""
  assert ren_out.contains?("academy_prod-warehouse")
  assert ren_out.contains?("DANAFLOW_AUTH")

  f_imp = Files.in_memory({
    "target/manifest.json": "{\"metadata\":{\"project_name\":\"demo_dbt\",\"adapter_type\":\"duckdb\"},\"nodes\":{\"model.demo_dbt.stg_users\":{\"resource_type\":\"model\",\"name\":\"stg_users\",\"original_file_path\":\"models/stg.sql\",\"config\":{\"materialized\":\"table\"},\"columns\":{\"id\":{\"data_type\":\"varchar\"}}},\"test.demo_dbt.nn_id\":{\"resource_type\":\"test\",\"attached_node\":\"model.demo_dbt.stg_users\",\"column_name\":\"id\",\"depends_on\":{\"nodes\":[\"model.demo_dbt.stg_users\"]},\"test_metadata\":{\"name\":\"not_null\",\"kwargs\":{\"column_name\":\"id\"}}}},\"semantic_models\":[{\"name\":\"users_sm\",\"depends_on\":{\"nodes\":[\"model.demo_dbt.stg_users\"]},\"measures\":[{\"name\":\"user_cnt\",\"agg\":\"count\",\"expr\":\"id\"}]}],\"metrics\":[{\"name\":\"total_users\",\"label\":\"Total Users\",\"type\":\"simple\",\"type_params\":{\"measure\":{\"name\":\"user_cnt\"}}}]}",
    "runkeel.toml": "[pipeline]\nname=\"rk_demo\"\n[step.ingest]\ncmd=\"fetchkeel --source sis\"\nretries=2\n"
  })
  c_dbt = Console.fake()
  assert main(
    Args.of(["import", "dbt", "target/manifest.json", "--report"]),
    f_imp,
    cmd_empty,
    net_empty,
    clk0,
    rng0,
    Env.of({}),
    c_dbt
  ) == 0
  dbt_out = c_dbt.printed.first or ""
  assert dbt_out.contains?("\"contracts_imported\": 1")
  assert dbt_out.contains?("\"metrics_imported\": 1")
  assert dbt_out.contains?("\"dialect\": \"duckdb\"")

  c_rk = Console.fake()
  assert main(
    Args.of(["import", "runkeel", "runkeel.toml", "--write", "--output", "out/danaflow.toml"]),
    f_imp,
    cmd_empty,
    net_empty,
    clk0,
    rng0,
    Env.of({}),
    c_rk
  ) == 0
  assert (c_rk.printed.first or "").contains?("\"assets_imported\": 1")
  rk_written = case f_imp.read_only.read_text("out/danaflow.toml")
    Ok(t): t
    Error(_): ""
  end
  assert rk_written.contains?("keel = \"fetchkeel\"")
end

test "M10 RBAC, scoped tokens, PII preview blocking, role min_group_size floor, and OIDC flow"
  manifest_json = "{\"src/main.tsx\":{\"file\":\"static/app-1.js\",\"css\":[\"static/app-1.css\"],\"isEntry\":true}}"
  m10_toml = """
    [project]
    name = "m10-gov"
    default_env = "prod"

    [rbac.role.analyst]
    allow_tags = ["public", "internal", "aggregate"]
    min_group_size = 12

    [env.prod]
    db = { Lake = "sqlite://m10.sqlite" }
    virtual_env = "prod"
    auth = "required"

    [asset.raw_students]
    sql = "sql/raw_students.sql"
    dialect = "sqlite"
    materialization = "table"
    target_table = "raw_students"
    tags = ["pii", "ferpa"]

    [metric.student_gpa]
    asset = "raw_students"
    label = "Student GPA"
    measure = "avg"
    column = "gpa"
    format = "decimal"
    min_group_size = 3
    certified = true
    """
  f_m10 = Files.in_memory({
    ".danaflow/public/manifest.json": manifest_json,
    ".danaflow/public/static/app-1.js": "console.log('m10');",
    ".danaflow/public/static/app-1.css": "body{}",
    "danaflow.toml": m10_toml,
    "sql/raw_students.sql": "SELECT student_id, gpa FROM src_students;"
  })
  rel = Venv.env_view_name("prod", "raw_students", "sqlite")
  q_sql = "SELECT AVG(gpa) AS metric_value, COUNT(*) AS group_size FROM #{rel} HAVING COUNT(*) >= 12;"
  s_sql = "SELECT CASE WHEN COUNT(*) > 0 AND COUNT(*) < 12 THEN 1 ELSE 0 END AS suppressed_groups FROM #{rel};"
  cmd_m10 = Command.fake(
    Command.replies([
      (Command.spec("sqlite3", ["-json", "m10.sqlite", q_sql]), Command.ok_output("[{\"metric_value\":3.55,\"group_size\":22}]")),
      (Command.spec("sqlite3", ["-json", "m10.sqlite", s_sql]), Command.ok_output("[{\"suppressed_groups\":1}]")),
      (Command.spec("sqlite3", ["-json", "m10.sqlite", "SELECT * FROM raw_students LIMIT 25;"]), Command.ok_output("[{\"student_id\":\"stu_1\",\"gpa\":3.7}]"))
    ])
  )
  now = Time.parse("2026-11-28T20:30:00Z") or stop "t0"
  clk = Clock.fixed(now)
  env_m10 = Env.of({
    "MO_SERVE_BIND": "0.0.0.0",
    "ARVO_SECRET_KEY": "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef",
    "DANAFLOW_API_TOKEN": "bootstrap_admin_tok",
    "DANAFLOW_DB_PATH": ".danaflow/danaflow.modb",
    "DANAFLOW_ENV": "prod"
  })
  app = ApiTest.start(Main, f_m10, cmd_m10, clk, env_m10, SecureRandom.seeded(91))

  # 1. Admin creates user & mints viewer/analyst/operator scoped tokens
  assert app.send(Api.get("/api/assets")).status == 401
  cu = app.send(
    Api.post("/api/governance/users").with_bearer("bootstrap_admin_tok").with_json(
      Json.Object({
        "email": Json.String("ada@acme.io"),
        "display_name": Json.String("Ada Analyst"),
        "role": Json.String("analyst"),
        "password": Json.String("Pass12345!")
      })
    )
  )
  assert cu.status == 201
  u_id = must_json_ok(cu).text_at("user.id") or stop "u_id"

  tv_req = app.send(
    Api.post("/api/governance/tokens").with_bearer("bootstrap_admin_tok").with_json(
      Json.Object({"name": Json.String("v-tok"), "prefix": Json.String("df_live"), "role": Json.String("viewer")})
    )
  )
  assert tv_req.status == 201
  viewer_tok = must_json_ok(tv_req).text_at("plaintext_token") or stop "v_tok"

  ta_req = app.send(
    Api.post("/api/governance/tokens").with_bearer("bootstrap_admin_tok").with_json(
      Json.Object({
        "name": Json.String("a-tok"),
        "prefix": Json.String("df_agent"),
        "role": Json.String("analyst"),
        "user_id": Json.String(u_id)
      })
    )
  )
  assert ta_req.status == 201
  ta_json = must_json_ok(ta_req)
  analyst_tok = ta_json.text_at("plaintext_token") or stop "a_tok"
  analyst_tid = ta_json.text_at("token.id") or stop "a_tid"

  to_req = app.send(
    Api.post("/api/governance/tokens").with_bearer("bootstrap_admin_tok").with_json(
      Json.Object({"name": Json.String("o-tok"), "prefix": Json.String("df_live"), "role": Json.String("operator")})
    )
  )
  assert to_req.status == 201
  operator_tok = must_json_ok(to_req).text_at("plaintext_token") or stop "o_tok"

  # 2. Viewer permissions
  assert app.send(Api.get("/api/assets").with_bearer(viewer_tok)).status == 200
  assert app.send(Api.get("/api/assets/raw_students/preview").with_bearer(viewer_tok)).status == 403
  assert app.send(
    Api.post("/api/metrics/query").with_bearer(viewer_tok).with_json(
      Json.Object({"metric": Json.String("student_gpa")})
    )
  ).status == 403
  assert app.send(Api.get("/api/governance/users").with_bearer(viewer_tok)).status == 403

  # 3. Analyst: PII asset preview blocked by ceiling (403), metric query enforces k>=12 floor (200), MCP write denied (-32003)
  assert app.send(Api.get("/api/assets/raw_students/preview").with_bearer(analyst_tok)).status == 403
  mq = app.send(
    Api.post("/api/metrics/query").with_bearer(analyst_tok).with_json(
      Json.Object({"metric": Json.String("student_gpa")})
    )
  )
  assert mq.status == 200
  assert must_json_ok(mq).int_at("min_group_size_enforced") == Some(12)
  assert app.send(
    Api.post("/api/materialize").with_bearer(analyst_tok).with_json(Json.Object({}))
  ).status == 403
  mcp_read = app.send(
    Api.post("/mcp").with_bearer(analyst_tok).with_json(
      mcp_call(101, "danaflow_list_assets", Json.Object({}))
    )
  )
  assert mcp_read.status == 200
  mcp_write = app.send(
    Api.post("/mcp").with_bearer(analyst_tok).with_json(
      mcp_call(102, "danaflow_materialize", Json.Object({}))
    )
  )
  assert must_json_ok(mcp_write).int_at("error.code") == Some(-32003)

  # 4. Operator can preview [pii, ferpa] asset, still denied admin user listing (403)
  op_prev = app.send(Api.get("/api/assets/raw_students/preview").with_bearer(operator_tok))
  assert op_prev.status == 200
  assert app.send(Api.get("/api/governance/users").with_bearer(operator_tok)).status == 403

  # 4b. Two-way Bridge: analyst opens handoff & stages proposal (201), denied accept (403); operator accepts -> synced asset
  open_dbk = app.send(
    Api.post("/api/bridge/open-in-danabook").with_bearer(analyst_tok).with_json(
      Json.Object({"asset_key": Json.String("raw_students")})
    )
  )
  assert open_dbk.status == 200
  assert must_json_ok(open_dbk).bool_at("connected") == Some(false)
  assert (must_json_ok(open_dbk).text_at("payload.policy_text") or "").contains?("min_group_size 12")

  prop_create = app.send(
    Api.post("/api/bridge/proposals").with_bearer(analyst_tok).with_json(
      Json.Object({
        "asset_key": Json.String("promoted_mart"),
        "kind": Json.String("sql"),
        "title": Json.String("Promoted Student Mart"),
        "description": Json.String("Cohort count from DanaBook"),
        "source_code": Json.String("SELECT COUNT(*) AS n FROM raw_students;"),
        "tags": Json.Array([Json.String("aggregate")]),
        "notebook_id": Json.String("nb_1"),
        "notebook_title": Json.String("Student Exploration"),
        "cell_id": Json.String("c1")
      })
    )
  )
  assert prop_create.status == 201
  prop_id = must_json_ok(prop_create).text_at("proposal.id") or stop "prop_id"

  # Analyst cannot accept proposals (403)
  assert app.send(
    Api.post("/api/bridge/proposals/#{prop_id}/accept").with_bearer(analyst_tok).with_json(Json.Object({}))
  ).status == 403

  # Operator accepts -> writes files + syncs manifest into MoDB
  acc_res = app.send(
    Api.post("/api/bridge/proposals/#{prop_id}/accept").with_bearer(operator_tok).with_json(
      Json.Object({"note": Json.String("LGTM")})
    )
  )
  assert acc_res.status == 200
  assert must_json_ok(acc_res).text_at("proposal.status") == Some("accepted")
  assert f_m10.read_only.exists?("assets/promoted/promoted_mart.sql")
  assert f_m10.read_only.exists?("danaflow.promoted.toml")
  assets_after = app.send(Api.get("/api/assets").with_bearer(viewer_tok))
  assert (must_json_ok(assets_after).list_at("assets") or []).any?(
    fn(a) a.text_at("key") == Some("promoted_mart") end
  )

  # 5. Revoking analyst token immediately causes 401
  rev_res = app.send(
    Api.post("/api/governance/tokens/#{analyst_tid}/revoke").with_bearer("bootstrap_admin_tok").with_json(
      Json.Object({})
    )
  )
  assert rev_res.status == 200
  assert app.send(Api.get("/api/assets").with_bearer(analyst_tok)).status == 401

  # 6. OIDC SSO flow via Routes.oidc_login + Routes.oidc_callback JIT-provisions user + session
  env_oidc = Env.of({
    "MO_SERVE_BIND": "0.0.0.0",
    "ARVO_SECRET_KEY": "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef",
    "DANAFLOW_DB_PATH": ".danaflow/danaflow.modb",
    "DANAFLOW_SESSIONS_DB_PATH": ".danaflow/danaflow_sessions.modb",
    "DANAFLOW_OIDC_PROVIDER": "google",
    "DANAFLOW_OIDC_CLIENT_ID": "cid_df",
    "DANAFLOW_OIDC_CLIENT_SECRET": "csec_df",
    "DANAFLOW_OIDC_REDIRECT_URI": "http://127.0.0.1:8095/auth/oidc/callback",
    "DANAFLOW_OIDC_ALLOWED_DOMAINS": "acme.io",
    "DANAFLOW_OIDC_DEFAULT_ROLE": "analyst"
  })
  rng_oidc = SecureRandom.seeded(555)
  oidc_start = case Routes.oidc_login(
    Api.get("/auth/oidc/login?return_to=/governance"),
    rng_oidc,
    clk,
    Network.fake(Http.replies([])),
    env_oidc
  )
    Ok(r): r
    Error(_): stop "oidc start"
  end
  assert oidc_start.status == 302
  st_cookie = (oidc_start.header("Set-Cookie") or "").split(";").first or ""
  loc_url = oidc_start.header("Location") or ""
  st_tok = Api.request("GET", loc_url).query.find(fn(p) p.0 == "state" end).map(fn(p) p.1 end) or
    stop "oidc state"
  rng_copy = SecureRandom.seeded(555)
  _rs = rng_copy.bytes(32)
  _rn = rng_copy.bytes(32)
  cv = rng_copy.bytes(32).to_base64url
  cfg_oidc = Oidc.OidcConfig(
    provider_id: "google",
    client_id: "cid_df",
    client_secret: "csec_df",
    redirect_uri: "http://127.0.0.1:8095/auth/oidc/callback",
    scopes: Oidc.default_scopes(),
    endpoints: Oidc.google_endpoints(),
    allowed_domains: ["acme.io"],
    require_verified_email?: true,
    cookie_name: "df_oidc_state",
    state_ttl_seconds: 600,
    secure_cookie?: false
  )
  tok_req = Oidc.token_exchange_request(cfg_oidc, "sso_code", cv)
  ui_req = Oidc.userinfo_request("https://openidconnect.googleapis.com/v1/userinfo", "sso_at")
  net_oidc = Network.fake(
    Http.replies([
      (tok_req, Http.reply(200, "{\"access_token\":\"sso_at\",\"token_type\":\"Bearer\"}")),
      (ui_req, Http.reply(200, "{\"sub\":\"g_999\",\"email\":\"sso.analyst@acme.io\",\"email_verified\":true,\"name\":\"SSO User\"}"))
    ])
  )
  cb_res = case Routes.oidc_callback(
    Api.get("/auth/oidc/callback?code=sso_code&state=#{st_tok}").with_header("Cookie", st_cookie),
    f_m10,
    rng_oidc,
    clk,
    net_oidc,
    env_oidc
  )
    Ok(r): r
    Error(_): stop "oidc cb"
  end
  assert cb_res.status == 303
  assert (cb_res.header("Location") or "") == "/governance"
  sso_user = case ControlPlane.find_user_by_email(f_m10.read_only, ".danaflow/danaflow.modb", "sso.analyst@acme.io")
    Ok(Some(u)): u
    Ok(None) | Error(_): stop "jit user missing"
  end
  assert sso_user.role == "analyst"
end
