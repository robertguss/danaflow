FROM debian:bookworm-slim AS runtime

RUN apt-get update && apt-get install -y --no-install-recommends \
    ca-certificates \
    curl \
    git \
    python3 \
    sqlite3 \
    postgresql-client \
    && rm -rf /var/lib/apt/lists/*

# Note: In CI / Docker release builds, copy prebuilt mo, dana, sqlkeel, datakeel,
# and compiled Node frontend public/ bundle into /usr/local/bin & /app.
WORKDIR /app

COPY . /app

ENV PATH="/app/bin:/usr/local/bin:${PATH}" \
    DANAFLOW_ROOT="/app" \
    DANAFLOW_BIND="0.0.0.0" \
    DANAFLOW_AUTH="required" \
    DANAFLOW_ENV="prod" \
    DANAFLOW_DB_PATH="/var/data/danaflow.modb" \
    PORT="8095"

RUN chmod +x /app/bin/danaflow

EXPOSE 8095

HEALTHCHECK --interval=30s --timeout=5s --start-period=15s --retries=3 \
  CMD curl -fsS "http://127.0.0.1:${PORT}/health" || exit 1

CMD ["sh", "-c", "danaflow serve \"${DANAFLOW_MANIFEST:-/app/danaflow.toml}\" --bind 0.0.0.0 --port \"${PORT:-8095}\" --env \"${DANAFLOW_ENV:-prod}\""]
