#!/usr/bin/env python3
"""
Loopback host command runner sidecar for DanaFlow.

Binds strictly to 127.0.0.1:<ephemeral> with a per-launch 256-bit Bearer token so
Mo's confined Control Plane can execute real data pipelines (`uv`, `fnox`, `dana`,
`sqlkeel`, Keel CLIs, DB clients) while preserving the user's real shell PATH,
environment, network access, and project working directory confinement.
"""

from __future__ import annotations

import argparse
import hmac
import json
import os
import secrets
import signal
import subprocess
import sys
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer


class RunnerHTTPServer(ThreadingHTTPServer):
    allow_reuse_address = True
    daemon_threads = True

    def __init__(self, server_address, handler_cls, *, cwd: str, token: str):
        super().__init__(server_address, handler_cls)
        self.project_cwd = cwd
        self.bearer_token = token


class RunnerHandler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, format: str, *args) -> None:
        # Keep stdout/stderr clean unless errors occur
        return

    def _send_json(self, status: int, payload: dict) -> None:
        body = json.dumps(payload, separators=(",", ":")).encode("utf-8")
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def _authorized(self) -> bool:
        expected = f"Bearer {self.server.bearer_token}"
        actual = self.headers.get("Authorization", "")
        return hmac.compare_digest(actual.encode("utf-8"), expected.encode("utf-8"))

    def do_GET(self) -> None:
        if self.path == "/health":
            self._send_json(200, {"ok": True, "pid": os.getpid()})
            return
        self._send_json(404, {"ok": False, "error": "not found"})

    def do_POST(self) -> None:
        if self.path != "/exec":
            self._send_json(404, {"ok": False, "error": "not found"})
            return
        if not self._authorized():
            self._send_json(401, {"ok": False, "error": "unauthorized"})
            return

        length_hdr = self.headers.get("Content-Length", "0")
        try:
            length = int(length_hdr)
        except ValueError:
            self._send_json(400, {"ok": False, "error": "invalid Content-Length"})
            return
        if length < 0 or length > 8 * 1024 * 1024:
            self._send_json(400, {"ok": False, "error": "body too large"})
            return

        raw = self.rfile.read(length)
        try:
            req = json.loads(raw.decode("utf-8"))
        except Exception as exc:
            self._send_json(400, {"ok": False, "error": f"invalid JSON: {exc}"})
            return

        if not isinstance(req, dict):
            self._send_json(400, {"ok": False, "error": "JSON body must be an object"})
            return

        program = str(req.get("program", "")).strip()
        if not program:
            self._send_json(400, {"ok": False, "error": "missing program"})
            return

        args = [str(a) for a in (req.get("args") or []) if a is not None]
        wrapper = [str(w) for w in (req.get("wrapper") or []) if w is not None]
        try:
            timeout_sec = max(1, min(int(req.get("timeout_sec", 1800) or 1800), 14400))
        except (TypeError, ValueError):
            timeout_sec = 1800

        extra_env = req.get("env") or {}
        child_env = os.environ.copy()
        if isinstance(extra_env, dict):
            for k, v in extra_env.items():
                if k and v is not None:
                    child_env[str(k)] = str(v)

        argv = [*wrapper, program, *args]
        try:
            proc = subprocess.run(
                argv,
                cwd=self.server.project_cwd,
                env=child_env,
                stdin=subprocess.DEVNULL,
                capture_output=True,
                text=True,
                timeout=timeout_sec,
            )
            self._send_json(
                200,
                {
                    "ok": True,
                    "status": int(proc.returncode),
                    "stdout": proc.stdout,
                    "stderr": proc.stderr,
                },
            )
        except FileNotFoundError:
            self._send_json(
                200,
                {
                    "ok": False,
                    "status": 127,
                    "stdout": "",
                    "stderr": f"program not found: {argv[0]}",
                },
            )
        except subprocess.TimeoutExpired as exc:
            out_txt = exc.stdout if isinstance(exc.stdout, str) else ""
            err_txt = exc.stderr if isinstance(exc.stderr, str) else ""
            msg = f"timed out after {timeout_sec}s"
            combined_err = f"{err_txt}\n{msg}".strip() if err_txt else msg
            self._send_json(
                200,
                {
                    "ok": False,
                    "status": 124,
                    "stdout": out_txt,
                    "stderr": combined_err,
                },
            )
        except Exception as exc:
            self._send_json(
                200,
                {
                    "ok": False,
                    "status": 2,
                    "stdout": "",
                    "stderr": f"spawn failed: {exc}",
                },
            )


def write_ready_atomic(path: str, payload: dict) -> None:
    parent = os.path.dirname(os.path.abspath(path))
    os.makedirs(parent, exist_ok=True)
    tmp_path = f"{path}.tmp.{os.getpid()}"
    fd = os.open(tmp_path, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    try:
        os.write(fd, (json.dumps(payload, separators=(",", ":")) + "\n").encode("utf-8"))
    finally:
        os.close(fd)
    os.replace(tmp_path, path)


def main() -> int:
    parser = argparse.ArgumentParser(description="DanaFlow loopback command runner")
    parser.add_argument("--cwd", required=True, help="Project working directory")
    parser.add_argument("--ready-file", required=True, help="Atomic JSON ready file path")
    args = parser.parse_args()

    cwd = os.path.abspath(args.cwd)
    token = os.environ.get("DANAFLOW_RUNNER_TOKEN") or secrets.token_hex(32)
    server = RunnerHTTPServer(("127.0.0.1", 0), RunnerHandler, cwd=cwd, token=token)
    port = server.server_address[1]
    ready_payload = {
        "url": f"http://127.0.0.1:{port}",
        "token": token,
        "pid": os.getpid(),
        "cwd": cwd,
    }
    write_ready_atomic(args.ready_file, ready_payload)

    def handle_sig(_signum, _frame):
        raise SystemExit(0)

    signal.signal(signal.SIGTERM, handle_sig)
    signal.signal(signal.SIGINT, handle_sig)

    try:
        server.serve_forever(poll_interval=0.2)
    finally:
        server.server_close()
    return 0


if __name__ == "__main__":
    sys.exit(main())
