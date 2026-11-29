#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
DANABOOK_ROOT="${DANABOOK_ROOT:-$(cd "$REPO_ROOT/../danabook" && pwd)}"

DF_PORT="${DF_PORT:-18125}"
DBK_PORT="${DBK_PORT:-18126}"
DF_TOKEN="bridge_smoke_df_token_123456"
DBK_TOKEN="bridge_smoke_dbk_token_123456"
SECRET_KEY="0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"

TMP_WORK="$(mktemp -d "${TMPDIR:-/tmp}/danaflow-bridge-smoke.XXXXXX")"
DF_PID=""
DBK_PID=""

cleanup() {
  if [[ -n "$DF_PID" ]]; then
    kill "$DF_PID" >/dev/null 2>&1 || true
    wait "$DF_PID" >/dev/null 2>&1 || true
  fi
  if [[ -n "$DBK_PID" ]]; then
    kill "$DBK_PID" >/dev/null 2>&1 || true
    wait "$DBK_PID" >/dev/null 2>&1 || true
  fi
  rm -rf "$TMP_WORK"
}
trap cleanup EXIT INT TERM

if [[ ! -x "$DANABOOK_ROOT/bin/danabook" ]]; then
  echo "bridge-smoke: missing DanaBook CLI at $DANABOOK_ROOT/bin/danabook" >&2
  exit 1
fi

mkdir -p "$TMP_WORK/df-proj" "$TMP_WORK/dbk-data" "$TMP_WORK/dbk-work"
cp -R "$REPO_ROOT/examples/academy-lake/." "$TMP_WORK/df-proj/"

echo "bridge-smoke: starting DanaBook on 127.0.0.1:${DBK_PORT}" >&2
(
  DANABOOK_DATA_DIR="$TMP_WORK/dbk-data" \
  DANABOOK_BIND="127.0.0.1" \
  DANABOOK_AUTH="required" \
  DANABOOK_AUTH_TOKEN="$DBK_TOKEN" \
  DANAFLOW_URL="http://127.0.0.1:${DF_PORT}" \
  DANAFLOW_API_TOKEN="$DF_TOKEN" \
  exec "$DANABOOK_ROOT/bin/danabook" serve \
    --bind 127.0.0.1 \
    --port "$DBK_PORT" \
    --work-dir "$TMP_WORK/dbk-work" \
    --db-path "danabook.modb"
) >"$TMP_WORK/danabook.log" 2>&1 &
DBK_PID=$!

echo "bridge-smoke: starting DanaFlow on 127.0.0.1:${DF_PORT}" >&2
(
  DANAFLOW_BIND="127.0.0.1" \
  DANAFLOW_AUTH="required" \
  ARVO_SECRET_KEY="$SECRET_KEY" \
  DANAFLOW_API_TOKEN="$DF_TOKEN" \
  DANAFLOW_PUBLIC_URL="http://127.0.0.1:${DF_PORT}" \
  DANABOOK_URL="http://127.0.0.1:${DBK_PORT}" \
  DANABOOK_API_TOKEN="$DBK_TOKEN" \
  exec "$REPO_ROOT/bin/danaflow" serve \
    "$TMP_WORK/df-proj/danaflow.toml" \
    --bind 127.0.0.1 \
    --port "$DF_PORT" \
    --env local
) >"$TMP_WORK/danaflow.log" 2>&1 &
DF_PID=$!

for pair in "DanaBook:http://127.0.0.1:${DBK_PORT}/health" "DanaFlow:http://127.0.0.1:${DF_PORT}/health"; do
  name="${pair%%:*}"
  url="${pair#*:}"
  i=0
  until curl -fsS "$url" >/dev/null 2>&1; do
    i=$((i + 1))
    if [[ $i -ge 120 ]]; then
      echo "bridge-smoke: timed out waiting for $name at $url" >&2
      cat "$TMP_WORK/danabook.log" >&2 || true
      cat "$TMP_WORK/danaflow.log" >&2 || true
      exit 1
    fi
    sleep 0.25
  done
done

echo "bridge-smoke: step 1 — Open in DanaBook from DanaFlow" >&2
OPEN_RES="$(curl -fsS -X POST "http://127.0.0.1:${DF_PORT}/api/bridge/open-in-danabook" \
  -H "Authorization: Bearer ${DF_TOKEN}" \
  -H "Content-Type: application/json" \
  -d '{"asset_key":"stg_enrollments"}')"
NB_ID="$(python3 -c 'import json,sys; d=json.loads(sys.argv[1]); assert d["connected"] is True, d; assert d["cell_count"] >= 2, d; print(d["notebook_id"])' "$OPEN_RES")"
test -f "$TMP_WORK/dbk-data/.danabook/policies/${NB_ID}.dana.policy"

echo "bridge-smoke: step 2 — stage promoted cell from DanaBook to DanaFlow" >&2
curl -fsS -X POST "http://127.0.0.1:${DBK_PORT}/api/notebooks/${NB_ID}/cells" \
  -H "Authorization: Bearer ${DBK_TOKEN}" \
  -H "Content-Type: application/json" \
  -d '{"cell_id":"c_promoted","kind":"sql","source":"SELECT term, COUNT(*) AS enrollment_count FROM stg_enrollments GROUP BY term;"}' >/dev/null

PROMOTE_RES="$(curl -fsS -X POST "http://127.0.0.1:${DBK_PORT}/api/notebooks/${NB_ID}/cells/c_promoted/promote" \
  -H "Authorization: Bearer ${DBK_TOKEN}" \
  -H "Content-Type: application/json" \
  -d '{"asset_key":"promoted_bridge_kpi","tags":["aggregate"],"schedule":"0 6 * * *","description":"Promoted via bridge smoke"}')"
PROP_ID="$(python3 -c 'import json,sys; d=json.loads(sys.argv[1]); p=d["proposal"]; assert p["status"]=="pending", d; print(p["id"])' "$PROMOTE_RES")"

echo "bridge-smoke: step 3 — enforce RBAC on accept + accept proposal into DanaFlow" >&2
AN_TOK_RES="$(curl -fsS -X POST "http://127.0.0.1:${DF_PORT}/api/governance/tokens" \
  -H "Authorization: Bearer ${DF_TOKEN}" \
  -H "Content-Type: application/json" \
  -d '{"name":"bridge-analyst","prefix":"df_live","role":"analyst"}')"
AN_TOKEN="$(python3 -c 'import json,sys; print(json.loads(sys.argv[1])["plaintext_token"])' "$AN_TOK_RES")"

FORBID_CODE="$(curl -s -o /dev/null -w "%{http_code}" -X POST \
  "http://127.0.0.1:${DF_PORT}/api/bridge/proposals/${PROP_ID}/accept" \
  -H "Authorization: Bearer ${AN_TOKEN}" \
  -H "Content-Type: application/json" \
  -d '{}')"
if [[ "$FORBID_CODE" != "403" ]]; then
  echo "bridge-smoke: expected analyst accept -> 403, got $FORBID_CODE" >&2
  exit 1
fi

ACC_RES="$(curl -fsS -X POST "http://127.0.0.1:${DF_PORT}/api/bridge/proposals/${PROP_ID}/accept" \
  -H "Authorization: Bearer ${DF_TOKEN}" \
  -H "Content-Type: application/json" \
  -d '{"note":"Verified by bridge smoke"}')"
python3 -c 'import json,sys; d=json.loads(sys.argv[1]); assert d["proposal"]["status"]=="accepted", d' "$ACC_RES"

test -f "$TMP_WORK/df-proj/assets/promoted/promoted_bridge_kpi.sql"
test -f "$TMP_WORK/df-proj/danaflow.promoted.toml"
grep -q "danaflow.promoted.toml" "$TMP_WORK/df-proj/danaflow.toml"

ASSETS_RES="$(curl -fsS -H "Authorization: Bearer ${DF_TOKEN}" "http://127.0.0.1:${DF_PORT}/api/assets")"
python3 -c 'import json,sys; keys=[a["key"] for a in json.loads(sys.argv[1])["assets"]]; assert "promoted_bridge_kpi" in keys, keys; print("bridge-smoke promoted asset synced:", keys)' "$ASSETS_RES" >&2

echo "bridge-smoke: two-way DanaFlow <-> DanaBook bridge PASSED" >&2
