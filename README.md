# DanaFlow

**Asset-oriented Data Orchestrator, Typed Modeling Engine (dbt / SQLMesh replacement), Speculative Data-Diff & Privacy Control Plane** uniting **Mo**, **Arvo**, **MoDB**, **Dana**, and the **Keel Data Stack**.

- **Zero Two-DAG Hell:** Orchestrate typed `.dana` models, pure `.sql` models (verified statically by `sqlkeel`), Keel CLIs (`fetchkeel`, `dapkeel`, `datakeel`, `loadkeel`, `feakeel`, `scorekeel`, `driftkeel`, `auditkeel`, `maskkeel`), Python (`uv`), and shell commands from one `danaflow.toml`.
- **Virtual Data Environments & 1-Click Rollback:** Physical tables are content-addressed (`df_phys.<tbl>__<fp8>` on Postgres, `df_phys_<tbl>__<fp8>` on SQLite). Environments (`prod`, `dev`, `pr_*`) swap views atomically inside transactions with zero copied data for unchanged upstreams.
- **Zero-Dependency PostgreSQL Driver (`SCRAM-SHA-256` + TLS):** [bin/danaflow-pg.py](bin/danaflow-pg.py) implements the PostgreSQL v3 wire protocol using only Python's standard library (`exec`, `query-json`, `inspect`) so Postgres Virtual Envs, live previews, and Render Managed Postgres TLS work with zero `libpq` / `psycopg` install required.
- **Speculative Stage Runs & Before/After Data Diffs:** Preview changes with `--stage` (`dana dry-run --json`, live baseline-vs-candidate row & schema column diffs with fan-out warnings, and `MoDB Speculative Worlds`) before touching production.
- **Native Keel Telemetry & Drift Gates:** Captures structured PSI scores (`drift_psi_txt`) and blocking/advisory verdicts directly from `driftkeel`, `auditkeel`, and `evalkeel` JSON outputs alongside 14-run rolling-median anomaly detection.
- **Column-Level & `[pii]`/`[ferpa]` Privacy Lineage + DanaBook Loop:** Combines `dana explain` sensitivity provenance with `sqlkeel lineage` column blast-radius graphs and 1-click **Open in DanaBook** (`DANAFLOW` -> `DANABOOK_URL/explorer?...`) deep-links.
- **Zero-Ops Single Control Plane → Laptop to Render:** Runs locally via `bin/danaflow dev` (zero login friction, `fnox exec --` secrets) and deploys cleanly to Render with Persistent Disk, `Arvo.Auth`, crash-safe recovery, webhook/Slack alerts, and SHA-256 hash-chained `_modb_audit` Run Proof Receipts.
- **AI-Native Operations (`POST /mcp` + `bin/danaflow mcp`):** 18 MCP tools & 4 resources for incident triage, safe speculative dry-runs, and approval proposals.

## Quickstart

```bash
# 1. Pre-flight check the built-in zero-PII showcase (SQLite + pure SQL + Dana FERPA)
./bin/danaflow doctor examples/academy-lake/danaflow.toml

# 2. Preview topological waves, fingerprints & Mermaid graph
./bin/danaflow plan examples/academy-lake/danaflow.toml --mermaid

# 3. Materialize locally (Virtual Env tables + prod views + MoDB audit ledger)
./bin/danaflow materialize examples/academy-lake/danaflow.toml

# 4. Launch the live Control Plane UI + Scheduler + MCP server
./bin/danaflow dev examples/academy-lake/danaflow.toml --port 8095
```

## Architecture: Confined Control Plane & Loopback Host Runner

Because Mo executes its HTTP/control-plane server inside a confined sandbox (cleared env vars, restricted binary search paths, Landlock/network guardrails), `bin/danaflow` automatically starts a lightweight loopback host command runner sidecar ([bin/danaflow-runner.py](bin/danaflow-runner.py)) bound strictly to `127.0.0.1:<ephemeral>` with a per-launch 256-bit Bearer token. Subprocess execution is pinned to that loopback authority via `net.allow_hosts`, allowing real `uv`, `fnox`, `dana`, `sqlkeel`, Keel CLIs, and Postgres helpers to run with the host's real toolchain environment (pass `DANAFLOW_NO_RUNNER=1` to force direct Mo `Command.run`).

Set `DANABOOK_URL` (e.g., `http://127.0.0.1:8080`) to enable context-preserving **Open in DanaBook** links directly from Asset Detail and Metrics Studio views.

## Governed Semantic Layer & Zero-Cost BI Studio

Declare certified metrics directly in `danaflow.toml`:

```toml
[metric.avg_gpa]
asset = "stg_enrollments"
label = "Average GPA"
measure = "avg"
column = "gpa"
format = "decimal"
dimensions = ["term", "department", "status"]
time_dimension = "term"
privacy_tags = ["ferpa"]
min_group_size = 5
certified = true
```

- **Compile-time Governance & FERPA/k-Anonymity:** `Engine.Metrics` validates dimensions and filters against explicit allowlists, blocks SQL injection, inherits `min_group_size` from `dana.policy` when privacy tags or Dana assets apply, enforces `HAVING COUNT(*) >= k`, and counts `suppressed_groups`.
- **Interactive BI Studio (`GET /metrics`):** Zero-dependency React + SVG charts (`bar`, `line`, `kpi`, `table`), Virtual Data Environment selector, suppression alert banner, compiled SQL viewer, and persistent Saved Dashboard Cards stored in `.danaflow.modb` (`POST /api/dashboards`).
- **CLI Commands:**
  - `danaflow metrics [MANIFEST]` — list declared metrics and effective policy thresholds.
  - `danaflow query <METRIC> [MANIFEST] [--by d1,d2] [--where col=val] [--limit N] [--venv NAME]` — run governed SQL queries against SQLite or PostgreSQL Virtual Environments.
- **MCP 2025-03-26 (24 tools, 6 resources):** Includes metrics (`danaflow_list_metrics`, `danaflow_query_metric`, `danaflow_list_dashboards`, resource `danaflow://metrics`) and ingestion sources (`danaflow_list_sources`, `danaflow_sync_source`, `danaflow_source_quarantine`, resource `danaflow://sources`).

## Declarative Zero-Vendor Ingestion & Schema Drift Quarantine

Replace third-party SaaS ELT connectors directly in `danaflow.toml` with `[source.*]` blocks:

```toml
[source.api_events]
kind = "rest"
url = "https://api.example.com/events"
headers = { Authorization = "Bearer ${EVENTS_API_TOKEN}" }
pagination = "cursor"
next_cursor_path = "meta.next_cursor"
write_mode = "merge"
primary_key = "id"
cursor_field = "updated_at"
drift_policy = "quarantine"
schema = { id = "text", updated_at = "text", amount = "float" }
```

- **Three Zero-Dependency Connectors (`bin/danaflow-ingest.py`):**
  - `kind = "rest"`: REST JSON / JSONL / CSV endpoints with `none | page | offset | cursor` pagination, `${VAR}` header secret injection (auto-redacted), and cursor watermark pushdown.
  - `kind = "file"`: Local or HTTP(S) CSV, JSON, and JSONL files with auto-detection and nested `records_path`.
  - `kind = "sql"`: Cross-database incremental replication between SQLite and PostgreSQL (`pg_wire` v3).
- **Schema Drift Policies (`strict | evolve | quarantine`):**
  - `strict`: Rejects unexpected/dropped columns or bad types before any write, leaving prior watermarks untouched.
  - `evolve`: Automatically executes `ALTER TABLE ADD COLUMN` / type widening when new fields arrive.
  - `quarantine`: Loads valid records into `target_table` and routes malformed/drifted payloads to `<table>__quarantine` for audit inspection.
- **Interactive Sources & Drift Studio (`GET /sources`) + CLI:** Inspect watermarks, drift events, and quarantined payloads in the UI or via `danaflow sources`, `danaflow sync <SOURCE> [--full-refresh] [--stage]`, and `danaflow quarantine <SOURCE> [--limit N]`.
