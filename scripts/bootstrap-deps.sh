#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

DEST="$REPO_ROOT/.deps"
STRIP_GIT=0
VERIFY=0

ARVO_REPO="https://github.com/robertguss/arvo.git"
ARVO_SHA="debf633c7984ce4e804a1719a19843233c87b01c"

MODB_REPO="https://github.com/robertguss/modb.git"
MODB_SHA="49e0f4f7052e34ae2ef0e09cfb1770445cc232f9"

DANABOOK_REPO="https://github.com/robertguss/danabook.git"
DANABOOK_SHA="76679b1bd8357e07043efc3f6f11a539989ccd48"

usage() {
  cat <<'EOF'
Usage: bootstrap-deps.sh [OPTIONS]

Fetch pinned public Mo package dependencies (arvo, modb, danabook) into .deps/.

Options:
  --dest DIR     Target dependency folder (default: <repo>/.deps)
  --strip-git    Remove .git metadata after checkout (recommended for Docker builds)
  --verify       Verify checked-out commits and expected mo.toml manifests
  -h, --help     Show this help message
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --dest)
      DEST="${2:?--dest requires a directory path}"
      shift 2
      ;;
    --dest=*)
      DEST="${1#--dest=}"
      shift
      ;;
    --strip-git)
      STRIP_GIT=1
      shift
      ;;
    --verify)
      VERIFY=1
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      echo "bootstrap-deps.sh: unknown option '$1'" >&2
      usage >&2
      exit 2
      ;;
  esac
done

sync_dep() {
  local name="$1"
  local repo="$2"
  local sha="$3"
  local dir="$DEST/$name"

  if [[ -d "$dir/.git" ]]; then
    local cur
    cur="$(git -C "$dir" rev-parse HEAD 2>/dev/null || true)"
    if [[ "$cur" == "$sha" ]]; then
      echo "bootstrap-deps: $name already pinned at ${sha:0:12}"
      if [[ "$STRIP_GIT" -eq 1 ]]; then
        rm -rf "$dir/.git"
      fi
      return 0
    fi
  fi

  echo "bootstrap-deps: fetching $name@${sha:0:12} from $repo"
  rm -rf "$dir"
  mkdir -p "$dir"
  git -C "$dir" init -q
  git -C "$dir" remote add origin "$repo"
  git -C "$dir" fetch -q --depth 1 origin "$sha"
  git -C "$dir" checkout -q --detach FETCH_HEAD

  if [[ "$STRIP_GIT" -eq 1 ]]; then
    rm -rf "$dir/.git"
  fi
}

mkdir -p "$DEST"

sync_dep "arvo" "$ARVO_REPO" "$ARVO_SHA"
sync_dep "modb" "$MODB_REPO" "$MODB_SHA"
sync_dep "danabook" "$DANABOOK_REPO" "$DANABOOK_SHA"

verify_dep() {
  local name="$1"
  local sha="$2"
  shift 2
  local dir="$DEST/$name"

  if [[ ! -d "$dir" ]]; then
    echo "bootstrap-deps: missing directory $dir" >&2
    return 1
  fi
  if [[ -d "$dir/.git" ]]; then
    local actual
    actual="$(git -C "$dir" rev-parse HEAD 2>/dev/null || true)"
    if [[ "$actual" != "$sha" ]]; then
      echo "bootstrap-deps: SHA mismatch for $name: expected $sha, got ${actual:-none}" >&2
      return 1
    fi
  fi
  for rel in "$@"; do
    if [[ ! -f "$dir/$rel" ]]; then
      echo "bootstrap-deps: missing expected file $dir/$rel" >&2
      return 1
    fi
  done
  echo "bootstrap-deps: verified $name (${sha:0:12})"
}

if [[ "$VERIFY" -eq 1 ]]; then
  verify_dep "arvo" "$ARVO_SHA" "mo.toml" "packages/arvo-modb/mo.toml"
  verify_dep "modb" "$MODB_SHA" "mo.toml"
  verify_dep "danabook" "$DANABOOK_SHA" "packages/arvo-dana/mo.toml"
fi
