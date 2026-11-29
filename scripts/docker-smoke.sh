#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

IMAGE_TAG="${IMAGE_TAG:-danaflow:smoke-test}"
SMOKE_PORT="${SMOKE_PORT:-18109}"
SKIP_BUILD=0

RENDER_SECRET="rnd_prod_9K3mX8pL2vQ7wZ4nB6cF1hJ5tY0sR8dA"
API_TOKEN="df_docker_smoke_tok_1234567890"
ADMIN_EMAIL="smoke@danaflow.local"
ADMIN_PASSWORD="smoke-admin-password-123!"

usage() {
  cat <<'EOF'
Usage: docker-smoke.sh [OPTIONS]

Build the turnkey DanaFlow Docker image and run end-to-end container smoke tests,
including toolchain verification and persistent /var/data volume durability across restarts.

Options:
  --tag TAG       Docker image tag (default: danaflow:smoke-test)
  --port PORT     Loopback host port to bind (default: 18109)
  --skip-build    Skip `docker build` and test an existing image tag
  -h, --help      Show this help message
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --tag)
      IMAGE_TAG="${2:?--tag requires an image name}"
      shift 2
      ;;
    --port)
      SMOKE_PORT="${2:?--port requires a port number}"
      shift 2
      ;;
    --skip-build)
      SKIP_BUILD=1
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      echo "docker-smoke.sh: unknown option '$1'" >&2
      usage >&2
      exit 2
      ;;
  esac
done

RUN_ID="$$"
C1_NAME="danaflow-smoke-c1-${RUN_ID}"
C2_NAME="danaflow-smoke-c2-${RUN_ID}"
VOL_NAME="danaflow-smoke-vol-${RUN_ID}"

cleanup() {
  docker rm -f "$C1_NAME" "$C2_NAME" >/dev/null 2>&1 || true
  docker volume rm "$VOL_NAME" >/dev/null 2>&1 || true
}
trap cleanup EXIT INT TERM

if [[ "$SKIP_BUILD" -eq 0 ]]; then
  echo "docker-smoke: building image $IMAGE_TAG" >&2
  docker build -t "$IMAGE_TAG" "$REPO_ROOT" >&2
fi

echo "docker-smoke: verifying non-root user and pre-baked toolchain inside $IMAGE_TAG" >&2
docker run --rm --entrypoint bash "$IMAGE_TAG" -lc '
  set -euo pipefail
  test "$(id -un)" = "danaflow"
  mo --version
  dana --version
  sqlkeel --version
  auditkeel --version
  driftkeel --version
  evalkeel --version
  scorekeel --version
  fetchkeel --version
  python3 -c "import duckdb; print(\"duckdb\", duckdb.__version__)"
' >&2

docker volume create "$VOL_NAME" >/dev/null

start_container() {
  local cname="$1"
  docker run -d --name "$cname" \
    -p "127.0.0.1:${SMOKE_PORT}:8095" \
    -v "${VOL_NAME}:/var/data" \
    -e "DANAFLOW_AUTH=required" \
    -e "ARVO_SECRET_KEY=${RENDER_SECRET}" \
    -e "ARVO_INSECURE_COOKIES=1" \
    -e "DANAFLOW_API_TOKEN=${API_TOKEN}" \
    -e "DANAFLOW_ADMIN_EMAIL=${ADMIN_EMAIL}" \
    -e "DANAFLOW_ADMIN_PASSWORD=${ADMIN_PASSWORD}" \
    "$IMAGE_TAG" >/dev/null
}

wait_healthy() {
  local cname="$1"
  local url="http://127.0.0.1:${SMOKE_PORT}/health"
  local i=0
  while [[ $i -lt 140 ]]; do
    local running
    running="$(docker inspect -f '{{.State.Running}}' "$cname" 2>/dev/null || echo false)"
    if [[ "$running" != "true" ]]; then
      echo "docker-smoke: container $cname exited unexpectedly:" >&2
      docker logs "$cname" >&2 || true
      return 1
    fi
    if python3 - "$url" <<'PY' >/dev/null 2>&1
import json, sys, urllib.request
with urllib.request.urlopen(sys.argv[1], timeout=1.5) as r:
    d = json.loads(r.read().decode("utf-8"))
    sys.exit(0 if (r.status == 200 and d.get("ok") is True and d.get("auth_required") is True and d.get("ledger_initialized") is True) else 1)
PY
    then
      return 0
    fi
    sleep 0.25
    i=$((i + 1))
  done
  echo "docker-smoke: timed out waiting for $url; container logs:" >&2
  docker logs "$cname" >&2 || true
  return 1
}

echo "docker-smoke: starting container #1 ($C1_NAME)" >&2
start_container "$C1_NAME"
wait_healthy "$C1_NAME"

PRE_JSON="$(python3 - "http://127.0.0.1:${SMOKE_PORT}" "$API_TOKEN" <<'PY'
import json
import sys
import urllib.error
import urllib.request

base_url, token = sys.argv[1], sys.argv[2]

def call(path, method="GET", headers=None, body=None):
    req = urllib.request.Request(f"{base_url}{path}", data=body, method=method, headers=headers or {})
    try:
        with urllib.request.urlopen(req, timeout=10.0) as r:
            return r.status, r.read()
    except urllib.error.HTTPError as e:
        return e.code, e.read()

st_unauth_assets, _ = call("/api/assets")
mcp_tools_body = json.dumps({"jsonrpc": "2.0", "id": 1, "method": "tools/list", "params": {}}).encode()
st_unauth_mcp, _ = call("/mcp", method="POST", headers={"Content-Type": "application/json"}, body=mcp_tools_body)
assert st_unauth_assets == 401, f"expected 401 for unauth /api/assets, got {st_unauth_assets}"
assert st_unauth_mcp == 401, f"expected 401 for unauth /mcp, got {st_unauth_mcp}"

bearer = {"Authorization": f"Bearer {token}"}
st_assets, b_assets = call("/api/assets", headers=bearer)
assert st_assets == 200, f"expected 200 for bearer /api/assets, got {st_assets}"
assets = json.loads(b_assets.decode()).get("assets", [])
assert len(assets) > 0, f"expected non-empty assets, got {assets}"

st_tools, b_tools = call("/mcp", method="POST", headers={**bearer, "Content-Type": "application/json", "Accept": "application/json"}, body=mcp_tools_body)
assert st_tools == 200, f"expected 200 for /mcp tools/list, got {st_tools}"
tools = json.loads(b_tools.decode()).get("result", {}).get("tools", [])
assert len(tools) == 35, f"expected 35 MCP tools, got {len(tools)}"

mcp_res_body = json.dumps({"jsonrpc": "2.0", "id": 2, "method": "resources/list", "params": {}}).encode()
st_res, b_res = call("/mcp", method="POST", headers={**bearer, "Content-Type": "application/json", "Accept": "application/json"}, body=mcp_res_body)
assert st_res == 200, f"expected 200 for /mcp resources/list, got {st_res}"
resources = json.loads(b_res.decode()).get("result", {}).get("resources", [])
assert len(resources) == 7, f"expected 7 MCP resources, got {len(resources)}"

st_ledger, b_ledger = call("/api/governance/verify-ledger", method="POST", headers=bearer)
assert st_ledger == 200, f"expected 200 for verify-ledger, got {st_ledger}"
ledger = json.loads(b_ledger.decode())
assert ledger.get("verified") is True, f"ledger verify failed: {ledger}"
entries = int(ledger.get("entry_count", 0))
assert entries >= 1, f"expected >= 1 ledger entry, got {entries}"

print(json.dumps({
    "assets": len(assets),
    "mcp_tools": len(tools),
    "mcp_resources": len(resources),
    "entry_count": entries,
}))
PY
)"

PRE_ENTRIES="$(python3 -c 'import json,sys; print(json.loads(sys.argv[1])["entry_count"])' "$PRE_JSON")"

echo "docker-smoke: stopping container #1 and testing persistent volume restart with container #2" >&2
docker rm -f "$C1_NAME" >/dev/null
start_container "$C2_NAME"
wait_healthy "$C2_NAME"

POST_JSON="$(python3 - "http://127.0.0.1:${SMOKE_PORT}" "$API_TOKEN" "$PRE_ENTRIES" <<'PY'
import json
import sys
import urllib.request

base_url, token, pre_entries = sys.argv[1], sys.argv[2], int(sys.argv[3])
bearer = {"Authorization": f"Bearer {token}"}

req1 = urllib.request.Request(f"{base_url}/api/governance/verify-ledger", method="POST", headers=bearer)
with urllib.request.urlopen(req1, timeout=10.0) as r:
    assert r.status == 200
    ledger = json.loads(r.read().decode())
assert ledger.get("verified") is True
post_entries = int(ledger.get("entry_count", 0))
assert post_entries >= pre_entries, f"expected entries >= {pre_entries}, got {post_entries}"

req2 = urllib.request.Request(f"{base_url}/api/assets", method="GET", headers=bearer)
with urllib.request.urlopen(req2, timeout=10.0) as r:
    assert r.status == 200
    assets = json.loads(r.read().decode()).get("assets", [])
assert len(assets) > 0

print(json.dumps({
    "persisted_entries": post_entries,
    "assets_after_restart": len(assets),
}))
PY
)"

python3 - "$IMAGE_TAG" "$PRE_JSON" "$POST_JSON" <<'PY'
import json, sys
print(json.dumps({
    "ok": True,
    "image": sys.argv[1],
    "container_1": json.loads(sys.argv[2]),
    "container_2_restart": json.loads(sys.argv[3]),
}, indent=2))
PY
