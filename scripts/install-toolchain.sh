#!/usr/bin/env bash
set -euo pipefail

BIN_DIR="/usr/local/bin"
VENV_DIR="/opt/danaflow-venv"
SKIP_VENV=0
SKIP_KEEL=0
VERIFY=0

MO_VERSION="v0.6.1"
MO_SHA_LINUX_X86_64="148428c80f42972baf80fbed47451274225e267dd80fdb9e2060a383cbb365f8"
MO_SHA_DARWIN_ARM64="2b46ce58e9140606c48fe7e01b87ea725522bf1404650c626c9ce8c4850dc87c"

DANA_VERSION="v0.7.3"
DANA_SHA_LINUX_X86_64="a1566d472660dd391c5348987dd9e67f73aaf938e8178aada9ea43514a9622cd"
DANA_SHA_DARWIN_ARM64="a917e913177a1119317e5058f60ca49eb4a539cf00af6e55f3fcadaa0ae71945"

SQLKEEL_TAG="v0.2.0"
AUDITKEEL_TAG="v0.1.0"
DRIFTKEEL_TAG="v0.1.0"
EVALKEEL_TAG="v0.1.0"
SCOREKEEL_TAG="v0.1.0"
FETCHKEEL_TAG="v0.1.0"

usage() {
  cat <<'EOF'
Usage: install-toolchain.sh [OPTIONS]

Install SHA-256 verified Mo, Dana, DuckDB, and Keel binaries for DanaFlow.

Options:
  --bin-dir DIR    Destination for mo and dana binaries (default: /usr/local/bin)
  --venv-dir DIR   Destination for Python venv with duckdb + Keel tools (default: /opt/danaflow-venv)
  --skip-venv      Skip Python venv, duckdb, and Keel wheel installation
  --skip-keel      Install duckdb in venv without Keel wheels
  --verify         Verify installed binary --version outputs and duckdb import
  -h, --help       Show this help message
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --bin-dir)
      BIN_DIR="${2:?--bin-dir requires a path}"
      shift 2
      ;;
    --bin-dir=*)
      BIN_DIR="${1#--bin-dir=}"
      shift
      ;;
    --venv-dir)
      VENV_DIR="${2:?--venv-dir requires a path}"
      shift 2
      ;;
    --venv-dir=*)
      VENV_DIR="${1#--venv-dir=}"
      shift
      ;;
    --skip-venv)
      SKIP_VENV=1
      shift
      ;;
    --skip-keel)
      SKIP_KEEL=1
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
      echo "install-toolchain.sh: unknown option '$1'" >&2
      usage >&2
      exit 2
      ;;
  esac
done

OS_RAW="$(uname -s)"
ARCH_RAW="$(uname -m)"

case "${OS_RAW}:${ARCH_RAW}" in
  Linux:x86_64)
    TARGET="x86_64-linux"
    WHL_PLAT="manylinux2014_x86_64.manylinux_2_17_x86_64"
    MO_SHA="$MO_SHA_LINUX_X86_64"
    DANA_SHA="$DANA_SHA_LINUX_X86_64"
    ;;
  Darwin:arm64|Darwin:aarch64)
    TARGET="aarch64-macos"
    WHL_PLAT="macosx_11_0_arm64"
    MO_SHA="$MO_SHA_DARWIN_ARM64"
    DANA_SHA="$DANA_SHA_DARWIN_ARM64"
    ;;
  *)
    echo "install-toolchain.sh: unsupported host platform '${OS_RAW}:${ARCH_RAW}' (supported: Linux:x86_64, Darwin:arm64)" >&2
    exit 1
    ;;
esac

TMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/danaflow-toolchain.XXXXXX")"
trap 'rm -rf "$TMP_DIR"' EXIT

verify_sha256() {
  local expected="$1"
  local file="$2"
  local actual=""
  if command -v sha256sum >/dev/null 2>&1; then
    actual="$(sha256sum "$file" | awk '{print $1}')"
  elif command -v shasum >/dev/null 2>&1; then
    actual="$(shasum -a 256 "$file" | awk '{print $1}')"
  else
    echo "install-toolchain.sh: need sha256sum or shasum to verify $file" >&2
    return 1
  fi
  if [[ "$actual" != "$expected" ]]; then
    echo "install-toolchain.sh: SHA-256 mismatch for $(basename "$file"): expected $expected, got $actual" >&2
    return 1
  fi
}

install_tar_binary() {
  local name="$1"
  local version="$2"
  local sha="$3"
  local url="https://github.com/robertguss/${name}/releases/download/${version}/${name}-${version}-${TARGET}.tar.gz"
  local archive="$TMP_DIR/${name}-${version}-${TARGET}.tar.gz"
  local unpack_dir="$TMP_DIR/unpack-${name}"

  echo "install-toolchain: downloading ${name} ${version} (${TARGET})"
  curl -fsSL --retry 3 --retry-delay 2 -o "$archive" "$url"
  verify_sha256 "$sha" "$archive"

  mkdir -p "$unpack_dir" "$BIN_DIR"
  tar -xzf "$archive" -C "$unpack_dir"
  install -m 0755 "$unpack_dir/${name}-${version}-${TARGET}/${name}" "$BIN_DIR/${name}"
}

install_tar_binary "mo" "$MO_VERSION" "$MO_SHA"
install_tar_binary "dana" "$DANA_VERSION" "$DANA_SHA"

if [[ "$SKIP_VENV" -eq 0 ]]; then
  packages=("duckdb")
  if [[ "$SKIP_KEEL" -eq 0 ]]; then
    packages+=(
      "https://github.com/robertguss/sqlkeel/releases/download/${SQLKEEL_TAG}/sqlkeel-${SQLKEEL_TAG#v}-py3-none-${WHL_PLAT}.whl"
      "https://github.com/robertguss/auditkeel/releases/download/${AUDITKEEL_TAG}/auditkeel-${AUDITKEEL_TAG#v}-py3-none-${WHL_PLAT}.whl"
      "https://github.com/robertguss/driftkeel/releases/download/${DRIFTKEEL_TAG}/driftkeel-${DRIFTKEEL_TAG#v}-py3-none-${WHL_PLAT}.whl"
      "https://github.com/robertguss/evalkeel/releases/download/${EVALKEEL_TAG}/evalkeel-${EVALKEEL_TAG#v}-py3-none-${WHL_PLAT}.whl"
      "https://github.com/robertguss/scorekeel/releases/download/${SCOREKEEL_TAG}/scorekeel-${SCOREKEEL_TAG#v}-py3-none-${WHL_PLAT}.whl"
      "https://github.com/robertguss/fetchkeel/releases/download/${FETCHKEEL_TAG}/fetchkeel-${FETCHKEEL_TAG#v}-py3-none-${WHL_PLAT}.whl"
    )
  fi

  mkdir -p "$(dirname "$VENV_DIR")"
  if command -v uv >/dev/null 2>&1; then
    echo "install-toolchain: provisioning $VENV_DIR with uv"
    uv venv "$VENV_DIR"
    uv pip install --python "$VENV_DIR/bin/python" "${packages[@]}"
  else
    echo "install-toolchain: provisioning $VENV_DIR with python3 -m venv"
    python3 -m venv "$VENV_DIR"
    "$VENV_DIR/bin/pip" install --no-cache-dir "${packages[@]}"
  fi
fi

if [[ "$VERIFY" -eq 1 ]]; then
  "$BIN_DIR/mo" --version
  "$BIN_DIR/dana" --version
  if [[ "$SKIP_VENV" -eq 0 ]]; then
    "$VENV_DIR/bin/python" -c "import duckdb; print('duckdb', duckdb.__version__)"
    if [[ "$SKIP_KEEL" -eq 0 ]]; then
      for tool in sqlkeel auditkeel driftkeel evalkeel scorekeel fetchkeel; do
        "$VENV_DIR/bin/$tool" --version
      done
    fi
  fi
fi
