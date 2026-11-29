# DanaFlow

**Asset-oriented Data Orchestrator, Typed Modeling Engine (dbt / SQLMesh replacement), Speculative Data-Diff & Privacy Control Plane** uniting **Mo**, **Arvo**, **MoDB**, **Dana**, and the **Keel Data Stack**.

- **Zero Two-DAG Hell:** Orchestrate typed `.dana` models, pure `.sql` models (verified statically by `sqlkeel`), Keel CLIs (`fetchkeel`, `dapkeel`, `datakeel`, `loadkeel`, `feakeel`, `scorekeel`, `driftkeel`, `auditkeel`, `maskkeel`), Python (`uv`), and shell commands from one `danaflow.toml`.
- **Virtual Data Environments & 1-Click Rollback:** Physical tables are content-addressed (`df_phys.<tbl>__<fp8>` on Postgres, `df_phys_<tbl>__<fp8>` on SQLite). Environments (`prod`, `dev`, `pr_*`) swap views atomically inside transactions with zero copied data for unchanged upstreams.
- **Zero-Dependency PostgreSQL Driver (`SCRAM-SHA-256` + TLS):** [bin/danaflow-pg.py](bin/danaflow-pg.py) implements the PostgreSQL v3 wire protocol using only Python's standard library (`exec`, `query-json`, `inspect`) so Postgres Virtual Envs, live previews, and Render Managed Postgres TLS work with zero `libpq` / `psycopg` install required.
- **Speculative Stage Runs & Before/After Data Diffs:** Preview changes with `--stage` (`dana dry-run --json`, live baseline-vs-candidate row & schema column diffs with fan-out warnings, and `MoDB Speculative Worlds`) before touching production.
- **Native Keel Telemetry & Drift Gates:** Captures structured PSI scores (`drift_psi_txt`) and blocking/advisory verdicts directly from `driftkeel`, `auditkeel`, and `evalkeel` JSON outputs alongside 14-run rolling-median anomaly detection.
- **Column-Level & `[pii]`/`[ferpa]` Privacy Lineage + DanaBook Loop:** Combines `dana explain` sensitivity provenance with `sqlkeel lineage` column blast-radius graphs and 1-click **Open in DanaBook** (`DANAFLOW` -> `DANABOOK_URL/explorer?...`) deep-links.
- **Zero-Ops Single Control Plane → Laptop to Render:** Runs locally via `bin/danaflow dev` (zero login friction, `fnox exec --` secrets) and deploys cleanly to Render with Persistent Disk, `Arvo.Auth`, crash-safe recovery, webhook/Slack alerts, and SHA-256 hash-chained `_modb_audit` Run Proof Receipts.
- **AI-Native Operations (`POST /mcp` + `bin/danaflow mcp`):** 33 MCP tools & 7 resources for incident triage, safe speculative dry-runs, governed BI queries, ingestion drift quarantine, data contract/SLA verification, NL-to-metric copilot, DuckDB/Parquet export & inspection, PR impact diffs, and approval proposals.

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
- **MCP 2025-03-26 (25 tools, 6 resources):** Includes metrics (`danaflow_list_metrics`, `danaflow_query_metric`, `danaflow_list_dashboards`, resource `danaflow://metrics`), ingestion sources (`danaflow_list_sources`, `danaflow_sync_source`, `danaflow_source_quarantine`, resource `danaflow://sources`), and PR CI diffs (`danaflow_ci_diff`).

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

## Automated PR Data Impact & Metric Diff Bot (`danaflow ci-diff`)

Execute PR changes inside an isolated named Virtual Data Environment (`pr_<N>`) against a live `prod` baseline, catch breaking schema/privacy regressions before merge, and post idempotent Markdown PR impact reports:

```bash
# 1. Scaffold .github/workflows/danaflow-pr-diff.yml in one command
./bin/danaflow init --ci --write

# 2. Run isolated PR impact diff from git changes and post/update PR comment
./bin/danaflow ci-diff examples/academy-lake/danaflow.toml \
  --base prod --head pr_42 --git-diff origin/main \
  --fail-on-breaking --markdown --github-pr 42 --repo owner/repo
```

- **CLI Flags (`danaflow ci-diff`):** Supports `--base`, `--head`, `--select` (repeatable), `--git-diff <ref>`, `--stale`, `--all-metrics`, `--fail-on-breaking`, `--markdown` / `--format markdown`, `--output <file>`, `--github-pr <num>`, `--repo <owner/repo>`, and `--github-api-base <url>`.
- **Isolated PR Virtual Envs:** Executes impacted assets and downstream dependents (`key+`) in `pr_<N>` (`pr_42__<tbl>` on SQLite, `pr_42.<tbl>` on PostgreSQL) without touching `prod`.
- **Breaking Schema & FERPA Regression Gates:** Flags removed columns (`breaking_changes`), fanout warnings, quarantined drift rows, and governed metric k-anonymity regressions (e.g., `base_suppressed_groups -> head_suppressed_groups` under `min_group_size`) alongside base-vs-head KPI deltas and a cryptographic MoDB `_modb_audit` ledger proof hash.
- **Idempotent GitHub PR Comments (`bin/danaflow-github.py`):** Uses `GITHUB_TOKEN`/`GH_TOKEN` from the environment and embeds `<!-- danaflow-ci-diff:<marker> -->` so repeated PR pushes update the existing comment via `PATCH` instead of spamming PR threads.
- **Control Plane UI + API + MCP:** Trigger diffs and preview PR Markdown interactively in **Runs & Stages (`GET /runs`)**, via `POST /api/ci-diff`, or through the MCP tool `danaflow_ci_diff`.

## Declarative Data Contracts, Freshness SLAs & Blast-Radius Triage (`danaflow verify`)

Declare machine-enforced contracts directly in `danaflow.toml` with `[contract.*]` blocks covering schema column types, row-count bounds, `not_null`, composite `unique`, `accepted_values`, numeric `range`, and `freshness_sla` durations:

```toml
[contract.stg_enrollments_sla]
asset = "stg_enrollments"
owner = "data-eng"
consumers = ["ir-team", "board-reporting"]
severity = "block"
freshness_sla = "24h"
min_rows = 20
not_null = ["student_id", "course_id", "gpa", "status"]
unique = ["student_id,course_id,term"]
accepted_values = { status = ["completed", "withdrawn", "enrolled"] }
range = { gpa = "0.0..4.0" }
schema = { student_id = "text", gpa = "float", status = "text" }
```

- **CLI & ODCS v3.0.0 Export:**
  - `danaflow verify [ASSET] [MANIFEST] [--contract KEY] [--venv NAME] [--strict] [--notify]` — evaluates rules against SQLite or PostgreSQL Virtual Environments, records ledger-audited contract state in MoDB, and optionally dispatches Slack/webhook breach alerts.
  - `danaflow contracts [MANIFEST] [--export-odcs] [--asset KEY] [--contract KEY]` — lists contracts + downstream blast radius or exports Open Data Contract Standard (`apiVersion: v3.0.0`) YAML.
- **Downstream Blast Radius & CI Gating:** Computes affected downstream assets, governed metrics, saved dashboard cards, consumers, and privacy tags on every evaluation, and gates `danaflow ci-diff` automatically when a PR breaches an asset contract.
- **Background SLA Sweep & UI (`GET /contracts`):** Periodic scheduler ticks monitor `freshness_sla` transitions without alert spam; the **Contracts & SLAs** page offers 1-click **Verify Now**, ODCS YAML export, violation drill-down, and 1-click Virtual Env **Rollback**.
- **MCP 2025-03-26 (28 tools, 7 resources):** Adds `danaflow_list_contracts`, `danaflow_verify_contracts`, `danaflow_blast_radius`, and resource `danaflow://contracts`.

## Governed AI Data Analyst & Autonomous Incident Copilot (`danaflow ask` + `danaflow triage`)

Ask analytics questions in plain English or diagnose multi-signal pipeline incidents in one command with strict zero-PII guarantees:

```bash
# 1. Natural-language governed metric query (enforces FERPA k-anonymity automatically)
./bin/danaflow ask "Average GPA by department for 2026SP" examples/academy-lake/danaflow.toml

# 2. Autonomous root-cause triage across failed runs, contract breaches, quarantine & Blast Radius
./bin/danaflow triage examples/academy-lake/danaflow.toml [--asset KEY | --contract KEY | --run ID]
```

- **Zero Raw PII Exposure:** Every NL question compiles strictly through declared `[metric.*]` allowlists and mandatory `HAVING COUNT(*) >= k` FERPA k-anonymity suppression — raw rows never leave the database. Works 100% deterministically out of the box with zero API keys, and optionally uses an OpenAI-compatible planner via `DANAFLOW_LLM_URL` + `DANAFLOW_LLM_API_KEY` (automatically secret-scrubbed and allowlist-validated).
- **Autonomous Multi-Signal Triage:** Correlates failed step logs, blocking check verdicts, Keel PSI drift telemetry, breached `[contract.*]` rules, quarantined `[source.*]` rows, and downstream Blast Radius into ranked non-destructive remediations (`rollback_env`, `resume_run`, `stage_replay`, `inspect_quarantine`, `verify_contracts`).
- **Interactive Copilot UI (`GET /copilot`) + API + MCP:** Ask questions with compiled SQL transparency and 1-click *Pin to Metrics Dashboard*, run Auto-Triage, and persist session history in MoDB (`POST /api/copilot/ask`, `POST /api/copilot/triage`, `GET /api/copilot/history`, `POST /api/copilot/clear`). Adds MCP tools `danaflow_ask_metrics`, `danaflow_triage_incident`, and `danaflow_recommend_remediation` (31 tools, 7 resources total).

## DuckDB & Parquet / Object-Store Lakehouse Engine (`danaflow export` + `danaflow parquet`)

Run columnar SQL analytics, Hive-partitioned ZSTD Parquet materializations, and zero-copy S3 / Cloudflare R2 / MinIO lakehouse pipelines alongside SQLite and PostgreSQL using [bin/danaflow-duckdb.py](bin/danaflow-duckdb.py) (auto-bootstrapped via `uv --with duckdb` when `duckdb` is not preinstalled):

```toml
[env.local]
db = { Lake = "duckdb://.danaflow/lakehouse.duckdb" }

[source.ext_events]
kind = "parquet"
path = "s3://$LAKE_BUCKET/events/*.parquet"
write_mode = "view"
db = "Lake"

[asset.mart_department_scores]
sql = "sql/mart_department_scores.sql"
dialect = "duckdb"
db = "Lake"
materialization = "parquet"
parquet_path = ".danaflow/lake/mart_department_scores"
parquet_partition_by = ["term"]
parquet_compression = "zstd"
```

- **Virtual Envs & Zero-Copy Parquet Views:** `table`, `incremental_time`, `incremental_key`, `scd2`, and `parquet` materializations execute atomically in DuckDB (`df_phys.*` + `prod.*` / `pr_*` schemas with automatic `search_path` fallback). Non-`prod` Stage/PR runs automatically isolate `parquet_path` outputs (e.g., `...__pr_7`) so `danaflow ci-diff` never overwrites production Parquet files.
- **Ingestion, Contracts, Metrics & Copilot over Parquet:** `[source.*]` connectors (`file`, `rest`, `sql`, `parquet`) write cleanly into DuckDB (`replace | append | merge | view`) with schema drift quarantine, while `[metric.*]`, `[contract.*]`, `danaflow ask`, and `danaflow triage` query live DuckDB tables and Parquet views directly.
- **SQLite / DuckDB Export & Zero-Copy Inspect CLI + API + MCP:**
  - `./bin/danaflow materialize examples/duckdb-lakehouse/danaflow.toml` — materialize full CSV → quarantine → DuckDB → Hive-partitioned ZSTD Parquet pipeline.
  - `./bin/danaflow export <ASSET> [MANIFEST] [--to PATH_OR_S3] [--partition-by c1,c2] [--compression zstd]` — export SQLite or DuckDB relations to ZSTD Parquet (or configure `export_parquet = "..."` on any SQL asset).
  - `./bin/danaflow parquet <PATH_OR_GLOB_OR_S3> [--limit N]` — inspect schema, row counts, row groups, byte size, and sample rows with zero data copying (`GET /assets/:key` **Export Parquet** button, `POST /api/assets/:key/export-parquet`, `POST /api/parquet/inspect`).
  - **S3 / R2 / MinIO Env Vars:** `DANAFLOW_S3_ACCESS_KEY_ID` / `AWS_ACCESS_KEY_ID` / `R2_ACCESS_KEY_ID`, `DANAFLOW_S3_SECRET_ACCESS_KEY` / `AWS_SECRET_ACCESS_KEY` / `R2_SECRET_ACCESS_KEY`, `DANAFLOW_S3_REGION`, and `DANAFLOW_S3_ENDPOINT` / `R2_ENDPOINT` / `R2_ACCOUNT_ID` (all auto-redacted by `Engine.Scrub`).
  - **MCP 2025-03-26 (33 tools, 7 resources):** Adds `danaflow_export_parquet` and `danaflow_inspect_parquet`.

## Migration Importers (`import dbt` / `import runkeel`) & 1-Click Render Production Blueprint

Migrate existing dbt Core and Runkeel projects into full DanaFlow manifests (complete with declarative contracts and governed metrics), deploy in one click on Render, and verify every production invariant locally:

```bash
# 1. Import dbt target/manifest.json into assets, sources, [contract.*], and [metric.*]
./bin/danaflow import dbt path/to/target/manifest.json --dialect duckdb --write --report

# 2. Import Runkeel keel.toml into assets, cron schedules, env vars, and keels
./bin/danaflow import runkeel path/to/keel.toml --write --report

# 3. Scaffold a production Render Blueprint + verify deployment readiness end to end
./bin/danaflow init --render --write
./bin/danaflow smoke examples/academy-lake/danaflow.toml --port 18108
```

- **Rich `dbt` Migration (`danaflow import dbt`):** Supports `--dialect <sqlite|postgres|duckdb>`, `--db-name`, `--db-uri`, `--name`, `--output`, `--write`, and `--report`. Maps dbt models, snapshots, and seeds into `[asset.*]`, dbt sources into `[source.*]`, schema tests (`not_null`, `unique`, `accepted_values`) into blocking `[contract.*]` specs, Semantic Layer metrics into `[metric.*]` allowlists, and surfaces Jinja (`{{ ref(...) }}` / `{{ source(...) }}`) warnings clearly.
- **Rich `runkeel` Migration (`danaflow import runkeel`):** Translates Runkeel tasks, DAG dependencies, `[env]`/`[vars]`, cron triggers into `[schedule.*]`, and `sqlkeel`/`auditkeel`/`driftkeel`/`evalkeel`/`scorekeel` commands into native Keel assets.
- **Hardened Render Blueprint & Container (`render.yaml`, `Dockerfile`, `danaflow init --render`):** Provisions managed PostgreSQL (`danaflow-warehouse`), persistent `/var/data` disk for MoDB (`danaflow.modb`), non-root container execution (`USER danaflow`) with pre-baked `uv` + DuckDB venv, `ARVO_SECRET_KEY` (`>= 32`-byte SHA-256 key derivation), auto-generated `DANAFLOW_API_TOKEN`, S3/R2 lakehouse and Copilot LLM env vars, and fail-closed `DANAFLOW_AUTH=required` startup checks (`auth-check`).
- **8-Check (now 9-Check) Production Smoke Suite (`danaflow smoke`):** Exercises fail-closed missing/short secret rejection, Render key acceptance, `/health`, unauthenticated `401`/`303` blocking, Bearer API + `35`-tool/`7`-resource MCP + ledger verification, `POST /login` + `X-XSRF-TOKEN` CSRF enforcement (`403` vs `200`), scoped revocable `analyst` API token RBAC + revocation (`200` / `403` / `401`), and MoDB/session persistence across server restarts inside an isolated temp project copy.

## Portable Dev Setup, Turnkey Container & GitHub Actions (`CI`, `GHCR`, `ci-diff`)

Run DanaFlow cleanly on any fresh checkout or CI runner using pinned Mo package dependencies and SHA-256 verified release binaries:

```bash
# 1. Fetch pinned public Mo dependencies (arvo, modb, danabook) into .deps/
./scripts/bootstrap-deps.sh --verify

# 2. Install SHA-256 verified mo (v0.6.1), dana (v0.7.3), duckdb, and Keel wheels
sudo ./scripts/install-toolchain.sh --bin-dir /usr/local/bin --venv-dir /opt/danaflow-venv --verify

# 3. Build & verify the turnkey Ubuntu 24.04 Docker container + persistent /var/data restart
./scripts/docker-smoke.sh
```

- **Portable Mo Package Graph ([mo.toml](mo.toml), [scripts/bootstrap-deps.sh](scripts/bootstrap-deps.sh)):** Uses relative `.deps/*` paths instead of machine-specific directories and pins exact public commits for `arvo`, `modb`, and `danabook`.
- **Turnkey Ubuntu 24.04 Container ([Dockerfile](Dockerfile), [bin/danaflow-entrypoint.sh](bin/danaflow-entrypoint.sh)):** Multi-stage build compiling the Vite/React frontend alongside SHA-256 verified `mo` (`v0.6.1`), `dana` (`v0.7.3`), `duckdb`, and all 6 Keel wheels (`sqlkeel`, `auditkeel`, `driftkeel`, `evalkeel`, `scorekeel`, `fetchkeel`). Runs non-root as `USER danaflow`, auto-bootstraps an empty `/var/data/project` disk from `examples/academy-lake` on first boot, and keeps `.danaflow/danaflow.modb` + `.danaflow/danaflow_sessions.modb` durable across restarts (`ghcr.io/robertguss/danaflow:latest`).
- **CI/CD Pipelines ([.github/workflows/ci.yml](.github/workflows/ci.yml), [.github/workflows/release-container.yml](.github/workflows/release-container.yml)):** Runs backend Mo tests, HTTP/CSRF/RBAC smoke checks, DuckDB/Parquet E2E, Vitest + Vite builds, and Docker volume-persistence smoke checks on every push/PR, and publishes multi-tagged images (`latest`, `sha-*`, `v*`) to `ghcr.io`.
- **Reusable PR Data Impact Action ([.github/actions/ci-diff/action.yml](.github/actions/ci-diff/action.yml)):** Drop-in composite GitHub Action for downstream repositories:

```yaml
- uses: robertguss/danaflow/.github/actions/ci-diff@main
  with:
    manifest: danaflow.toml
    base: prod
    head: pr_stage
    select: stg_students+
    fail-on-breaking: true
    post-pr: true
```

## Enterprise RBAC, Scoped API Tokens, Role Policies & OIDC/SSO (M10)

- **Four-Role Hierarchy (`viewer < analyst < operator < admin`):** Enforced across HTTP routes, Inertia UI (`GovernanceAudit`, `ControlShell`, `Login`), CLI (`./bin/danaflow user`, `./bin/danaflow token`), and MCP (`35` tools, `7` resources returning `-32003` Forbidden when caller privileges are insufficient).
- **Revocable Scoped API Tokens (`df_live_*` / `df_agent_*`):** Powered by `Arvo.ApiTokens` with SHA-256 hashed secrets persisted in MoDB (`df_api_tokens`). Mint and revoke via Governance Audit UI, `POST /api/governance/tokens` + `POST /api/governance/tokens/:id/revoke`, or `./bin/danaflow token create|list|revoke`. `DANAFLOW_API_TOKEN` continues to authenticate as bootstrap `admin` (`scopes: ["*"]`).
- **Per-Role `dana.policy` Ceilings & Metric Floors:** Built via `Arvo.Dana.Policy` with optional `[rbac.role.<name>]` overrides in `danaflow.toml`; gates `preview_rows` on asset previews and enforces non-admin `min_group_size` floors on metric queries (`GET /api/governance/roles/:role/policy`).
- **OIDC / SSO Login:** Powered by `Arvo.Oidc` + `Arvo.Keyring` (`google`, `github`, `microsoft`, `okta`, or `custom` discovery URL) via `GET /auth/oidc/login` and `GET /auth/oidc/callback` with JIT user provisioning in MoDB (`df_user_meta`).

## Two-Way DanaFlow ↔ DanaBook Bridge

- **Open in DanaBook (`OpenInDanaBookButton`):** Launch interactive Dana exploration sessions directly from `AssetGraph`, `AssetDetail`, `RunsTimeline`, `MetricsStudio`, or `CopilotStudio` (`POST /api/bridge/open-in-danabook`, MCP `danaflow_open_in_danabook`), carrying role-derived `dana.policy` ceilings to DanaBook.
- **Staged Promotion Queue (`df_bridge_proposals`):** Promoting a cell from DanaBook files a reviewable proposal (`POST /api/bridge/proposals`, MCP `danaflow_list_bridge_proposals`) surfaced in Governance Audit (**Pending Notebook Promotions**). Accepting writes `assets/promoted/<key>.*` + modular `danaflow.promoted.toml` (`POST /api/bridge/proposals/:id/accept|reject`).
- **Paired Workbench Compose & Smoke Verification:** Run `docker compose -f docker-compose.workbench.yml up --build` or `MO=/tmp/mo-v061-bin/mo ./scripts/bridge-smoke.sh` (or `./scripts/bridge-smoke.sh` when `mo` is on `PATH`).
