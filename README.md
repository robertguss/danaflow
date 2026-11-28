# DanaFlow

**Asset-oriented Data Orchestrator, Typed Modeling Engine (dbt / SQLMesh replacement), Speculative Data-Diff & Privacy Control Plane** uniting **Mo**, **Arvo**, **MoDB**, **Dana**, and the **Keel Data Stack**.

- **Zero Two-DAG Hell:** Orchestrate typed `.dana` models, pure `.sql` models (verified statically by `sqlkeel`), Keel CLIs (`fetchkeel`, `dapkeel`, `datakeel`, `loadkeel`, `feakeel`, `scorekeel`, `driftkeel`, `auditkeel`, `maskkeel`), Python (`uv`), and shell commands from one `danaflow.toml`.
- **Virtual Data Environments & 1-Click Rollback:** Physical tables are content-addressed (`__<fp8>`). Environments (`prod`, `dev`, `pr_*`) swap views atomically in transactions with zero copied data for unchanged upstreams.
- **Speculative Stage Runs & Before/After Data Diffs:** Preview changes with `--stage` (`dana dry-run --json`, shadow table diffs, and `MoDB Speculative Worlds`) before touching production.
- **Column-Level & `[pii]`/`[ferpa]` Privacy Lineage:** Combines `dana explain` sensitivity provenance with `sqlkeel lineage` column graphs in one open-source control plane.
- **Zero-Ops Single Binary (`50 MB` RAM) → Laptop to Render:** Runs locally via `bin/danaflow dev` (zero login friction, `fnox exec --` secrets) and deploys cleanly to Render with Persistent Disk, `Arvo.Auth`, crash-safe recovery, webhook/Slack alerts, and SHA-256 hash-chained `_modb_audit` Run Proof Receipts.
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

## Runtime & Sandbox Binary Requirements

DanaFlow runs subprocesses through Mo's confined `Command` sandbox, which resolves external CLI tools (`dana`, `sqlkeel`, `datakeel`, `uv`, `fnox`, `sqlite3`, `psql`, `python3`) strictly from `~/.local/bin`, `/usr/local/bin`, `/usr/bin`, or `/bin` (or `/opt/homebrew/bin` on macOS). On Render/Docker deployments, `Dockerfile` installs toolchain binaries into `/usr/local/bin`.
