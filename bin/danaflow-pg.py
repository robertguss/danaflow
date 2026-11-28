#!/usr/bin/env python3
"""
Zero-dependency pure-Python PostgreSQL v3 wire-protocol helper for DanaFlow.

Supports Cleartext, MD5, and SCRAM-SHA-256 authentication plus optional SSL/TLS
upgrades (`sslmode=disable|allow|prefer|require|verify-ca|verify-full`) using only
the Python standard library.

Subcommands:
  danaflow-pg.py exec --uri <URI> [--sql <SQL> | --sql-file <PATH>]
  danaflow-pg.py query-json --uri <URI> --sql <SQL>
  danaflow-pg.py inspect --uri <URI> --target <relation>
"""

from __future__ import annotations

import argparse
import base64
import hashlib
import hmac
import json
import os
import secrets
import socket
import ssl
import struct
import sys
import urllib.parse
from typing import Any


class PgError(RuntimeError):
    """Raised on PostgreSQL connection, authentication, or query failure."""


def _recv_exact(sock: socket.socket, n: int) -> bytes:
    buf = bytearray()
    while len(buf) < n:
        chunk = sock.recv(n - len(buf))
        if not chunk:
            raise PgError("unexpected EOF from PostgreSQL server")
        buf.extend(chunk)
    return bytes(buf)


def _send_packet(sock: socket.socket, tag: bytes | None, payload: bytes) -> None:
    if tag is None:
        pkt = struct.pack("!I", len(payload) + 4) + payload
    else:
        pkt = tag + struct.pack("!I", len(payload) + 4) + payload
    sock.sendall(pkt)


def _read_packet(sock: socket.socket) -> tuple[bytes, bytes]:
    hdr = _recv_exact(sock, 5)
    tag = hdr[:1]
    (length,) = struct.unpack("!I", hdr[1:5])
    if length < 4:
        raise PgError(f"invalid backend packet length: {length}")
    body = _recv_exact(sock, length - 4) if length > 4 else b""
    return tag, body


def _parse_error_fields(body: bytes) -> str:
    fields: dict[str, str] = {}
    i = 0
    n = len(body)
    while i < n:
        code = chr(body[i])
        i += 1
        if code == "\x00":
            break
        end = body.find(b"\x00", i)
        if end < 0:
            break
        fields[code] = body[i:end].decode("utf-8", "replace")
        i = end + 1
    sev = fields.get("S", "ERROR")
    msg = fields.get("M", "unknown PostgreSQL error")
    detail = fields.get("D")
    hint = fields.get("H")
    parts = [f"{sev}: {msg}"]
    if detail:
        parts.append(f"DETAIL: {detail}")
    if hint:
        parts.append(f"HINT: {hint}")
    return " | ".join(parts)


def _parse_scram_kv(text: str) -> dict[str, str]:
    out: dict[str, str] = {}
    for item in text.split(","):
        if "=" in item:
            k, v = item.split("=", 1)
            out[k] = v
    return out


def _parse_pg_uri(uri: str) -> dict[str, Any]:
    parsed = urllib.parse.urlparse(uri.strip())
    if parsed.scheme not in ("postgres", "postgresql"):
        raise PgError(f"unsupported Postgres URI scheme: {parsed.scheme!r}")
    host = parsed.hostname or "127.0.0.1"
    port = parsed.port or 5432
    user = urllib.parse.unquote(parsed.username or "postgres")
    password = urllib.parse.unquote(parsed.password or "")
    database = urllib.parse.unquote(parsed.path.lstrip("/") or user or "postgres")
    qs = urllib.parse.parse_qs(parsed.query)
    sslmode = (qs.get("sslmode", ["prefer"])[0] or "prefer").strip().lower()
    return {
        "host": host,
        "port": port,
        "user": user,
        "password": password,
        "database": database,
        "sslmode": sslmode,
    }


def _ssl_context(sslmode: str) -> ssl.SSLContext:
    ctx = ssl.create_default_context()
    if sslmode in ("require", "allow", "prefer"):
        ctx.check_hostname = False
        ctx.verify_mode = ssl.CERT_NONE
    elif sslmode == "verify-ca":
        ctx.check_hostname = False
        ctx.verify_mode = ssl.CERT_REQUIRED
    return ctx


class PgClient:
    """Minimal synchronous PostgreSQL v3 wire client (Simple Query + Auth + TLS)."""

    def __init__(self, uri: str, timeout: float = 30.0) -> None:
        cfg = _parse_pg_uri(uri)
        raw_sock = socket.create_connection((cfg["host"], cfg["port"]), timeout=timeout)
        raw_sock.settimeout(timeout)
        sslmode = cfg["sslmode"]
        if sslmode != "disable":
            # Postgres SSLRequest: length=8, code=80877103
            raw_sock.sendall(struct.pack("!II", 8, 80877103))
            resp = _recv_exact(raw_sock, 1)
            if resp == b"S":
                ctx = _ssl_context(sslmode)
                raw_sock = ctx.wrap_socket(raw_sock, server_hostname=cfg["host"])
            elif resp == b"N":
                if sslmode in ("require", "verify-ca", "verify-full"):
                    raw_sock.close()
                    raise PgError(f"server refused TLS while sslmode={sslmode}")
            else:
                raw_sock.close()
                raise PgError(f"unexpected SSL negotiation byte: {resp!r}")

        self.sock: socket.socket = raw_sock
        self.user: str = cfg["user"]
        self.password: str = cfg["password"]
        self.database: str = cfg["database"]
        self._startup()

    def close(self) -> None:
        try:
            _send_packet(self.sock, b"X", b"")
        except Exception:
            pass
        try:
            self.sock.close()
        except Exception:
            pass

    def __enter__(self) -> PgClient:
        return self

    def __exit__(self, exc_type, exc, tb) -> None:
        self.close()

    def _startup(self) -> None:
        params = (
            b"user\x00"
            + self.user.encode("utf-8")
            + b"\x00database\x00"
            + self.database.encode("utf-8")
            + b"\x00client_encoding\x00UTF8\x00\x00"
        )
        _send_packet(self.sock, None, struct.pack("!I", 196608) + params)

        client_nonce = ""
        client_first_bare = ""
        expected_server_sig = b""

        while True:
            tag, body = _read_packet(self.sock)
            if tag == b"E":
                raise PgError(_parse_error_fields(body))
            if tag == b"Z":
                return
            if tag in (b"S", b"K", b"N"):
                continue
            if tag != b"R":
                continue

            (auth_code,) = struct.unpack("!I", body[:4])
            if auth_code == 0:
                continue
            if auth_code == 3:
                # AuthenticationCleartextPassword
                _send_packet(self.sock, b"p", self.password.encode("utf-8") + b"\x00")
            elif auth_code == 5:
                # AuthenticationMD5Password
                salt = body[4:8]
                inner = hashlib.md5(
                    (self.password + self.user).encode("utf-8")
                ).hexdigest()
                outer = (
                    "md5" + hashlib.md5(inner.encode("ascii") + salt).hexdigest()
                )
                _send_packet(self.sock, b"p", outer.encode("ascii") + b"\x00")
            elif auth_code == 10:
                # AuthenticationSASL
                mechs = [
                    m.decode("ascii", "replace")
                    for m in body[4:].split(b"\x00")
                    if m
                ]
                if "SCRAM-SHA-256" not in mechs:
                    raise PgError(f"unsupported SASL mechanisms: {mechs}")
                client_nonce = base64.b64encode(secrets.token_bytes(18)).decode("ascii")
                client_first_bare = f"n=,r={client_nonce}"
                client_first = f"n,,{client_first_bare}".encode("utf-8")
                payload = (
                    b"SCRAM-SHA-256\x00"
                    + struct.pack("!i", len(client_first))
                    + client_first
                )
                _send_packet(self.sock, b"p", payload)
            elif auth_code == 11:
                # AuthenticationSASLContinue
                server_first = body[4:].decode("utf-8")
                kv = _parse_scram_kv(server_first)
                server_nonce = kv.get("r", "")
                if not server_nonce.startswith(client_nonce):
                    raise PgError("SCRAM server nonce mismatch")
                salt = base64.b64decode(kv["s"])
                iters = int(kv["i"])
                salted = hashlib.pbkdf2_hmac(
                    "sha256", self.password.encode("utf-8"), salt, iters
                )
                client_key = hmac.new(salted, b"Client Key", hashlib.sha256).digest()
                stored_key = hashlib.sha256(client_key).digest()
                cf_wo_proof = f"c=biws,r={server_nonce}"
                auth_msg = (
                    f"{client_first_bare},{server_first},{cf_wo_proof}".encode("utf-8")
                )
                client_sig = hmac.new(stored_key, auth_msg, hashlib.sha256).digest()
                proof = bytes(a ^ b for a, b in zip(client_key, client_sig))
                server_key = hmac.new(salted, b"Server Key", hashlib.sha256).digest()
                expected_server_sig = hmac.new(
                    server_key, auth_msg, hashlib.sha256
                ).digest()
                client_final = (
                    f"{cf_wo_proof},p={base64.b64encode(proof).decode('ascii')}"
                ).encode("utf-8")
                _send_packet(self.sock, b"p", client_final)
            elif auth_code == 12:
                # AuthenticationSASLFinal
                server_final = body[4:].decode("utf-8")
                kv = _parse_scram_kv(server_final)
                if "v" in kv:
                    got_sig = base64.b64decode(kv["v"])
                    if not hmac.compare_digest(got_sig, expected_server_sig):
                        raise PgError("SCRAM server signature verification failed")
            else:
                raise PgError(f"unsupported PostgreSQL authentication type: {auth_code}")

    def simple_query(self, sql: str) -> list[tuple[list[tuple[str, int]], list[list[str | None]]]]:
        """Executes a SimpleQuery SQL string and returns all result sets in order."""
        _send_packet(self.sock, b"Q", sql.encode("utf-8") + b"\x00")
        results: list[tuple[list[tuple[str, int]], list[list[str | None]]]] = []
        cur_cols: list[tuple[str, int]] = []
        cur_rows: list[list[str | None]] = []
        first_err: str | None = None

        while True:
            tag, body = _read_packet(self.sock)
            if tag == b"T":
                (ncols,) = struct.unpack("!H", body[:2])
                pos = 2
                cur_cols = []
                cur_rows = []
                for _ in range(ncols):
                    end = body.find(b"\x00", pos)
                    cname = body[pos:end].decode("utf-8", "replace")
                    pos = end + 1
                    _tbl_oid, _attr, type_oid, _sz, _mod, _fmt = struct.unpack(
                        "!IhIhih", body[pos : pos + 18]
                    )
                    pos += 18
                    cur_cols.append((cname, type_oid))
            elif tag == b"D":
                (ncols,) = struct.unpack("!H", body[:2])
                pos = 2
                row: list[str | None] = []
                for _ in range(ncols):
                    (clen,) = struct.unpack("!i", body[pos : pos + 4])
                    pos += 4
                    if clen == -1:
                        row.append(None)
                    else:
                        row.append(body[pos : pos + clen].decode("utf-8", "replace"))
                        pos += clen
                cur_rows.append(row)
            elif tag == b"C":
                if cur_cols:
                    results.append((cur_cols, cur_rows))
                    cur_cols = []
                    cur_rows = []
            elif tag == b"E":
                if first_err is None:
                    first_err = _parse_error_fields(body)
            elif tag == b"I":
                cur_cols = []
                cur_rows = []
            elif tag == b"Z":
                break
            elif tag in (b"S", b"N", b"A"):
                continue

        if first_err is not None:
            raise PgError(first_err)
        return results


def _decode_pg_value(raw: str | None, type_oid: int) -> Any:
    if raw is None:
        return None
    if type_oid == 16:
        return raw.lower() in ("t", "true", "1")
    if type_oid in (20, 21, 23):
        try:
            return int(raw)
        except ValueError:
            return raw
    if type_oid in (700, 701):
        try:
            return float(raw)
        except ValueError:
            return raw
    if type_oid == 1700:
        try:
            return int(raw) if "." not in raw else float(raw)
        except ValueError:
            return raw
    if type_oid in (114, 3802):
        try:
            return json.loads(raw)
        except Exception:
            return raw
    return raw


def _quote_ident(ident: str) -> str:
    return '"' + ident.replace('"', '""') + '"'


def _quote_lit(val: str) -> str:
    return "'" + val.replace("'", "''") + "'"


def _split_target(target: str) -> tuple[str, str]:
    clean = target.strip().strip('"')
    if "." in clean:
        sch, tbl = clean.split(".", 1)
        return sch.strip().strip('"'), tbl.strip().strip('"')
    return "public", clean


def cmd_exec(args: argparse.Namespace) -> int:
    if args.sql_file:
        sql = open(args.sql_file, "r", encoding="utf-8").read()
    elif args.sql is not None:
        sql = args.sql
    else:
        sql = sys.stdin.read()

    with PgClient(args.uri) as client:
        rsets = client.simple_query(sql)
        if rsets:
            _cols, rows = rsets[-1]
            if rows and rows[-1]:
                val = rows[-1][0]
                if val is not None:
                    print(val)
    return 0


def cmd_query_json(args: argparse.Namespace) -> int:
    with PgClient(args.uri) as client:
        rsets = client.simple_query(args.sql)
        out: list[dict[str, Any]] = []
        if rsets:
            cols, rows = rsets[-1]
            for row in rows:
                obj: dict[str, Any] = {}
                for idx, (cname, toid) in enumerate(cols):
                    obj[cname] = _decode_pg_value(row[idx], toid)
                out.append(obj)
        print(json.dumps(out))
    return 0


def cmd_inspect(args: argparse.Namespace) -> int:
    schema, table = _split_target(args.target)
    cols_sql = (
        "SELECT column_name FROM information_schema.columns "
        f"WHERE table_schema = {_quote_lit(schema)} "
        f"AND table_name = {_quote_lit(table)} "
        "ORDER BY ordinal_position;"
    )
    with PgClient(args.uri) as client:
        col_rsets = client.simple_query(cols_sql)
        cols: list[str] = []
        if col_rsets:
            for row in col_rsets[-1][1]:
                if row and row[0]:
                    cols.append(row[0])
        if not cols:
            print(json.dumps({"exists": False, "row_count": None, "columns": []}))
            return 0

        cnt_sql = f"SELECT COUNT(*) FROM {_quote_ident(schema)}.{_quote_ident(table)};"
        cnt_rsets = client.simple_query(cnt_sql)
        row_count: int | None = None
        if cnt_rsets and cnt_rsets[-1][1]:
            raw_cnt = cnt_rsets[-1][1][0][0]
            if raw_cnt is not None:
                row_count = int(raw_cnt)
        print(json.dumps({"exists": True, "row_count": row_count, "columns": cols}))
    return 0


def main() -> int:
    parser = argparse.ArgumentParser(description="DanaFlow zero-dependency Postgres CLI")
    sub = parser.add_subparsers(dest="subcmd", required=True)

    p_exec = sub.add_parser("exec", help="Execute SQL statements against Postgres")
    p_exec.add_argument("--uri", required=True)
    p_exec.add_argument("--sql")
    p_exec.add_argument("--sql-file")

    p_qj = sub.add_parser("query-json", help="Run SELECT and output JSON row array")
    p_qj.add_argument("--uri", required=True)
    p_qj.add_argument("--sql", required=True)

    p_insp = sub.add_parser("inspect", help="Inspect relation existence, row count, and columns")
    p_insp.add_argument("--uri", required=True)
    p_insp.add_argument("--target", required=True)

    args = parser.parse_args()
    try:
        if args.subcmd == "exec":
            return cmd_exec(args)
        if args.subcmd == "query-json":
            return cmd_query_json(args)
        if args.subcmd == "inspect":
            return cmd_inspect(args)
        raise PgError(f"unknown subcommand: {args.subcmd}")
    except Exception as exc:
        print(f"danaflow-pg error: {exc}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main())
