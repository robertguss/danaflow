## Streamable HTTP MCP (2025-03-26) control-plane server built on `Arvo.Mcp`.
## Exposes 33 inspection/planning/ingestion/metrics/contracts/copilot/lakehouse/ci-diff/stage/execution tools and 7 resources with live SSE sync.
module Mcp.Server
expose server_info,
tool_defs,
resource_defs,
handle_mcp

use Api
use Arvo.Live
use Arvo.Mcp
use Auth.Guard
use Auth.Rbac
use Command
use Engine.Bridge
use Engine.CiDiff
use Engine.Contracts
use Engine.Copilot
use Engine.Dag
use Engine.Executor
use Engine.Ingest
use Engine.Metrics
use Engine.Runner
use Json
use Manifest.Config
use Store.ControlPlane
use Store.Schema{db_path, store_err_text}

fn server_info() : Mcp.ServerInfo
  Mcp.ServerInfo(
    name: "danaflow",
    version: "0.1.0",
    protocol_version: Mcp.default_protocol_version,
    instructions: Some(
      "DanaFlow control plane: inspect assets, column & [pii]/[ferpa] lineage, and failure dossiers (danaflow_get_run_dossier); test changes safely in Speculative Stage Mode via danaflow_stage_materialize + danaflow_stage_diff + danaflow_propose_promotion before promoting to prod."
    )
  )
end

fn str_prop(desc: Text) : Json
  Json.Object({"type": Json.String("string"), "description": Json.String(desc)})
end

fn int_prop(desc: Text) : Json
  Json.Object({"type": Json.String("integer"), "description": Json.String(desc)})
end

fn bool_prop(desc: Text) : Json
  Json.Object({"type": Json.String("boolean"), "description": Json.String(desc)})
end

fn str_array_prop(desc: Text) : Json
  Json.Object({
    "type": Json.String("array"),
    "description": Json.String(desc),
    "items": Json.Object({"type": Json.String("string")})
  })
end

## Exactly 33 MCP tools for AI-native pipeline exploration, lakehouse Parquet ops, triage, staging, and promotion.
fn tool_defs() : List(Mcp.ToolDef)
  [
    Mcp.ToolDef(
      name: "danaflow_list_assets",
      description: "List all assets in the project with staleness status, fingerprints, groups, and [pii]/[ferpa] tags.",
      input_schema: Mcp.object_schema(
        {
          "group": str_prop("Optional group filter"),
          "staleness": str_prop("Optional staleness filter (fresh, code_changed, upstream_newer, check_failed, never_materialized)")
        },
        []
      ),
      read_only?: true
    ),
    Mcp.ToolDef(
      name: "danaflow_get_asset",
      description: "Get full metadata, columns, privacy provenance, recent observations, checks, and partition states for an asset.",
      input_schema: Mcp.object_schema({"asset_key": str_prop("Asset key")}, ["asset_key"]),
      read_only?: true
    ),
    Mcp.ToolDef(
      name: "danaflow_column_lineage",
      description: "Trace unified column-level and [pii]/[ferpa] lineage across Dana models and pure SQL models, optionally computing blast radius for a single column.",
      input_schema: Mcp.object_schema(
        {
          "asset_key": str_prop("Optional asset key to filter blast radius"),
          "column": str_prop("Optional column name to compute upstream/downstream blast radius")
        },
        []
      ),
      read_only?: true
    ),
    Mcp.ToolDef(
      name: "danaflow_list_runs",
      description: "List recent pipeline runs with trigger, mode (live|stage), status, duration, and World ID.",
      input_schema: Mcp.object_schema(
        {
          "limit": int_prop("Max runs to return (default 20)"),
          "status": str_prop("Optional status filter (queued, running, succeeded, failed, interrupted, staged)")
        },
        []
      ),
      read_only?: true
    ),
    Mcp.ToolDef(
      name: "danaflow_get_run_dossier",
      description: "Structured AI incident triage bundle for a run: step outcomes, scrubbed stdout/stderr logs, check verdicts, and asset explain diagnostics.",
      input_schema: Mcp.object_schema({"run_id": str_prop("Run ID")}, ["run_id"]),
      read_only?: true
    ),
    Mcp.ToolDef(
      name: "danaflow_search",
      description: "BM25+ full-text search across assets, columns, run summaries, and scrubbed step logs.",
      input_schema: Mcp.object_schema(
        {
          "query": str_prop("Search query"),
          "limit": int_prop("Max results (default 20)")
        },
        ["query"]
      ),
      read_only?: true
    ),
    Mcp.ToolDef(
      name: "danaflow_doctor",
      description: "Run static pre-flight diagnostics: TOML manifest syntax, DAG cycles, dana check --policy, and sqlkeel check.",
      input_schema: Mcp.object_schema({}, []),
      read_only?: true
    ),
    Mcp.ToolDef(
      name: "danaflow_list_virtual_envs",
      description: "List active and historical SQLMesh-style Virtual Data Environment snapshots for rollback inspection.",
      input_schema: Mcp.object_schema({}, []),
      read_only?: true
    ),
    Mcp.ToolDef(
      name: "danaflow_verify_ledger",
      description: "Cryptographically verify the MoDB _modb_audit hash chain and optionally export a Run Proof Receipt.",
      input_schema: Mcp.object_schema(
        {"run_id": str_prop("Optional run ID to include a full Run Proof Receipt")},
        []
      ),
      read_only?: true
    ),
    Mcp.ToolDef(
      name: "danaflow_plan",
      description: "Compute topological waves, staleness status, fingerprints, and Mermaid graph without running steps.",
      input_schema: Mcp.object_schema(
        {
          "selectors": str_array_prop("Asset selectors (e.g. ['+mart', 'stg'])"),
          "from_asset": str_prop("Resume/run downstream from this asset key"),
          "stale_only": bool_prop("Restrict selection to stale assets and their downstreams")
        },
        []
      ),
      read_only?: true
    ),
    Mcp.ToolDef(
      name: "danaflow_stage_materialize",
      description: "Safely execute assets in Speculative Stage Mode (dana dry-run + shadow Virtual Env tables + Before/After Data Diff) inside a MoDB World without mutating prod.",
      input_schema: Mcp.object_schema(
        {
          "selectors": str_array_prop("Optional asset selectors"),
          "label": str_prop("Human-readable label for the stage branch"),
          "partition": str_prop("Optional partition key")
        },
        []
      ),
      read_only?: false
    ),
    Mcp.ToolDef(
      name: "danaflow_stage_diff",
      description: "Inspect the Before-vs-After Data Diff, schema changes, and join fan-out warnings for a Stage World.",
      input_schema: Mcp.object_schema({"world_id": str_prop("Stage World ID")}, ["world_id"]),
      read_only?: true
    ),
    Mcp.ToolDef(
      name: "danaflow_propose_promotion",
      description: "Attach an AI remediation / promotion summary to a verified Stage World for 1-click human approval in the UI.",
      input_schema: Mcp.object_schema(
        {
          "world_id": str_prop("Stage World ID"),
          "summary": str_prop("Concise verification summary explaining what changed and check status")
        },
        ["world_id", "summary"]
      ),
      read_only?: false
    ),
    Mcp.ToolDef(
      name: "danaflow_materialize",
      description: "Execute live asset materialization (respecting staleness and topological waves).",
      input_schema: Mcp.object_schema(
        {
          "selectors": str_array_prop("Optional asset selectors"),
          "from_asset": str_prop("Optional resume-from asset key"),
          "stale_only": bool_prop("Only materialize stale assets and downstreams"),
          "partition": str_prop("Optional partition key"),
          "async_queue": bool_prop("Queue for background worker instead of waiting inline (default false)")
        },
        []
      ),
      read_only?: false
    ),
    Mcp.ToolDef(
      name: "danaflow_backfill",
      description: "Run a bounded partition backfill for an asset across specified partition keys.",
      input_schema: Mcp.object_schema(
        {
          "asset_key": str_prop("Partitioned asset key"),
          "partition_keys": str_array_prop("Explicit list of partition keys to backfill")
        },
        ["asset_key", "partition_keys"]
      ),
      read_only?: false
    ),
    Mcp.ToolDef(
      name: "danaflow_promote_env",
      description: "Atomically promote a Stage World's fingerprinted physical tables into target_env (default 'prod') views and land the MoDB World.",
      input_schema: Mcp.object_schema(
        {
          "world_id": str_prop("Stage World ID to promote"),
          "target_env": str_prop("Target virtual environment (default 'prod')")
        },
        ["world_id"]
      ),
      read_only?: false
    ),
    Mcp.ToolDef(
      name: "danaflow_rollback_env",
      description: "Instant 1-click Virtual Environment view rollback to a prior recorded version.",
      input_schema: Mcp.object_schema(
        {
          "env_name": str_prop("Virtual environment name (default 'prod')"),
          "version": int_prop("Historical snapshot version integer to restore")
        },
        ["version"]
      ),
      read_only?: false
    ),
    Mcp.ToolDef(
      name: "danaflow_toggle_schedule",
      description: "Enable or pause a declared cron schedule or sensor.",
      input_schema: Mcp.object_schema(
        {
          "schedule_key": str_prop("Schedule key (e.g. 'cron::retention' or 'sensor::inbox')"),
          "enabled": bool_prop("true to enable, false to pause")
        },
        ["schedule_key", "enabled"]
      ),
      read_only?: false
    ),
    Mcp.ToolDef(
      name: "danaflow_list_metrics",
      description: "List all certified governed semantic metrics ([metric.*]), allowed dimensions, and FERPA policy min_group_size.",
      input_schema: Mcp.object_schema({}, []),
      read_only?: true
    ),
    Mcp.ToolDef(
      name: "danaflow_query_metric",
      description: "Compile and execute a governed semantic metric query against the Virtual Data Environment with strict k-anonymity cell suppression.",
      input_schema: Mcp.object_schema(
        {
          "metric_key": str_prop("Declared metric key from danaflow.toml"),
          "dimensions": str_array_prop("Allowed GROUP BY dimensions"),
          "filters": Json.Object({
            "type": Json.String("array"),
            "description": Json.String("Optional filter objects: [{column, op, value}]"),
            "items": Json.Object({"type": Json.String("object")})
          }),
          "limit": int_prop("Max rows (1..500, default 100)"),
          "virtual_env": str_prop("Optional Virtual Env override (default active env virtual_env)")
        },
        ["metric_key"]
      ),
      read_only?: true
    ),
    Mcp.ToolDef(
      name: "danaflow_list_dashboards",
      description: "List saved governed BI dashboard cards stored in the MoDB control plane.",
      input_schema: Mcp.object_schema({}, []),
      read_only?: true
    ),
    Mcp.ToolDef(
      name: "danaflow_list_sources",
      description: "List configured [source.*] ingestion connectors, drift policies, schemas, and MoDB watermarks.",
      input_schema: Mcp.object_schema({}, []),
      read_only?: true
    ),
    Mcp.ToolDef(
      name: "danaflow_sync_source",
      description: "Sync one declarative [source.*] ingestion connector with schema drift enforcement (strict/evolve/quarantine).",
      input_schema: Mcp.object_schema(
        {
          "source_key": str_prop("Declared [source.*] key from danaflow.toml"),
          "full_refresh": bool_prop("Ignore stored incremental watermark and re-fetch full source"),
          "stage": bool_prop("Run ingestion inside an isolated Stage schema without mutating prod or watermark")
        },
        ["source_key"]
      ),
      read_only?: false
    ),
    Mcp.ToolDef(
      name: "danaflow_source_quarantine",
      description: "Inspect recent schema-drift / malformed rows quarantined for a [source.*] connector.",
      input_schema: Mcp.object_schema(
        {
          "source_key": str_prop("Declared [source.*] key from danaflow.toml"),
          "limit": int_prop("Max quarantined rows to return (default 50)")
        },
        ["source_key"]
      ),
      read_only?: true
    ),
    Mcp.ToolDef(
      name: "danaflow_ci_diff",
      description: "Run isolated PR data impact & governed semantic metric KPI diff between base_env (prod) and head_env (e.g. pr_42), detecting breaking schema removals and FERPA k-anonymity regressions.",
      input_schema: Mcp.object_schema(
        {
          "base_env": str_prop("Baseline virtual environment (default prod)"),
          "head_env": str_prop("Isolated candidate PR virtual environment (default pr_stage)"),
          "selectors": str_array_prop("Asset selectors (e.g. stg_enrollments+)"),
          "git_diff": str_prop("Optional git base ref for changed-file discovery (e.g. origin/main)"),
          "stale_only": bool_prop("Only include stale assets when selectors omitted"),
          "all_metrics": bool_prop("Evaluate all metrics in manifest even if asset not selected"),
          "fail_on_breaking": bool_prop("Mark status=fail on removed columns or FERPA regressions")
        },
        []
      ),
      read_only?: false
    ),
    Mcp.ToolDef(
      name: "danaflow_list_contracts",
      description: "List declared [contract.*] data contracts, SLA thresholds, latest MoDB verification statuses, and downstream blast radii.",
      input_schema: Mcp.object_schema(
        {
          "asset_key": str_prop("Optional asset key filter")
        },
        []
      ),
      read_only?: true
    ),
    Mcp.ToolDef(
      name: "danaflow_verify_contracts",
      description: "Verify declarative [contract.*] schema, not_null, unique, accepted_values, numeric range, and freshness SLA rules against a Virtual Environment.",
      input_schema: Mcp.object_schema(
        {
          "asset_key": str_prop("Optional asset key filter"),
          "contract_key": str_prop("Optional contract key filter"),
          "virtual_env": str_prop("Optional Virtual Env override (default active env e.g. prod)"),
          "strict": bool_prop("Treat warning-severity violations as exit_code=1")
        },
        []
      ),
      read_only?: false
    ),
    Mcp.ToolDef(
      name: "danaflow_blast_radius",
      description: "Compute full downstream blast radius for an asset: downstream assets, governed metrics, saved dashboards, consumer teams, and privacy tags.",
      input_schema: Mcp.object_schema(
        {
          "asset_key": str_prop("Source/model asset key to trace downstream impact for")
        },
        ["asset_key"]
      ),
      read_only?: true
    ),
    Mcp.ToolDef(
      name: "danaflow_ask_metrics",
      description: "Translate a natural-language question into a governed [metric.*] query enforcing FERPA k-anonymity (zero raw PII accessed).",
      input_schema: Mcp.object_schema(
        {
          "question": str_prop("Natural-language analytical question (e.g. 'Average GPA by department for 2026SP')"),
          "virtual_env": str_prop("Optional Virtual Env override (default active env e.g. prod)")
        },
        ["question"]
      ),
      read_only?: true
    ),
    Mcp.ToolDef(
      name: "danaflow_triage_incident",
      description: "Correlate failed runs, breached contracts, quarantined ingestion rows, Keel PSI drift, and downstream Blast Radius into an Incident Dossier.",
      input_schema: Mcp.object_schema(
        {
          "run_id": str_prop("Optional run ID to inspect"),
          "asset_key": str_prop("Optional asset key to scope triage"),
          "contract_key": str_prop("Optional contract key to scope triage")
        },
        []
      ),
      read_only?: true
    ),
    Mcp.ToolDef(
      name: "danaflow_recommend_remediation",
      description: "Return ranked, non-destructive remediation proposals (rollback, stage replay, resume, quarantine inspection) for an active failure or breach.",
      input_schema: Mcp.object_schema(
        {
          "run_id": str_prop("Optional run ID"),
          "asset_key": str_prop("Optional asset key"),
          "contract_key": str_prop("Optional contract key")
        },
        []
      ),
      read_only?: true
    ),
    Mcp.ToolDef(
      name: "danaflow_export_parquet",
      description: "Export a materialized SQLite or DuckDB asset relation into ZSTD Parquet (local file, Hive-partitioned dir, or S3/R2 URI).",
      input_schema: Mcp.object_schema(
        {
          "asset_key": str_prop("Asset key to export"),
          "output_path": str_prop("Optional output path or s3:// / r2:// URI (default .danaflow/exports/<asset>.parquet)"),
          "partition_by": str_array_prop("Optional partition column names for Hive-partitioned Parquet directory"),
          "compression": str_prop("Optional compression codec: zstd (default), snappy, gzip, uncompressed"),
          "virtual_env": str_prop("Optional Virtual Env override (default active env e.g. prod)")
        },
        ["asset_key"]
      ),
      read_only?: false
    ),
    Mcp.ToolDef(
      name: "danaflow_inspect_parquet",
      description: "Zero-copy inspect a local, glob, Hive-partitioned directory, or S3/R2 Parquet dataset for schema, row count, row groups, byte size, and sample rows.",
      input_schema: Mcp.object_schema(
        {
          "path": str_prop("Local path, glob, directory, or s3:// / r2:// Parquet URI"),
          "limit": int_prop("Max sample rows (1..100, default 10)")
        },
        ["path"]
      ),
      read_only?: true
    ),
    Mcp.ToolDef(
      name: "danaflow_open_in_danabook",
      description: "Create a pre-seeded DanaBook exploration notebook carrying the caller's Arvo.Dana.Policy role ceiling for an asset, metric, or run.",
      input_schema: Mcp.object_schema(
        {
          "asset_key": str_prop("Optional asset key to explore in DanaBook"),
          "metric_key": str_prop("Optional metric key to explore in DanaBook"),
          "run_id": str_prop("Optional run ID to triage in DanaBook")
        },
        []
      ),
      read_only?: false
    ),
    Mcp.ToolDef(
      name: "danaflow_list_bridge_proposals",
      description: "List staged DanaBook -> DanaFlow notebook promotion proposals awaiting operator review or already accepted/rejected.",
      input_schema: Mcp.object_schema(
        {
          "status": str_prop("Optional filter: pending | accepted | rejected")
        },
        []
      ),
      read_only?: true
    )
  ]
end

## Exactly 7 MCP resources exposed by `resources/list`.
fn resource_defs() : List(Mcp.ResourceDef)
  [
    Mcp.ResourceDef(
      uri: "danaflow://manifest",
      name: "Project danaflow.toml",
      description: "Active declarative project manifest",
      mime_type: "application/toml"
    ),
    Mcp.ResourceDef(
      uri: "danaflow://lineage/graph",
      name: "Unified Column & Privacy Lineage Graph",
      description: "JSON asset DAG, column edges, and [pii]/[ferpa] provenance",
      mime_type: "application/json"
    ),
    Mcp.ResourceDef(
      uri: "danaflow://policy",
      name: "Active dana.policy",
      description: "Organizational PII/FERPA k-anonymity enforcement policy",
      mime_type: "text/plain"
    ),
    Mcp.ResourceDef(
      uri: "danaflow://guide/danaflow",
      name: "DanaFlow Agent Guide",
      description: "Workflow guide for AI operators triaging failures and staging pipeline diffs",
      mime_type: "text/markdown"
    ),
    Mcp.ResourceDef(
      uri: "danaflow://metrics",
      name: "Governed Semantic Metrics Catalog",
      description: "Certified [metric.*] definitions, dimensions, and FERPA min_group_size thresholds",
      mime_type: "application/json"
    ),
    Mcp.ResourceDef(
      uri: "danaflow://sources",
      name: "Declarative Ingestion Sources & Drift State",
      description: "Configured [source.*] connectors, write modes, drift policies, and MoDB watermarks",
      mime_type: "application/json"
    ),
    Mcp.ResourceDef(
      uri: "danaflow://contracts",
      name: "Declarative Data Contracts & SLA Scorecard",
      description: "Configured [contract.*] rules, freshness SLAs, persisted verification states, and blast radii",
      mime_type: "application/json"
    )
  ]
end

fn guide_markdown() : Text
  [
    "# DanaFlow AI Operator Guide",
    "",
    "1. **Orient:** Call `danaflow_list_assets` and `danaflow_doctor` to see staleness & policy status.",
    "2. **Diagnose failures:** Call `danaflow_list_runs(status: 'failed')` then `danaflow_get_run_dossier(run_id)`.",
    "3. **Trace columns & privacy:** Call `danaflow_column_lineage(asset_key, column)` to inspect [pii]/[ferpa] blast radius.",
    "4. **Safe testing:** NEVER mutate production blindly. Run `danaflow_stage_materialize` -> `danaflow_stage_diff` -> `danaflow_propose_promotion`.",
    "5. **Promote or rollback:** Use `danaflow_promote_env` after verification or `danaflow_rollback_env` to restore any prior snapshot."
  ].join("\n")
end

fn publish_live(res: Api.Response, action: Text) : Api.Response
  r1 = Live.invalidate_inertia(res, ["workspace:danaflow"], [], Some(action))
  Live.publish(r1, "workspace:danaflow", "danaflow.event", Json.Object({"action": Json.String(action)}))
end

fn req_text(args: Json, key: Text) : Result(Text, Text)
  v = (args.text_at(key) or "").trim
  if v.empty?: Error("missing required parameter '#{key}'") else: Ok(v)
end

fn str_list_arg(args: Json, key: Text) : List(Text)
  case args.list_at(key)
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

fn handle_read_resource(
  rf: ReadFiles,
  cmd: Command,
  net: Network,
  env: Env,
  rpc_id: Mcp.RpcId,
  uri: Text
) : Api.Response
  if uri == "danaflow://manifest"
    mpath = Runner.manifest_path(env)
    txt = case rf.read_text(mpath)
      Ok(t): t
      Error(e): "# error reading #{mpath}: #{e}"
    end
    Mcp.resource_response(
      rpc_id,
      [Mcp.ResourceContent(uri: uri, mime_type: "application/toml", text: txt)]
    )
  else if uri == "danaflow://lineage/graph"
    out_txt = case Runner.build_lineage_payload(rf, cmd, net, env, None, None)
      Ok(j): j.pretty
      Error(e): Json.Object({"error": Json.String(e)}).to_text
    end
    Mcp.resource_response(
      rpc_id,
      [Mcp.ResourceContent(uri: uri, mime_type: "application/json", text: out_txt)]
    )
  else if uri == "danaflow://policy"
    m = Config.load_manifest(rf, Runner.manifest_path(env), env)
    pol_txt = case m
      Ok(man):
        case man.project.policy
          Some(pp):
            case rf.read_text(pp)
              Ok(t): t
              Error(e): "# failed reading #{pp}: #{e}"
            end
          None: "# No project.policy configured in danaflow.toml"
        end
      Error(ce): "# manifest error: #{Config.config_err_text(ce)}"
    end
    Mcp.resource_response(
      rpc_id,
      [Mcp.ResourceContent(uri: uri, mime_type: "text/plain", text: pol_txt)]
    )
  else if uri == "danaflow://guide/danaflow"
    Mcp.resource_response(
      rpc_id,
      [Mcp.ResourceContent(uri: uri, mime_type: "text/markdown", text: guide_markdown())]
    )
  else if uri == "danaflow://metrics"
    out_txt = case Config.load_manifest(rf, Runner.manifest_path(env), env)
      Ok(m):
        Json.Object({
          "project": Json.String(m.project.name),
          "policy_min_group_size": Json.int(Metrics.policy_min_group_size(rf, m)),
          "metrics": m.metrics.to_json
        }).pretty
      Error(ce): Json.Object({"error": Json.String(Config.config_err_text(ce))}).pretty
    end
    Mcp.resource_response(
      rpc_id,
      [Mcp.ResourceContent(uri: uri, mime_type: "application/json", text: out_txt)]
    )
  else if uri == "danaflow://sources"
    out_txt = case Config.load_manifest(rf, Runner.manifest_path(env), env)
      Ok(m):
        dbp = db_path(env)
        states = if rf.exists?(dbp)
          case ControlPlane.list_source_states(rf, dbp)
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
                Some(c): Json.String(c)
                None: Json.Null
              end,
              "state": case by_k.get(s.key)
                Some(st): st.to_json
                None: Json.Null
              end
            })
          end
        )
        Json.Object({
          "project": Json.String(m.project.name),
          "sources": Json.Array(items)
        }).pretty
      Error(ce): Json.Object({"error": Json.String(Config.config_err_text(ce))}).pretty
    end
    Mcp.resource_response(
      rpc_id,
      [Mcp.ResourceContent(uri: uri, mime_type: "application/json", text: out_txt)]
    )
  else if uri == "danaflow://contracts"
    out_txt = case Config.load_manifest(rf, Runner.manifest_path(env), env)
      Ok(m):
        catalog = Contracts.build_contract_catalog(rf, db_path(env), m)
        Json.Object({
          "project": Json.String(m.project.name),
          "contracts": catalog.to_json
        }).pretty
      Error(ce): Json.Object({"error": Json.String(Config.config_err_text(ce))}).pretty
    end
    Mcp.resource_response(
      rpc_id,
      [Mcp.ResourceContent(uri: uri, mime_type: "application/json", text: out_txt)]
    )
  else
    Mcp.json_rpc_error(
      rpc_id,
      Mcp.RpcError(code: Mcp.err_invalid_params, message: "unknown resource '#{uri}'", data: None)
    )
  end
end

fn mcp_resource_permission(uri: Text) : (Text, Text)
  if uri == "danaflow://metrics"
    ("viewer", "metrics:read")
  else if uri == "danaflow://contracts"
    ("viewer", "contracts:read")
  else if uri == "danaflow://policy"
    ("viewer", "governance:read")
  else
    ("viewer", "assets:read")
  end
end

fn mcp_tool_permission(name: Text) : (Text, Text)
  if ["danaflow_list_runs", "danaflow_get_run_dossier"].contains?(name)
    ("viewer", "runs:read")
  else if name == "danaflow_verify_ledger"
    ("viewer", "governance:read")
  else if ["danaflow_list_metrics", "danaflow_list_dashboards"].contains?(name)
    ("viewer", "metrics:read")
  else if ["danaflow_list_contracts", "danaflow_blast_radius"].contains?(name)
    ("viewer", "contracts:read")
  else if [
    "danaflow_list_assets",
    "danaflow_get_asset",
    "danaflow_column_lineage",
    "danaflow_search",
    "danaflow_doctor",
    "danaflow_list_virtual_envs",
    "danaflow_plan",
    "danaflow_list_sources",
    "danaflow_source_quarantine",
    "danaflow_inspect_parquet",
    "danaflow_list_bridge_proposals"
  ].contains?(name)
    ("viewer", "assets:read")
  else if name == "danaflow_open_in_danabook"
    ("analyst", "assets:read")
  else if name == "danaflow_query_metric"
    ("analyst", "metrics:query")
  else if ["danaflow_ask_metrics", "danaflow_triage_incident", "danaflow_recommend_remediation"].contains?(
    name
  )
    ("analyst", "copilot:use")
  else if name == "danaflow_ci_diff"
    ("analyst", "contracts:read")
  else if [
    "danaflow_stage_materialize",
    "danaflow_stage_diff",
    "danaflow_propose_promotion",
    "danaflow_promote_env",
    "danaflow_rollback_env"
  ].contains?(name)
    ("operator", "worlds:write")
  else if ["danaflow_materialize", "danaflow_backfill"].contains?(name)
    ("operator", "runs:write")
  else if name == "danaflow_toggle_schedule"
    ("operator", "schedules:write")
  else if name == "danaflow_sync_source"
    ("operator", "sources:write")
  else if name == "danaflow_verify_contracts"
    ("operator", "contracts:write")
  else if name == "danaflow_export_parquet"
    ("operator", "exports:write")
  else
    ("operator", "assets:write")
  end
end

fn check_mcp_permission(
  rpc_id: Mcp.RpcId,
  principal: Guard.OperatorPrincipal,
  min_role: Text,
  req_scope: Text
) : Option(Api.Response)
  if not Rbac.role_at_least?(principal.role, min_role)
    return Some(
      Mcp.json_rpc_error(
        rpc_id,
        Mcp.RpcError(
          code: -32003,
          message: "Forbidden: requires role '#{min_role}' or higher (principal '#{principal.email}' is '#{principal.role}')",
          data: None
        )
      )
    )
  end
  if not Rbac.principal_has_scope?(principal.scopes, req_scope)
    return Some(
      Mcp.json_rpc_error(
        rpc_id,
        Mcp.RpcError(
          code: -32003,
          message: "Forbidden: token lacks required scope '#{req_scope}'",
          data: None
        )
      )
    )
  end
  None
end

## Handles `POST /mcp` JSON-RPC 2.0 requests (auth-gated when `DANAFLOW_AUTH=required` or non-loopback).
fn handle_mcp(
  req: Api.Request,
  files: Files,
  cmd: Command,
  net: Network,
  clock: Clock,
  rng: SecureRandom,
  env: Env
) : Api.Response
  rf = files.read_only
  principal = case Guard.authorize_request(req, rf, clock, env)
    Error(Guard.AuthForbidden(reason: r)):
      return Api.json_response(403, Json.Object({"error": Json.String(r)}))
    Error(_):
      return Api.json_response(401, Json.Object({"error": Json.String("unauthorized MCP caller")}))
    Ok(p): p
  end
  dbp = db_path(env)

  case Mcp.dispatch(req, server_info(), tool_defs(), resource_defs())
    Mcp.Respond(resp): resp
    Mcp.ReadResource(id: rpc_id, uri: uri):
      (min_r, req_sc) = mcp_resource_permission(uri)
      if check_mcp_permission(rpc_id, principal, min_r, req_sc) is Some(denied)
        return denied
      end
      handle_read_resource(rf, cmd, net, env, rpc_id, uri)
    Mcp.CallTool(id: rpc_id, name: name, arguments: args):
      (min_r, req_sc) = mcp_tool_permission(name)
      if check_mcp_permission(rpc_id, principal, min_r, req_sc) is Some(denied)
        return denied
      end
      if name == "danaflow_list_assets"
        _sync = Runner.load_and_sync(files, cmd, net, clock, env, false, principal.email)
        case ControlPlane.list_assets(rf, dbp)
          Error(se): Mcp.tool_error(rpc_id, store_err_text(se))
          Ok(all):
            grp = (args.text_at("group") or "").trim
            stl = (args.text_at("staleness") or "").trim
            filtered = all.filter(
              fn(a)
                (grp.empty? or a.group == grp) and (stl.empty? or a.staleness == stl)
              end
            )
            Mcp.tool_ok(
              rpc_id,
              "#{filtered.size} asset(s) matched.",
              Some(Json.Object({"assets": filtered.to_json}))
            )
        end
      else if name == "danaflow_get_asset"
        ak = case req_text(args, "asset_key")
          Ok(v): v
          Error(e): return Mcp.tool_error(rpc_id, e)
        end
        _sync = Runner.load_and_sync(files, cmd, net, clock, env, true, "mcp")
        case ControlPlane.get_asset(rf, dbp, ak)
          Error(se): Mcp.tool_error(rpc_id, store_err_text(se))
          Ok(None): Mcp.tool_error(rpc_id, "asset '#{ak}' not found")
          Ok(Some(a)):
            obs = case ControlPlane.list_observations(rf, dbp, ak, 30)
              Ok(xs): xs
              Error(_): []
            end
            chks = case ControlPlane.list_checks_for_asset(rf, dbp, ak, 20)
              Ok(xs): xs
              Error(_): []
            end
            parts = case ControlPlane.list_partitions(rf, dbp, ak)
              Ok(xs): xs
              Error(_): []
            end
            Mcp.tool_ok(
              rpc_id,
              "Asset #{a.key} (#{a.kind_tag} | #{a.staleness} | tags=#{a.privacy_tags.join(",")})",
              Some(
                Json.Object({
                  "asset": a.to_json,
                  "observations": obs.to_json,
                  "checks": chks.to_json,
                  "partitions": parts.to_json
                })
              )
            )
        end
      else if name == "danaflow_column_lineage"
        case Runner.build_lineage_payload(
          rf,
          cmd,
          net,
          env,
          args.text_at("asset_key"),
          args.text_at("column")
        )
          Error(e): Mcp.tool_error(rpc_id, e)
          Ok(j): Mcp.tool_ok(rpc_id, "Computed column & privacy lineage.", Some(j))
        end
      else if name == "danaflow_list_runs"
        lim = args.int_at("limit") or 20
        st_filt = (args.text_at("status") or "").trim
        case ControlPlane.list_runs(rf, dbp, lim)
          Error(se): Mcp.tool_error(rpc_id, store_err_text(se))
          Ok(rs):
            filtered = if st_filt.empty?: rs else: rs.filter(fn(r) r.status == st_filt end)
            Mcp.tool_ok(
              rpc_id,
              "#{filtered.size} run(s).",
              Some(Json.Object({"runs": filtered.to_json}))
            )
        end
      else if name == "danaflow_get_run_dossier"
        rid = case req_text(args, "run_id")
          Ok(v): v
          Error(e): return Mcp.tool_error(rpc_id, e)
        end
        case ControlPlane.get_run(rf, dbp, rid)
          Error(se): Mcp.tool_error(rpc_id, store_err_text(se))
          Ok(None): Mcp.tool_error(rpc_id, "run '#{rid}' not found")
          Ok(Some(run_r)):
            steps = case ControlPlane.list_step_runs(rf, dbp, rid)
              Ok(xs): xs
              Error(_): []
            end
            chks = case ControlPlane.list_checks_for_run(rf, dbp, rid)
              Ok(xs): xs
              Error(_): []
            end
            Mcp.tool_ok(
              rpc_id,
              "Run #{run_r.id}: status=#{run_r.status}, #{steps.size} step(s), #{chks.size} check(s).",
              Some(
                Json.Object({
                  "run": run_r.to_json,
                  "steps": steps.to_json,
                  "checks": chks.to_json
                })
              )
            )
        end
      else if name == "danaflow_search"
        q = case req_text(args, "query")
          Ok(v): v
          Error(e): return Mcp.tool_error(rpc_id, e)
        end
        lim = args.int_at("limit") or 20
        case ControlPlane.search_control_plane(rf, dbp, q, lim)
          Error(se): Mcp.tool_error(rpc_id, store_err_text(se))
          Ok(hits): Mcp.tool_ok(
            rpc_id,
            "Found #{hits.size} BM25+ hit(s) for '#{q}'.",
            Some(Json.Object({"hits": hits.to_json}))
          )
        end
      else if name == "danaflow_doctor"
        case Config.load_manifest(rf, Runner.manifest_path(env), env)
          Error(ce): Mcp.tool_error(rpc_id, Config.config_err_text(ce))
          Ok(m):
            stored = case ControlPlane.list_assets(rf, dbp)
              Ok(xs): xs
              Error(_): []
            end
            doc = if not stored.empty?
              Executor.doctor_report_from_cached(rf, m, stored)
            else
              Executor.doctor_report(rf, cmd, net, env, m)
            end
            Mcp.tool_ok(
              rpc_id,
              "Doctor ok=#{doc.bool_at("ok") == Some(true)}",
              Some(doc)
            )
        end
      else if name == "danaflow_list_virtual_envs"
        case ControlPlane.list_virtual_envs(rf, dbp)
          Error(se): Mcp.tool_error(rpc_id, store_err_text(se))
          Ok(snaps): Mcp.tool_ok(
            rpc_id,
            "#{snaps.size} Virtual Environment snapshot(s).",
            Some(Json.Object({"snapshots": snaps.to_json}))
          )
        end
      else if name == "danaflow_verify_ledger"
        case args.text_at("run_id")
          Some(rid) if not rid.trim.empty?:
            case ControlPlane.build_proof_receipt(rf, dbp, rid.trim)
              Error(se): Mcp.tool_error(rpc_id, store_err_text(se))
              Ok(receipt): Mcp.tool_ok(rpc_id, "Verified ledger & built Run Proof Receipt for #{rid}.", Some(receipt))
            end
          Some(_) | None:
            case ControlPlane.verify_ledger(rf, dbp)
              Error(se): Mcp.tool_error(rpc_id, store_err_text(se))
              Ok(rep): Mcp.tool_ok(
                rpc_id,
                "Ledger verified (#{rep.audit.entry_count} entries, tip=#{rep.audit.last_hash}).",
                Some(
                  Json.Object({
                    "verified": Json.Boolean(true),
                    "entry_count": Json.int(rep.audit.entry_count),
                    "tip_hash": Json.String(rep.audit.last_hash),
                    "invariants_checked": Json.int(rep.invariants_checked)
                  })
                )
              )
            end
        end
      else if name == "danaflow_plan"
        sels = str_list_arg(args, "selectors")
        fa = args.text_at("from_asset")
        stale = args.bool_at("stale_only") or false
        case Runner.preview_plan(rf, env, sels, fa, stale)
          Error(e): Mcp.tool_error(rpc_id, e)
          Ok((m, plan)):
            mmd = Dag.to_mermaid(m, plan)
            Mcp.tool_ok(
              rpc_id,
              "Planned #{plan.selected.size} asset(s) across #{plan.waves.size} wave(s).",
              Some(
                Json.Object({
                  "selected": plan.selected.to_json,
                  "waves": plan.waves.to_json,
                  "mermaid": Json.String(mmd)
                })
              )
            )
        end
      else if name == "danaflow_stage_materialize"
        sels = str_list_arg(args, "selectors")
        label = args.text_at("label") or "MCP Stage Preview"
        part = args.text_at("partition")
        case Runner.run_pipeline_sync(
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
          "mcp_stage",
          "mcp"
        )
          Error(e): Mcp.tool_error(rpc_id, e)
          Ok(res):
            wid = case res.world_opt
              Some(w): w.world_id
              None: ""
            end
            resp = Mcp.tool_ok(
              rpc_id,
              "Staged #{res.steps.size} asset(s) in World #{wid} (prod untouched).",
              Some(
                Json.Object({
                  "run": res.run_rec.to_json,
                  "world": res.world_opt.to_json,
                  "diffs": res.diffs.to_json
                })
              )
            )
            publish_live(resp, "mcp.stage")
        end
      else if name == "danaflow_stage_diff"
        wid = case req_text(args, "world_id")
          Ok(v): v
          Error(e): return Mcp.tool_error(rpc_id, e)
        end
        case ControlPlane.get_world_meta(rf, dbp, wid)
          Error(se): Mcp.tool_error(rpc_id, store_err_text(se))
          Ok(None): Mcp.tool_error(rpc_id, "stage world '#{wid}' not found")
          Ok(Some(wm)):
            diff_j = case Json.parse(wm.diff_json)
              Ok(j): j
              Error(_): Json.Array([])
            end
            Mcp.tool_ok(
              rpc_id,
              "Stage World #{wm.world_id} (#{wm.status}): #{wm.label}",
              Some(Json.Object({"world": wm.to_json, "diffs": diff_j}))
            )
        end
      else if name == "danaflow_propose_promotion"
        wid = case req_text(args, "world_id")
          Ok(v): v
          Error(e): return Mcp.tool_error(rpc_id, e)
        end
        summary = case req_text(args, "summary")
          Ok(v): v
          Error(e): return Mcp.tool_error(rpc_id, e)
        end
        case ControlPlane.stage_propose_promotion(files, dbp, clock, wid, summary)
          Error(se): Mcp.tool_error(rpc_id, store_err_text(se))
          Ok(updated):
            resp = Mcp.tool_ok(rpc_id, "Attached promotion proposal to #{wid}.", Some(updated))
            publish_live(resp, "mcp.propose")
        end
      else if name == "danaflow_materialize"
        sels = str_list_arg(args, "selectors")
        fa = args.text_at("from_asset")
        stale = args.bool_at("stale_only") or false
        part = args.text_at("partition")
        async_q = args.bool_at("async_queue") or false
        if async_q
          case Runner.queue_and_broadcast(files, cmd, net, clock, rng, env, sels, fa, stale, part, "mcp", "mcp")
            Error(e): Mcp.tool_error(rpc_id, e)
            Ok(r):
              resp = Mcp.tool_ok(rpc_id, "Queued run #{r.id} for background worker.", Some(Json.Object({"run": r.to_json})))
              publish_live(resp, "mcp.queue")
          end
        else
          case Runner.run_pipeline_sync(files, cmd, net, clock, rng, env, sels, fa, stale, part, false, "", "mcp", "mcp")
            Error(e): Mcp.tool_error(rpc_id, e)
            Ok(res):
              resp = Mcp.tool_ok(
                rpc_id,
                "Run #{res.run_rec.id} finished with status=#{res.run_rec.status}.",
                Some(Json.Object({"run": res.run_rec.to_json, "steps": res.steps.to_json}))
              )
              publish_live(resp, "mcp.materialize")
          end
        end
      else if name == "danaflow_backfill"
        ak = case req_text(args, "asset_key")
          Ok(v): v
          Error(e): return Mcp.tool_error(rpc_id, e)
        end
        pkeys = str_list_arg(args, "partition_keys")
        return Mcp.tool_error(rpc_id, "partition_keys must be non-empty") if pkeys.empty?
        var run_summaries = []
        for pk in pkeys
          case Runner.run_pipeline_sync(files, cmd, net, clock, rng, env, [ak], None, false, Some(pk), false, "", "backfill", "mcp")
            Ok(res): run_summaries = run_summaries.append(res.run_rec.to_json)
            Error(e): return Mcp.tool_error(rpc_id, "backfill failed on partition '#{pk}': #{e}")
          end
        end
        resp = Mcp.tool_ok(
          rpc_id,
          "Backfilled #{pkeys.size} partition(s) for '#{ak}'.",
          Some(Json.Object({"runs": Json.Array(run_summaries)}))
        )
        publish_live(resp, "mcp.backfill")
      else if name == "danaflow_promote_env"
        wid = case req_text(args, "world_id")
          Ok(v): v
          Error(e): return Mcp.tool_error(rpc_id, e)
        end
        target_env = args.text_at("target_env") or "prod"
        case Runner.promote_world_live(files, cmd, net, clock, env, wid, target_env, "mcp")
          Error(e): Mcp.tool_error(rpc_id, e)
          Ok(snap):
            resp = Mcp.tool_ok(
              rpc_id,
              "Promoted #{wid} -> #{snap.env_name} v#{snap.version}.",
              Some(Json.Object({"snapshot": snap.to_json}))
            )
            publish_live(resp, "mcp.promote")
        end
      else if name == "danaflow_rollback_env"
        ver = case args.int_at("version")
          Some(v): v
          None: return Mcp.tool_error(rpc_id, "missing required integer 'version'")
        end
        env_target = args.text_at("env_name") or "prod"
        case Runner.rollback_env_live(files, cmd, net, clock, env, env_target, ver, "mcp")
          Error(e): Mcp.tool_error(rpc_id, e)
          Ok(snap):
            resp = Mcp.tool_ok(
              rpc_id,
              "Rolled back #{snap.env_name} to v#{ver} (active snapshot v#{snap.version}).",
              Some(Json.Object({"snapshot": snap.to_json}))
            )
            publish_live(resp, "mcp.rollback")
        end
      else if name == "danaflow_toggle_schedule"
        sk = case req_text(args, "schedule_key")
          Ok(v): v
          Error(e): return Mcp.tool_error(rpc_id, e)
        end
        en = case args.bool_at("enabled")
          Some(b): b
          None: return Mcp.tool_error(rpc_id, "missing boolean 'enabled'")
        end
        case ControlPlane.toggle_schedule(files, dbp, clock, sk, en, "mcp")
          Error(se): Mcp.tool_error(rpc_id, store_err_text(se))
          Ok(rec):
            resp = Mcp.tool_ok(
              rpc_id,
              "Schedule #{rec.key} enabled=#{rec.enabled}.",
              Some(Json.Object({"schedule": rec.to_json}))
            )
            publish_live(resp, "mcp.schedule_toggle")
        end
      else if name == "danaflow_list_metrics"
        case Config.load_manifest(rf, Runner.manifest_path(env), env)
          Error(ce): Mcp.tool_error(rpc_id, Config.config_err_text(ce))
          Ok(m):
            pol_k = Metrics.policy_min_group_size(rf, m)
            Mcp.tool_ok(
              rpc_id,
              "#{m.metrics.size} governed metric(s) (policy min_group_size=#{pol_k}).",
              Some(
                Json.Object({
                  "project": Json.String(m.project.name),
                  "policy_min_group_size": Json.int(pol_k),
                  "metrics": m.metrics.to_json
                })
              )
            )
        end
      else if name == "danaflow_query_metric"
        mk = case req_text(args, "metric_key")
          Ok(v): v
          Error(e): return Mcp.tool_error(rpc_id, e)
        end
        m = case Config.load_manifest(rf, Runner.manifest_path(env), env)
          Ok(man): man
          Error(ce): return Mcp.tool_error(rpc_id, Config.config_err_text(ce))
        end
        dims = str_list_arg(args, "dimensions")
        var flts = []
        for fitem in args.list_at("filters") or []
          case fitem
            Json.Object(fm):
              col = (fitem.text_at("column") or "").trim
              if not col.empty?
                fop = (fitem.text_at("op") or "=").trim
                fval = case fm.get("value")
                  Some(Json.String(s)): s
                  Some(v): v.to_text
                  None: ""
                end
                flts = flts.append(Metrics.MetricFilter(column: col, op: fop, value: fval))
              end
            Json.Null | Json.Boolean(_) | Json.Number(_) | Json.String(_) | Json.Array(_): Unit
          end
        end
        role_floor = if principal.role == "admin"
          0
        else
          Rbac.ceiling_min_group_size(Rbac.ceiling_for_role(principal.role, m))
        end
        mreq = Metrics.MetricQueryRequest(
          metric_key: mk,
          dimensions: dims,
          filters: flts,
          limit: args.int_at("limit") or 100,
          virtual_env: args.text_at("virtual_env")
        )
        case Metrics.execute_metric_query_with_floor(rf, cmd, net, env, m, mreq, role_floor)
          Error(e): Mcp.tool_error(rpc_id, e)
          Ok(qres):
            Mcp.tool_ok(
              rpc_id,
              "Metric '#{qres.metric_key}': #{qres.rows.size} row(s), #{qres.suppressed_groups} suppressed group(s) (k>=#{qres.min_group_size_enforced}).",
              Some(qres.to_json)
            )
        end
      else if name == "danaflow_list_dashboards"
        case ControlPlane.list_dashboards(rf, dbp)
          Error(se): Mcp.tool_error(rpc_id, store_err_text(se))
          Ok(cards):
            Mcp.tool_ok(
              rpc_id,
              "#{cards.size} saved governed dashboard card(s).",
              Some(Json.Object({"dashboards": cards.to_json}))
            )
        end
      else if name == "danaflow_list_sources"
        case Config.load_manifest(rf, Runner.manifest_path(env), env)
          Error(ce): Mcp.tool_error(rpc_id, Config.config_err_text(ce))
          Ok(m):
            states = if rf.exists?(dbp)
              case ControlPlane.list_source_states(rf, dbp)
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
                  "state": case by_k.get(s.key)
                    Some(st): st.to_json
                    None: Json.Null
                  end
                })
              end
            )
            Mcp.tool_ok(
              rpc_id,
              "#{m.sources.size} configured ingestion source(s).",
              Some(Json.Object({"project": Json.String(m.project.name), "sources": Json.Array(items)}))
            )
        end
      else if name == "danaflow_sync_source"
        sk = case req_text(args, "source_key")
          Ok(v): v
          Error(e): return Mcp.tool_error(rpc_id, e)
        end
        m = case Config.load_manifest(rf, Runner.manifest_path(env), env)
          Ok(man): man
          Error(ce): return Mcp.tool_error(rpc_id, Config.config_err_text(ce))
        end
        full_ref = args.bool_at("full_refresh") or false
        stage? = args.bool_at("stage") or false
        rid = if stage?: "mcp_stage_#{rng.bytes(2).to_hex}" else: "mcp"
        stage_opt = if stage?: Some("stage_#{rid}") else: None
        case Ingest.sync_source(files, cmd, net, clock, env, m, sk, full_ref, stage_opt, rid, "mcp")
          Error(e): Mcp.tool_error(rpc_id, e)
          Ok(sres):
            resp = Mcp.tool_ok(
              rpc_id,
              "Synced '#{sres.source_key}' (#{sres.connector}): #{sres.rows_loaded} loaded, #{sres.quarantine_rows} quarantined -> #{sres.relation}.",
              Some(
                Json.Object({
                  "ok": Json.Boolean(sres.ok),
                  "source_key": Json.String(sres.source_key),
                  "connector": Json.String(sres.connector),
                  "relation": Json.String(sres.relation),
                  "quarantine_relation": Json.String(sres.quarantine_relation),
                  "dialect": Json.String(sres.dialect),
                  "write_mode": Json.String(sres.write_mode),
                  "drift_policy": Json.String(sres.drift_policy),
                  "rows_loaded": Json.int(sres.rows_loaded),
                  "row_count": Json.int(sres.row_count),
                  "quarantine_rows": Json.int(sres.quarantine_rows),
                  "new_watermark": case sres.new_watermark
                    Some(w): Json.String(w)
                    None: Json.Null
                  end,
                  "drift_events_json": Json.String(sres.drift_events_json)
                })
              )
            )
            publish_live(resp, "mcp.source_synced")
        end
      else if name == "danaflow_source_quarantine"
        sk = case req_text(args, "source_key")
          Ok(v): v
          Error(e): return Mcp.tool_error(rpc_id, e)
        end
        m = case Config.load_manifest(rf, Runner.manifest_path(env), env)
          Ok(man): man
          Error(ce): return Mcp.tool_error(rpc_id, Config.config_err_text(ce))
        end
        lim = args.int_at("limit") or 50
        case Ingest.preview_quarantine(rf, cmd, net, env, m, sk, lim)
          Error(e): Mcp.tool_error(rpc_id, e)
          Ok(qdata):
            cnt = (qdata.list_at("rows") or []).size
            Mcp.tool_ok(rpc_id, "Found #{cnt} quarantined row(s) for source '#{sk}'.", Some(qdata))
        end
      else if name == "danaflow_ci_diff"
        opts = CiDiff.CiDiffOptions(
          base_env: (args.text_at("base_env") or "prod").trim,
          head_env: (args.text_at("head_env") or "pr_stage").trim,
          selectors: str_list_arg(args, "selectors"),
          git_diff_ref: args.text_at("git_diff"),
          stale_only: args.bool_at("stale_only") or false,
          all_metrics: args.bool_at("all_metrics") or false,
          fail_on_breaking: args.bool_at("fail_on_breaking") or false,
          github_pr: None,
          github_repo: None,
          github_api_base: None
        )
        case CiDiff.run_ci_diff(files, cmd, net, clock, rng, env, opts, "mcp")
          Error(e): Mcp.tool_error(rpc_id, e)
          Ok(rep):
            resp = Mcp.tool_ok(
              rpc_id,
              "CI diff [#{rep.status}] (#{rep.base_env} -> #{rep.head_env}): #{rep.asset_diffs.size} asset diff(s), #{rep.metric_diffs.size} metric diff(s), #{rep.breaking_changes.size} breaking issue(s).",
              Some(rep.to_json)
            )
            publish_live(resp, "mcp.ci_diff")
        end
      else if name == "danaflow_list_contracts"
        case Config.load_manifest(rf, Runner.manifest_path(env), env)
          Error(ce): Mcp.tool_error(rpc_id, Config.config_err_text(ce))
          Ok(m):
            ak_filt = (args.text_at("asset_key") or "").trim
            cat = Contracts.build_contract_catalog(rf, dbp, m).filter(
              fn(c) ak_filt.empty? or c.asset == ak_filt end
            )
            Mcp.tool_ok(
              rpc_id,
              "#{cat.size} data contract(s) declared.",
              Some(Json.Object({"project": Json.String(m.project.name), "contracts": cat.to_json}))
            )
        end
      else if name == "danaflow_verify_contracts"
        m = case Config.load_manifest(rf, Runner.manifest_path(env), env)
          Ok(man): man
          Error(ce): return Mcp.tool_error(rpc_id, Config.config_err_text(ce))
        end
        case Contracts.verify_contracts(
          files,
          cmd,
          net,
          clock,
          env,
          m,
          args.text_at("asset_key"),
          args.text_at("contract_key"),
          args.text_at("virtual_env"),
          true,
          true,
          false,
          args.bool_at("strict") or false,
          "mcp"
        )
          Error(e): Mcp.tool_error(rpc_id, e)
          Ok(rep):
            resp = Mcp.tool_ok(
              rpc_id,
              "Contracts [#{rep.virtual_env}]: #{rep.passed}/#{rep.total} passing, #{rep.breached} breached, #{rep.stale} stale, #{rep.warned} warned.",
              Some(rep.to_json)
            )
            publish_live(resp, "mcp.contracts_verified")
        end
      else if name == "danaflow_blast_radius"
        ak = case req_text(args, "asset_key")
          Ok(v): v
          Error(e): return Mcp.tool_error(rpc_id, e)
        end
        m = case Config.load_manifest(rf, Runner.manifest_path(env), env)
          Ok(man): man
          Error(ce): return Mcp.tool_error(rpc_id, Config.config_err_text(ce))
        end
        if not m.assets.any?(fn(a) a.key == ak end)
          return Mcp.tool_error(rpc_id, "asset '#{ak}' not found")
        end
        dashes = if rf.exists?(dbp)
          case ControlPlane.list_dashboards(rf, dbp)
            Ok(ds): ds
            Error(_): []
          end
        else
          []
        end
        blast = Contracts.compute_blast_radius(m, ak, dashes)
        Mcp.tool_ok(
          rpc_id,
          "Blast radius for '#{ak}': #{blast.downstream_assets.size} downstream asset(s), #{blast.impacted_metrics.size} metric(s), #{blast.impacted_dashboards.size} dashboard(s), consumers=[#{blast.impacted_consumers.join(", ")}].",
          Some(blast.to_json)
        )
      else if name == "danaflow_ask_metrics"
        q = case req_text(args, "question")
          Ok(v): v
          Error(e): return Mcp.tool_error(rpc_id, e)
        end
        m = case Config.load_manifest(rf, Runner.manifest_path(env), env)
          Ok(man): man
          Error(ce): return Mcp.tool_error(rpc_id, Config.config_err_text(ce))
        end
        case Copilot.ask_metrics(
          files,
          cmd,
          net,
          clock,
          env,
          m,
          q,
          args.text_at("virtual_env"),
          true,
          "mcp"
        )
          Error(e): Mcp.tool_error(rpc_id, e)
          Ok(rep):
            resp = Mcp.tool_ok(rpc_id, "#{rep.answer} | #{rep.privacy_notice}", Some(rep.to_json))
            publish_live(resp, "mcp.copilot_asked")
        end
      else if name == "danaflow_triage_incident"
        m = case Config.load_manifest(rf, Runner.manifest_path(env), env)
          Ok(man): man
          Error(ce): return Mcp.tool_error(rpc_id, Config.config_err_text(ce))
        end
        case Copilot.triage_incident(
          files,
          cmd,
          net,
          clock,
          env,
          m,
          args.text_at("run_id"),
          args.text_at("asset_key"),
          args.text_at("contract_key"),
          true,
          "mcp"
        )
          Error(e): Mcp.tool_error(rpc_id, e)
          Ok(dossier):
            resp = Mcp.tool_ok(rpc_id, dossier.summary, Some(dossier.to_json))
            publish_live(resp, "mcp.copilot_triaged")
        end
      else if name == "danaflow_recommend_remediation"
        m = case Config.load_manifest(rf, Runner.manifest_path(env), env)
          Ok(man): man
          Error(ce): return Mcp.tool_error(rpc_id, Config.config_err_text(ce))
        end
        case Copilot.triage_incident(
          files,
          cmd,
          net,
          clock,
          env,
          m,
          args.text_at("run_id"),
          args.text_at("asset_key"),
          args.text_at("contract_key"),
          false,
          "mcp"
        )
          Error(e): Mcp.tool_error(rpc_id, e)
          Ok(dossier):
            out_j = Json.Object({
              "target_kind": Json.String(dossier.target_kind),
              "target_key": Json.String(dossier.target_key),
              "severity": Json.String(dossier.severity),
              "root_cause": Json.String(dossier.root_cause),
              "prior_green_snapshot": case dossier.prior_green_snapshot
                Some(v): Json.int(v)
                None: Json.Null
              end,
              "blast_radius": case dossier.blast_radius
                Some(b): b.to_json
                None: Json.Null
              end,
              "recommended_actions": dossier.recommended_actions.to_json
            })
            Mcp.tool_ok(
              rpc_id,
              "Recommended #{dossier.recommended_actions.size} safe remediation action(s) for #{dossier.target_key} (#{dossier.severity}).",
              Some(out_j)
            )
        end
      else if name == "danaflow_export_parquet"
        ak = (args.text_at("asset_key") or "").trim
        return Mcp.tool_error(rpc_id, "asset_key is required") if ak.empty?
        var pcols = []
        for item in args.list_at("partition_by") or []
          case item
            Json.String(s) if not s.trim.empty?: pcols = pcols.append(s.trim)
            Json.Null | Json.Boolean(_) | Json.Number(_) | Json.String(_) | Json.Array(_) | Json.Object(_):
              Unit
          end
        end
        case Runner.export_asset_parquet(
          rf,
          cmd,
          net,
          env,
          ak,
          args.text_at("output_path"),
          pcols,
          args.text_at("compression"),
          args.text_at("virtual_env")
        )
          Error(e): Mcp.tool_error(rpc_id, e)
          Ok(rep):
            rc = rep.int_at("row_count") or 0
            out_p = rep.text_at("output") or ""
            resp = Mcp.tool_ok(rpc_id, "Exported #{rc} row(s) of #{ak} to #{out_p}.", Some(rep))
            publish_live(resp, "mcp.parquet_exported")
        end
      else if name == "danaflow_inspect_parquet"
        pq_path = (args.text_at("path") or "").trim
        return Mcp.tool_error(rpc_id, "path is required") if pq_path.empty?
        lim = args.int_at("limit") or 10
        case Runner.inspect_parquet_path(rf, cmd, net, env, pq_path, lim)
          Error(e): Mcp.tool_error(rpc_id, e)
          Ok(rep):
            rc = rep.int_at("row_count") or 0
            ncols = (rep.list_at("columns") or []).size
            Mcp.tool_ok(
              rpc_id,
              "Parquet #{pq_path}: #{rc} row(s), #{ncols} column(s).",
              Some(rep)
            )
        end
      else if name == "danaflow_open_in_danabook"
        case Config.load_manifest(rf, Runner.manifest_path(env), env)
          Error(ce): Mcp.tool_error(rpc_id, Config.config_err_text(ce))
          Ok(m):
            case Bridge.open_in_danabook(
              rf,
              net,
              env,
              m,
              principal,
              args.text_at("asset_key"),
              args.text_at("metric_key"),
              args.text_at("run_id"),
              env.get("DANAFLOW_PUBLIC_URL")
            )
              Error(e): Mcp.tool_error(rpc_id, e)
              Ok(rep):
                nb_url = rep.text_at("notebook_url") or "offline handoff ready"
                Mcp.tool_ok(rpc_id, "DanaBook session: #{nb_url}.", Some(rep))
            end
        end
      else if name == "danaflow_list_bridge_proposals"
        case ControlPlane.list_bridge_proposals(rf, dbp)
          Error(se): Mcp.tool_error(rpc_id, store_err_text(se))
          Ok(props):
            st_f = (args.text_at("status") or "").trim.ascii_lowercase
            filtered = if st_f.empty?
              props
            else
              props.filter(fn(pr) pr.status == st_f end)
            end
            Mcp.tool_ok(
              rpc_id,
              "#{filtered.size} DanaBook promotion proposal(s).",
              Some(Json.Object({"proposals": filtered.to_json}))
            )
        end
      else
        Mcp.tool_error(rpc_id, "unknown tool '#{name}'")
      end
  end
end
