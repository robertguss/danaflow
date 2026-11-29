FROM node:22-slim AS frontend-builder

WORKDIR /build/frontend
COPY frontend/package.json frontend/package-lock.json ./
RUN npm ci --no-audit --no-fund
COPY frontend/ ./
RUN npm run build

FROM debian:bookworm-slim AS runtime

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
RUN uv venv /opt/danaflow-venv \
    && uv pip install --python /opt/danaflow-venv/bin/python duckdb

# Note: In CI / Render builds, bake prebuilt mo, dana, sqlkeel, auditkeel, driftkeel,
# evalkeel, and scorekeel binaries into /usr/local/bin before deployment.
WORKDIR /app

COPY . /app
COPY --from=frontend-builder /build/public /app/public

ENV PATH="/opt/danaflow-venv/bin:/app/bin:/usr/local/bin:${PATH}" \
    DANAFLOW_ROOT="/app" \
    DANAFLOW_BIND="0.0.0.0" \
    DANAFLOW_AUTH="required" \
    DANAFLOW_ENV="prod" \
    DANAFLOW_DB_PATH="/var/data/danaflow.modb" \
    PORT="8095"

RUN chmod +x /app/bin/danaflow /app/bin/danaflow-runner.py /app/bin/danaflow-pg.py /app/bin/danaflow-duckdb.py /app/bin/danaflow-ingest.py /app/bin/danaflow-github.py /app/bin/danaflow-smoke.py \
    && groupadd --system danaflow \
    && useradd --system --gid danaflow --create-home --home-dir /home/danaflow danaflow \
    && mkdir -p /var/data \
    && chown -R danaflow:danaflow /app /var/data

USER danaflow

EXPOSE 8095

HEALTHCHECK --interval=30s --timeout=5s --start-period=15s --retries=3 \
  CMD curl -fsS "http://127.0.0.1:${PORT}/health" || exit 1

CMD ["sh", "-c", "danaflow serve \"${DANAFLOW_MANIFEST:-/app/danaflow.toml}\" --bind 0.0.0.0 --port \"${PORT:-8095}\" --env \"${DANAFLOW_ENV:-prod}\""]
