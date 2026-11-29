FROM node:22-slim AS frontend-builder

WORKDIR /build/frontend
COPY frontend/package.json frontend/package-lock.json ./
RUN npm ci --no-audit --no-fund
COPY frontend/ ./
RUN npm run build

FROM ubuntu:24.04 AS runtime

LABEL org.opencontainers.image.title="DanaFlow" \
      org.opencontainers.image.description="Declarative Polyglot Data Asset Orchestrator, Virtual Data Envs, Privacy Lineage, and MCP Control Plane" \
      org.opencontainers.image.source="https://github.com/robertguss/danaflow"

ENV DEBIAN_FRONTEND=noninteractive

RUN apt-get update && apt-get install -y --no-install-recommends \
    ca-certificates \
    curl \
    git \
    python3 \
    python3-venv \
    sqlite3 \
    postgresql-client \
    && rm -rf /var/lib/apt/lists/*

COPY --from=ghcr.io/astral-sh/uv:latest /uv /usr/local/bin/uv
COPY scripts/install-toolchain.sh /tmp/install-toolchain.sh
RUN chmod +x /tmp/install-toolchain.sh \
    && /tmp/install-toolchain.sh --bin-dir /usr/local/bin --venv-dir /opt/danaflow-venv --verify \
    && rm -f /tmp/install-toolchain.sh

WORKDIR /app

COPY . /app
COPY --from=frontend-builder /build/public /app/public

RUN chmod +x \
      /app/bin/danaflow \
      /app/bin/danaflow-entrypoint.sh \
      /app/bin/danaflow-runner.py \
      /app/bin/danaflow-pg.py \
      /app/bin/danaflow-duckdb.py \
      /app/bin/danaflow-ingest.py \
      /app/bin/danaflow-github.py \
      /app/bin/danaflow-smoke.py \
      /app/scripts/bootstrap-deps.sh \
      /app/scripts/install-toolchain.sh \
      /app/scripts/docker-smoke.sh \
    && /app/scripts/bootstrap-deps.sh --dest /app/.deps --strip-git \
    && groupadd --system danaflow \
    && useradd --system --gid danaflow --create-home --home-dir /home/danaflow danaflow \
    && mkdir -p /var/data \
    && chown -R danaflow:danaflow /app /var/data

ENV PATH="/opt/danaflow-venv/bin:/app/bin:/usr/local/bin:${PATH}" \
    DANAFLOW_ROOT="/app" \
    DANAFLOW_BIND="0.0.0.0" \
    DANAFLOW_AUTH="required" \
    DANAFLOW_ENV="prod" \
    DANAFLOW_MANIFEST="/var/data/project/danaflow.toml" \
    DANAFLOW_DB_PATH=".danaflow/danaflow.modb" \
    DANAFLOW_SESSIONS_DB_PATH=".danaflow/danaflow_sessions.modb" \
    PORT="8095"

VOLUME ["/var/data"]

USER danaflow

EXPOSE 8095

HEALTHCHECK --interval=30s --timeout=5s --start-period=20s --retries=3 \
  CMD curl -fsS "http://127.0.0.1:${PORT}/health" || exit 1

ENTRYPOINT ["/app/bin/danaflow-entrypoint.sh"]
