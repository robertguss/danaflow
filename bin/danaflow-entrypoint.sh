#!/usr/bin/env bash
set -euo pipefail

MANIFEST_PATH="${DANAFLOW_MANIFEST:-/var/data/project/danaflow.toml}"
PROJECT_DIR="$(dirname "$MANIFEST_PATH")"

if [[ ! -f "$MANIFEST_PATH" ]]; then
  if [[ "$PROJECT_DIR" == "/var/data/project" || "${DANAFLOW_BOOTSTRAP_EXAMPLE:-0}" == "1" ]]; then
    echo "danaflow-entrypoint: initializing project workspace at $PROJECT_DIR from /app/examples/academy-lake" >&2
    mkdir -p "$PROJECT_DIR"
    tar -C /app/examples/academy-lake -cf - . | tar -C "$PROJECT_DIR" --keep-old-files -xf -
  fi
fi

mkdir -p "$PROJECT_DIR/.danaflow"

export DANAFLOW_MANIFEST="$MANIFEST_PATH"
export DANAFLOW_DB_PATH="${DANAFLOW_DB_PATH:-.danaflow/danaflow.modb}"
export DANAFLOW_SESSIONS_DB_PATH="${DANAFLOW_SESSIONS_DB_PATH:-.danaflow/danaflow_sessions.modb}"

exec danaflow serve "$DANAFLOW_MANIFEST" \
  --bind "${DANAFLOW_BIND:-0.0.0.0}" \
  --port "${PORT:-8095}" \
  --env "${DANAFLOW_ENV:-prod}"
