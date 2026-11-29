#!/usr/bin/env python3
"""Production deployment smoke suite for DanaFlow (`danaflow smoke`).

Copies a project manifest directory into an isolated temporary workspace and
verifies fail-closed startup security, Render-style secret derivation, /health,
unauthenticated rejection, Bearer API + MCP (35 tools, 7 resources) + ledger
verification, POST /login session cookies + X-XSRF-TOKEN CSRF enforcement,
scoped revocable RBAC tokens, and MoDB + session persistence across server restarts.
"""

from __future__ import annotations

import argparse
from dataclasses import asdict, dataclass
import json
import os
import shutil
import signal
import socket
import subprocess
import sys
import tempfile
import time
from typing import Any
import urllib.error
import urllib.parse
import urllib.request


AUTH_STRIP_VARS = (
    "ARVO_SECRET_KEY",
    "ARVO_INSECURE_COOKIES",
    "DANAFLOW_AUTH",
    "DANAFLOW_API_TOKEN",
    "DANAFLOW_ADMIN_EMAIL",
    "DANAFLOW_ADMIN_PASSWORD",
    "DANAFLOW_DB_PATH",
    "DANAFLOW_SESSIONS_DB_PATH",
    "DANAFLOW_MANIFEST",
    "DANAFLOW_BIND",
    "PORT",
    "MO_SERVE_BIND",
    "DANAFLOW_ENV",
)

COPY_IGNORE_NAMES = {
    ".danaflow",
    ".git",
    ".deps",
    ".venv",
    "venv",
    ".ruff_cache",
    ".mypy_cache",
    "node_modules",
    "exports",
    "public",
    "target",
    "dist",
    "build",
    "__pycache__",
    ".pytest_cache",
}

# Realistic non-hex secret (>= 32 bytes) matching Render `generateValue: true` output.
RENDER_SECRET_SAMPLE = "rnd_prod_9K3mX8pL2vQ7wZ4nB6cF1hJ5tY0sR8dA"
SMOKE_API_TOKEN = "df_smoke_tok_9876543210abcdef"
SMOKE_ADMIN_EMAIL = "smoke@danaflow.local"
SMOKE_ADMIN_PASSWORD = "smoke-admin-password-123!"
SMOKE_DB_REL = ".danaflow/smoke.modb"
SMOKE_SESSIONS_DB_REL = ".danaflow/smoke_sessions.modb"


@dataclass
class CheckResult:
    name: str
    passed: bool
    detail: str


class _NoRedirectHandler(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):  # noqa: ARG002
        return None


_OPENER = urllib.request.build_opener(_NoRedirectHandler())


def parse_args(argv: list[str]) -> argparse.Namespace:
    parser = argparse.ArgumentParser(
        prog="danaflow smoke",
        description="Run isolated production auth, HTTP, MCP, CSRF, and restart persistence smoke checks.",
    )
    parser.add_argument(
        "manifest",
        nargs="?",
        default=None,
        help="Path to danaflow.toml (defaults to ./danaflow.toml or examples/academy-lake/danaflow.toml).",
    )
    parser.add_argument(
        "--manifest",
        dest="manifest_flag",
        default=None,
        help="Explicit path to danaflow.toml.",
    )
    parser.add_argument("--port", type=int, default=18108, help="Loopback port for temporary smoke server.")
    parser.add_argument("--host", default="127.0.0.1", help="Loopback host to bind during smoke checks.")
    parser.add_argument(
        "--timeout",
        type=float,
        default=25.0,
        help="Max seconds to wait for /health readiness on server boot.",
    )
    return parser.parse_args(argv)


def resolve_source_manifest(args: argparse.Namespace, danaflow_root: str) -> str:
    candidate = args.manifest_flag or args.manifest or os.environ.get("DANAFLOW_MANIFEST")
    if not candidate:
        cwd_manifest = os.path.join(os.getcwd(), "danaflow.toml")
        if os.path.isfile(cwd_manifest):
            candidate = cwd_manifest
        else:
            candidate = os.path.join(danaflow_root, "examples", "academy-lake", "danaflow.toml")
    abs_path = os.path.abspath(candidate)
    if not os.path.isfile(abs_path):
        raise FileNotFoundError(f"manifest not found: {abs_path}")
    return abs_path


def copy_project_isolated(source_manifest: str, scratch_root: str) -> tuple[str, str]:
    src_dir = os.path.dirname(source_manifest)
    work_dir = os.path.join(scratch_root, "project")

    def ignore_fn(_dir: str, entries: list[str]) -> set[str]:
        return {name for name in entries if name in COPY_IGNORE_NAMES}

    shutil.copytree(src_dir, work_dir, ignore=ignore_fn, symlinks=True)
    os.makedirs(os.path.join(work_dir, ".danaflow"), exist_ok=True)
    manifest_copy = os.path.join(work_dir, os.path.basename(source_manifest))
    return work_dir, manifest_copy


def build_clean_env(overrides: dict[str, str]) -> dict[str, str]:
    env = os.environ.copy()
    for key in AUTH_STRIP_VARS:
        env.pop(key, None)
    env.update(overrides)
    return env


def run_auth_check(
    danaflow_bin: str,
    manifest_copy: str,
    work_dir: str,
    overrides: dict[str, str],
) -> subprocess.CompletedProcess[str]:
    env = build_clean_env(overrides)
    return subprocess.run(
        [danaflow_bin, "auth-check", manifest_copy],
        cwd=work_dir,
        env=env,
        capture_output=True,
        text=True,
        timeout=20,
    )


def http_request(
    url: str,
    method: str = "GET",
    headers: dict[str, str] | None = None,
    body: bytes | None = None,
    timeout: float = 30.0,
) -> tuple[int, Any, bytes]:
    req = urllib.request.Request(url, data=body, method=method, headers=headers or {})
    try:
        with _OPENER.open(req, timeout=timeout) as resp:
            return int(resp.status), resp.headers, resp.read()
    except urllib.error.HTTPError as exc:
        payload = exc.read()
        return int(exc.code), exc.headers, payload


def parse_json_bytes(raw: bytes) -> dict[str, Any]:
    if not raw:
        return {}
    parsed = json.loads(raw.decode("utf-8"))
    if not isinstance(parsed, dict):
        raise ValueError(f"expected JSON object, got {type(parsed).__name__}")
    return parsed


def extract_cookies(headers: Any) -> dict[str, str]:
    jar: dict[str, str] = {}
    if headers is None:
        return jar
    raw_headers = headers.get_all("Set-Cookie") or []
    for raw in raw_headers:
        cookie_pair = raw.split(";", 1)[0]
        if "=" not in cookie_pair:
            continue
        k, v = cookie_pair.split("=", 1)
        jar[k.strip()] = v.strip()
    return jar


def wait_port_closed(host: str, port: int, timeout: float = 5.0) -> None:
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as sock:
            sock.settimeout(0.2)
            if sock.connect_ex((host, port)) != 0:
                return
        time.sleep(0.1)


def read_tail(path: str, max_chars: int = 1200) -> str:
    try:
        with open(path, "r", encoding="utf-8", errors="replace") as fh:
            data = fh.read()
        return data[-max_chars:].strip()
    except OSError:
        return ""


class ServerHandle:
    def __init__(self, proc: subprocess.Popen[Any], log_fh: Any, log_path: str, host: str, port: int):
        self.proc = proc
        self.log_fh = log_fh
        self.log_path = log_path
        self.host = host
        self.port = port

    def stop(self) -> None:
        if self.proc.poll() is None:
            try:
                pgid = os.getpgid(self.proc.pid)
                os.killpg(pgid, signal.SIGTERM)
            except ProcessLookupError:
                pass
            try:
                self.proc.wait(timeout=5.0)
            except subprocess.TimeoutExpired:
                try:
                    os.killpg(os.getpgid(self.proc.pid), signal.SIGKILL)
                except ProcessLookupError:
                    pass
                self.proc.wait(timeout=3.0)
        try:
            self.log_fh.close()
        except OSError:
            pass
        wait_port_closed(self.host, self.port, timeout=4.0)


def start_server(
    danaflow_bin: str,
    manifest_copy: str,
    work_dir: str,
    host: str,
    port: int,
    overrides: dict[str, str],
    timeout: float,
    log_name: str,
) -> tuple[ServerHandle, dict[str, Any]]:
    log_path = os.path.join(work_dir, ".danaflow", log_name)
    log_fh = open(log_path, "w", encoding="utf-8")
    env = build_clean_env(overrides)
    proc = subprocess.Popen(
        [danaflow_bin, "serve", manifest_copy, "--bind", host, "--port", str(port), "--env", "prod"],
        cwd=work_dir,
        env=env,
        stdout=log_fh,
        stderr=subprocess.STDOUT,
        start_new_session=True,
    )
    handle = ServerHandle(proc, log_fh, log_path, host, port)

    health_url = f"http://{host}:{port}/health"
    deadline = time.monotonic() + timeout
    last_err = ""
    while time.monotonic() < deadline:
        if proc.poll() is not None:
            log_fh.flush()
            tail = read_tail(log_path)
            handle.stop()
            raise RuntimeError(f"danaflow serve exited early ({proc.returncode}): {tail}")
        try:
            status, _hdrs, body = http_request(health_url, timeout=1.5)
            if status == 200:
                payload = parse_json_bytes(body)
                if payload.get("ok") is True:
                    return handle, payload
                last_err = f"unexpected /health payload: {payload}"
            else:
                last_err = f"HTTP {status}"
        except (urllib.error.URLError, TimeoutError, ValueError, OSError) as exc:
            last_err = str(exc)
        time.sleep(0.25)

    log_fh.flush()
    tail = read_tail(log_path)
    handle.stop()
    raise RuntimeError(f"timed out waiting for {health_url} ({last_err}); logs: {tail}")


def check_fail_closed_no_secrets(danaflow_bin: str, manifest_copy: str, work_dir: str) -> CheckResult:
    res = run_auth_check(
        danaflow_bin,
        manifest_copy,
        work_dir,
        {"DANAFLOW_AUTH": "required"},
    )
    ok = res.returncode != 0
    detail = f"exit={res.returncode} (expected non-zero)"
    if not ok:
        detail += f" stdout={res.stdout.strip()} stderr={res.stderr.strip()}"
    return CheckResult("auth_fail_closed_no_secrets", ok, detail)


def check_reject_short_secret(danaflow_bin: str, manifest_copy: str, work_dir: str) -> CheckResult:
    res = run_auth_check(
        danaflow_bin,
        manifest_copy,
        work_dir,
        {
            "DANAFLOW_AUTH": "required",
            "ARVO_SECRET_KEY": "too-short",
            "DANAFLOW_API_TOKEN": SMOKE_API_TOKEN,
        },
    )
    ok = res.returncode != 0
    detail = f"exit={res.returncode} (expected non-zero for short ARVO_SECRET_KEY)"
    if not ok:
        detail += f" stdout={res.stdout.strip()} stderr={res.stderr.strip()}"
    return CheckResult("auth_reject_short_secret", ok, detail)


def check_accept_render_secret(
    danaflow_bin: str,
    manifest_copy: str,
    work_dir: str,
    prod_env: dict[str, str],
) -> CheckResult:
    res = run_auth_check(danaflow_bin, manifest_copy, work_dir, prod_env)
    if res.returncode != 0:
        return CheckResult(
            "auth_accept_render_secret",
            False,
            f"exit={res.returncode} stdout={res.stdout.strip()} stderr={res.stderr.strip()}",
        )
    try:
        payload = json.loads(res.stdout.strip())
    except json.JSONDecodeError as exc:
        return CheckResult("auth_accept_render_secret", False, f"invalid JSON from auth-check: {exc}")
    ok = payload.get("ok") is True and payload.get("auth_required") is True
    return CheckResult("auth_accept_render_secret", ok, f"auth-check={json.dumps(payload)}")


def check_unauthenticated_rejected(base_url: str) -> CheckResult:
    status_assets, _h1, _b1 = http_request(f"{base_url}/api/assets")
    mcp_req = json.dumps({"jsonrpc": "2.0", "id": 1, "method": "tools/list", "params": {}}).encode("utf-8")
    status_mcp, _h2, _b2 = http_request(
        f"{base_url}/mcp",
        method="POST",
        headers={"Content-Type": "application/json", "Accept": "application/json"},
        body=mcp_req,
    )
    status_root, hdrs_root, _b3 = http_request(f"{base_url}/")
    location = hdrs_root.get("Location", "") if hdrs_root else ""
    ok = (
        status_assets == 401
        and status_mcp == 401
        and status_root in (302, 303)
        and "/login" in location
    )
    detail = f"GET /api/assets->{status_assets}, POST /mcp->{status_mcp}, GET /->{status_root} Location={location!r}"
    return CheckResult("unauthenticated_rejected", ok, detail)


def mcp_call(base_url: str, token: str, method: str, req_id: int) -> tuple[int, dict[str, Any]]:
    payload = json.dumps({"jsonrpc": "2.0", "id": req_id, "method": method, "params": {}}).encode("utf-8")
    status, _hdrs, body = http_request(
        f"{base_url}/mcp",
        method="POST",
        headers={
            "Authorization": f"Bearer {token}",
            "Content-Type": "application/json",
            "Accept": "application/json",
        },
        body=payload,
    )
    return status, parse_json_bytes(body)


def check_bearer_api_mcp_ledger(base_url: str, token: str) -> tuple[CheckResult, int]:
    bearer = {"Authorization": f"Bearer {token}"}
    st_assets, _h1, b_assets = http_request(f"{base_url}/api/assets", headers=bearer)
    assets_json = parse_json_bytes(b_assets) if st_assets == 200 else {}
    assets = assets_json.get("assets", [])

    st_tools, tools_json = mcp_call(base_url, token, "tools/list", 10)
    tools = tools_json.get("result", {}).get("tools", []) if st_tools == 200 else []

    st_res, res_json = mcp_call(base_url, token, "resources/list", 11)
    resources = res_json.get("result", {}).get("resources", []) if st_res == 200 else []

    st_ledger, _h2, b_ledger = http_request(
        f"{base_url}/api/governance/verify-ledger",
        method="POST",
        headers=bearer,
    )
    ledger_json = parse_json_bytes(b_ledger) if st_ledger == 200 else {}
    verified = ledger_json.get("verified") is True
    entry_count = int(ledger_json.get("entry_count", 0) or 0)

    ok = (
        st_assets == 200
        and isinstance(assets, list)
        and len(assets) > 0
        and st_tools == 200
        and len(tools) == 35
        and st_res == 200
        and len(resources) == 7
        and st_ledger == 200
        and verified
    )
    detail = (
        f"assets={len(assets)} (status={st_assets}), "
        f"mcp_tools={len(tools)} (status={st_tools}), "
        f"mcp_resources={len(resources)} (status={st_res}), "
        f"ledger_verified={verified} entries={entry_count} (status={st_ledger})"
    )
    return CheckResult("bearer_api_mcp_ledger", ok, detail), entry_count


def check_session_login_and_csrf(
    base_url: str,
    email: str,
    password: str,
    token: str,
) -> tuple[CheckResult, dict[str, str], int]:
    form_body = urllib.parse.urlencode({"email": email, "password": password}).encode("utf-8")
    st_login, hdrs_login, _b_login = http_request(
        f"{base_url}/login",
        method="POST",
        headers={"Content-Type": "application/x-www-form-urlencoded"},
        body=form_body,
    )
    cookies = extract_cookies(hdrs_login)
    sess_val = cookies.get("danaflow_session", "")
    xsrf_val = urllib.parse.unquote(cookies.get("XSRF-TOKEN", ""))
    if st_login not in (302, 303) or not sess_val or not xsrf_val:
        return (
            CheckResult(
                "session_login_and_csrf",
                False,
                f"login status={st_login}, cookies={sorted(cookies.keys())}",
            ),
            cookies,
            0,
        )

    cookie_hdr = f"danaflow_session={sess_val}; XSRF-TOKEN={cookies.get('XSRF-TOKEN', '')}"
    st_assets, _h1, _b1 = http_request(f"{base_url}/api/assets", headers={"Cookie": cookie_hdr})

    # Mutation without X-XSRF-TOKEN must be rejected with 403.
    st_no_csrf, _h2, _b2 = http_request(
        f"{base_url}/api/reload",
        method="POST",
        headers={"Cookie": cookie_hdr},
    )

    # Mutation with X-XSRF-TOKEN must succeed with 200.
    st_with_csrf, _h3, b_reload = http_request(
        f"{base_url}/api/reload",
        method="POST",
        headers={"Cookie": cookie_hdr, "X-XSRF-TOKEN": xsrf_val},
        timeout=60.0,
    )
    reload_json = parse_json_bytes(b_reload) if st_with_csrf == 200 else {}
    reloaded = reload_json.get("reloaded") is True

    st_ledger, _h4, b_ledger = http_request(
        f"{base_url}/api/governance/verify-ledger",
        method="POST",
        headers={"Authorization": f"Bearer {token}"},
    )
    ledger_json = parse_json_bytes(b_ledger) if st_ledger == 200 else {}
    entry_count = int(ledger_json.get("entry_count", 0) or 0)

    ok = (
        st_assets == 200
        and st_no_csrf == 403
        and st_with_csrf == 200
        and reloaded
        and st_ledger == 200
    )
    detail = (
        f"login={st_login}, session_assets={st_assets}, "
        f"reload_no_csrf={st_no_csrf}, reload_with_csrf={st_with_csrf} reloaded={reloaded}, "
        f"ledger_entries={entry_count}"
    )
    return CheckResult("session_login_and_csrf", ok, detail), cookies, entry_count


def check_restart_persistence(
    danaflow_bin: str,
    manifest_copy: str,
    work_dir: str,
    host: str,
    port: int,
    prod_env: dict[str, str],
    timeout: float,
    token: str,
    cookies: dict[str, str],
    pre_restart_entries: int,
) -> CheckResult:
    server2, health2 = start_server(
        danaflow_bin,
        manifest_copy,
        work_dir,
        host,
        port,
        prod_env,
        timeout,
        "smoke-server-2.log",
    )
    try:
        base_url = f"http://{host}:{port}"
        st_ledger, _h1, b_ledger = http_request(
            f"{base_url}/api/governance/verify-ledger",
            method="POST",
            headers={"Authorization": f"Bearer {token}"},
        )
        ledger_json = parse_json_bytes(b_ledger) if st_ledger == 200 else {}
        verified = ledger_json.get("verified") is True
        post_entries = int(ledger_json.get("entry_count", 0) or 0)

        cookie_hdr = f"danaflow_session={cookies.get('danaflow_session', '')}; XSRF-TOKEN={cookies.get('XSRF-TOKEN', '')}"
        st_sess, _h2, _b2 = http_request(f"{base_url}/api/assets", headers={"Cookie": cookie_hdr})

        ok = (
            health2.get("ok") is True
            and st_ledger == 200
            and verified
            and post_entries >= max(1, pre_restart_entries)
            and st_sess == 200
        )
        detail = (
            f"health2_ok={health2.get('ok')}, ledger_verified={verified} "
            f"entries_before={pre_restart_entries} entries_after={post_entries}, "
            f"persisted_session_assets={st_sess}"
        )
        return CheckResult("restart_persistence", ok, detail)
    finally:
        server2.stop()


def check_scoped_rbac_tokens(base_url: str, admin_token: str) -> CheckResult:
    admin_hdrs = {
        "Authorization": f"Bearer {admin_token}",
        "Content-Type": "application/json",
    }
    mint_body = json.dumps({
        "name": "smoke-analyst",
        "role": "analyst",
        "prefix": "df_live",
    }).encode("utf-8")
    st_mint, _h1, b_mint = http_request(
        f"{base_url}/api/governance/tokens",
        method="POST",
        headers=admin_hdrs,
        body=mint_body,
    )
    mint_json = parse_json_bytes(b_mint) if st_mint in (200, 201) else {}
    tok_id = str(mint_json.get("token", {}).get("id", "") or "")
    plaintext = str(mint_json.get("plaintext_token", "") or "")

    st_read = 0
    st_mut = 0
    st_revoke = 0
    st_after = 0
    if plaintext and tok_id:
        analyst_hdrs = {
            "Authorization": f"Bearer {plaintext}",
            "Content-Type": "application/json",
        }
        st_read, _h2, _b2 = http_request(f"{base_url}/api/assets", headers=analyst_hdrs)
        st_mut, _h3, _b3 = http_request(
            f"{base_url}/api/materialize",
            method="POST",
            headers=analyst_hdrs,
            body=b"{}",
        )
        st_revoke, _h4, _b4 = http_request(
            f"{base_url}/api/governance/tokens/{urllib.parse.quote(tok_id)}/revoke",
            method="POST",
            headers=admin_hdrs,
        )
        st_after, _h5, _b5 = http_request(f"{base_url}/api/assets", headers=analyst_hdrs)

    ok = (
        st_mint == 201
        and bool(tok_id)
        and plaintext.startswith("df_live_")
        and st_read == 200
        and st_mut == 403
        and st_revoke == 200
        and st_after == 401
    )
    detail = (
        f"mint={st_mint}, token_id={tok_id or 'none'}, "
        f"analyst_assets={st_read}, analyst_materialize={st_mut}, "
        f"revoke={st_revoke}, post_revoke_assets={st_after}"
    )
    return CheckResult("scoped_rbac_tokens", ok, detail)


def main(argv: list[str]) -> int:
    args = parse_args(argv)
    script_dir = os.path.dirname(os.path.abspath(__file__))
    danaflow_root = os.environ.get("DANAFLOW_ROOT") or os.path.dirname(script_dir)
    danaflow_bin = os.path.join(script_dir, "danaflow")

    try:
        source_manifest = resolve_source_manifest(args, danaflow_root)
    except FileNotFoundError as exc:
        print(json.dumps({"ok": False, "error": str(exc)}, indent=2))
        return 2

    prod_env = {
        "DANAFLOW_AUTH": "required",
        "DANAFLOW_ENV": "prod",
        "ARVO_SECRET_KEY": RENDER_SECRET_SAMPLE,
        "ARVO_INSECURE_COOKIES": "1",
        "DANAFLOW_API_TOKEN": SMOKE_API_TOKEN,
        "DANAFLOW_ADMIN_EMAIL": SMOKE_ADMIN_EMAIL,
        "DANAFLOW_ADMIN_PASSWORD": SMOKE_ADMIN_PASSWORD,
        "DANAFLOW_DB_PATH": SMOKE_DB_REL,
        "DANAFLOW_SESSIONS_DB_PATH": SMOKE_SESSIONS_DB_REL,
    }

    checks: list[CheckResult] = []
    with tempfile.TemporaryDirectory(prefix="danaflow-smoke-") as scratch_root:
        work_dir, manifest_copy = copy_project_isolated(source_manifest, scratch_root)

        # Checks 1-3: startup fail-closed auth & Render >=32-byte key checks.
        checks.append(check_fail_closed_no_secrets(danaflow_bin, manifest_copy, work_dir))
        checks.append(check_reject_short_secret(danaflow_bin, manifest_copy, work_dir))
        checks.append(check_accept_render_secret(danaflow_bin, manifest_copy, work_dir, prod_env))

        server1: ServerHandle | None = None
        session_cookies: dict[str, str] = {}
        pre_restart_entries = 0

        try:
            # Check 4: boot danaflow serve in prod auth mode + verify /health.
            server1, health1 = start_server(
                danaflow_bin,
                manifest_copy,
                work_dir,
                args.host,
                args.port,
                prod_env,
                args.timeout,
                "smoke-server-1.log",
            )
            health_ok = health1.get("ok") is True and health1.get("auth_required") is True
            checks.append(CheckResult("health_ready", health_ok, f"health={json.dumps(health1)}"))

            base_url = f"http://{args.host}:{args.port}"
            # Check 5: unauthenticated rejection across API, MCP, and HTML UI.
            checks.append(check_unauthenticated_rejected(base_url))

            # Check 6: Bearer API, MCP tools/resources count, and ledger verification.
            c6, pre_restart_entries = check_bearer_api_mcp_ledger(base_url, SMOKE_API_TOKEN)
            checks.append(c6)

            # Check 7: POST /login session cookie + X-XSRF-TOKEN CSRF enforcement.
            c7, session_cookies, ledger_after_reload = check_session_login_and_csrf(
                base_url,
                SMOKE_ADMIN_EMAIL,
                SMOKE_ADMIN_PASSWORD,
                SMOKE_API_TOKEN,
            )
            pre_restart_entries = max(pre_restart_entries, ledger_after_reload)
            checks.append(c7)

            # Check 8: scoped analyst token mint, RBAC enforcement, and revocation.
            checks.append(check_scoped_rbac_tokens(base_url, SMOKE_API_TOKEN))
        except Exception as exc:  # noqa: BLE001
            checks.append(CheckResult("server_lifecycle", False, str(exc)))
        finally:
            if server1 is not None:
                server1.stop()

        # Check 9: restart server #2 against the same MoDB + session DB and verify persistence.
        if server1 is not None and session_cookies.get("danaflow_session"):
            try:
                checks.append(
                    check_restart_persistence(
                        danaflow_bin,
                        manifest_copy,
                        work_dir,
                        args.host,
                        args.port,
                        prod_env,
                        args.timeout,
                        SMOKE_API_TOKEN,
                        session_cookies,
                        pre_restart_entries,
                    )
                )
            except Exception as exc:  # noqa: BLE001
                checks.append(CheckResult("restart_persistence", False, str(exc)))
        elif len(checks) < 9:
            checks.append(
                CheckResult("restart_persistence", False, "skipped because server1/login check failed")
            )

    passed_count = sum(1 for item in checks if item.passed)
    total_count = 9
    all_ok = len(checks) == total_count and passed_count == total_count
    report = {
        "ok": all_ok,
        "manifest": source_manifest,
        "checks_passed": passed_count,
        "checks_total": total_count,
        "checks": [asdict(item) for item in checks],
    }
    print(json.dumps(report, indent=2))
    return 0 if all_ok else 1


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
