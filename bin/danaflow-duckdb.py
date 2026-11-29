#!/usr/bin/env python3
"""
Self-bootstrapping DuckDB & Parquet / S3 / R2 Object-Store Lakehouse helper for DanaFlow.

Uses `import duckdb` directly when available, or seamlessly re-execs itself via
`uv run --quiet --no-project --with duckdb python3` so zero manual pip installs
are required on developer machines.

Subcommands:
  danaflow-duckdb.py exec --uri <URI> [--sql <SQL> | --sql-file <PATH>] [--search-path <SCHEMAS>]
  danaflow-duckdb.py query-json --uri <URI> --sql <SQL> [--search-path <SCHEMAS>]
  danaflow-duckdb.py inspect --uri <URI> --target <REL> [--search-path <SCHEMAS>]
  danaflow-duckdb.py inspect-parquet --path <PATH_OR_GLOB_OR_S3> [--limit N]
  danaflow-duckdb.py export --uri <URI> --target <REL> --output <PARQUET_OUT> [--partition-by c1,c2] [--compression zstd]
  danaflow-duckdb.py read-parquet-json --path <PATH_OR_GLOB_OR_S3> [--limit N]
  danaflow-duckdb.py register-parquet-view --spec-file <JSON_SPEC>
  danaflow-duckdb.py write-table --spec-file <JSON_SPEC>
  danaflow-duckdb.py health
"""

from __future__ import annotations

import argparse
import datetime as dt
import decimal
import glob
import json
import math
import os
import platform
import re
import shutil
import sqlite3
import sys
from typing import Any


def _ensure_duckdb() -> Any:
    try:
        import duckdb  # type: ignore

        return duckdb
    except ImportError:
        if os.environ.get("DANAFLOW_DUCKDB_BOOTSTRAPPED") == "1":
            print(
                "danaflow-duckdb error: failed to import 'duckdb' even after uv bootstrap",
                file=sys.stderr,
            )
            sys.exit(1)

        cands = [
            os.environ.get("DANAFLOW_DUCKDB_BIN", "").strip(),
            shutil.which("uv") or "",
            "/usr/local/bin/uv",
            os.path.expanduser("~/.local/bin/uv"),
        ]
        uv_bin = next((c for c in cands if c and os.path.basename(c).startswith("uv") and os.access(c, os.X_OK)), "")
        if not uv_bin:
            # If user explicitly set DANAFLOW_DUCKDB_BIN to a custom python interpreter, skip
            print(
                "danaflow-duckdb error: Python 'duckdb' package not installed and 'uv' was not found on PATH",
                file=sys.stderr,
            )
            sys.exit(1)

        os.environ["DANAFLOW_DUCKDB_BOOTSTRAPPED"] = "1"
        os.execvp(
            uv_bin,
            [
                uv_bin,
                "run",
                "--quiet",
                "--no-project",
                "--with",
                "duckdb",
                "python3",
                os.path.abspath(__file__),
                *sys.argv[1:],
            ],
        )


duckdb = _ensure_duckdb()

IDENT_RE = re.compile(r"^[A-Za-z_][A-Za-z0-9_]*$")
COPY_TO_RE = re.compile(r"\bCOPY\b.*?\bTO\s+'([^']+)'", re.IGNORECASE | re.DOTALL)
REMOTE_SCHEMES = ("s3://", "r2://", "gs://", "az://", "abfs://", "hf://", "http://", "https://")
HTTPFS_SCHEMES = ("s3://", "r2://", "gs://", "http://", "https://")


class DuckLakeError(RuntimeError):
    """Raised on DuckDB/Parquet configuration, query, or export failure."""


def _is_remote_uri(raw: str) -> bool:
    low = raw.strip().lower()
    return any(low.startswith(s) for s in REMOTE_SCHEMES)


def _needs_httpfs(text: str) -> bool:
    low = text.lower()
    return any(s in low for s in HTTPFS_SCHEMES)


def _normalize_object_uri(raw: str) -> tuple[str, bool]:
    s = raw.strip()
    if s.lower().startswith("r2://"):
        return "s3://" + s[5:], True
    return s, False


def _recover_abs_slash(path: str, *, allow_missing_parent: bool = False) -> str:
    if not path or path.startswith("/"):
        return path
    if os.path.exists(path):
        return path
    if os.path.exists("/" + path):
        return "/" + path
    if allow_missing_parent and "/" in path:
        top = path.split("/", 1)[0]
        if top and not os.path.exists(top) and os.path.isdir("/" + top):
            return "/" + path
    return path


def _sqlite_path_from_uri(uri: str) -> str | None:
    clean = uri.strip()
    raw: str | None = None
    if clean.startswith("sqlite:///"):
        raw = clean[len("sqlite:///") :]
    elif clean.startswith("sqlite://"):
        raw = clean[len("sqlite://") :]
    elif clean.startswith("sqlite:"):
        raw = clean[len("sqlite:") :]
    elif clean.endswith((".sqlite", ".db", ".sqlite3")):
        raw = clean
    if raw is None:
        return None
    return _recover_abs_slash(raw)


def _duckdb_path_from_uri(uri: str) -> str:
    clean = uri.strip()
    if clean.startswith("duckdb:///"):
        return _recover_abs_slash(clean[len("duckdb:///") :], allow_missing_parent=True)
    if clean.startswith("duckdb://"):
        return clean[len("duckdb://") :]
    if clean.startswith("duckdb:"):
        return clean[len("duckdb:") :]
    return clean


def _is_file_duckdb_path(db_target: str) -> bool:
    low = db_target.strip().lower()
    if not low or low == ":memory:" or low.startswith(("md:", "motherduck:")):
        return False
    return True


def _quote_ident(ident: str) -> str:
    return '"' + ident.replace('"', '""') + '"'


def _quote_lit(val: str) -> str:
    return "'" + val.replace("'", "''") + "'"


def _quote_rel(rel: str) -> str:
    clean = rel.strip()
    if not clean:
        raise DuckLakeError("empty relation name")
    if "." in clean:
        parts = [p.strip().strip('"') for p in clean.split(".") if p.strip()]
        return ".".join(_quote_ident(p) for p in parts)
    return _quote_ident(clean.strip('"'))


def _split_rel(rel: str, default_schema: str = "prod") -> tuple[str, str]:
    clean = rel.strip().strip('"')
    if "." in clean:
        sch, tbl = clean.split(".", 1)
        return sch.strip().strip('"'), tbl.strip().strip('"')
    return default_schema, clean


def _env_first(*names: str) -> str:
    for n in names:
        v = os.environ.get(n, "").strip()
        if v:
            return v
    return ""


def _configure_object_store(con: Any, text_or_uris: str) -> None:
    if not _needs_httpfs(text_or_uris):
        return

    try:
        con.execute("LOAD httpfs;")
    except Exception:
        con.execute("INSTALL httpfs; LOAD httpfs;")

    is_r2 = "r2://" in text_or_uris.lower() or bool(
        _env_first("R2_ENDPOINT", "R2_ACCOUNT_ID", "R2_ACCESS_KEY_ID")
    )
    key_id = _env_first(
        "DANAFLOW_S3_ACCESS_KEY_ID",
        "R2_ACCESS_KEY_ID" if is_r2 else "",
        "AWS_ACCESS_KEY_ID",
        "S3_ACCESS_KEY_ID",
        "R2_ACCESS_KEY_ID",
    )
    secret = _env_first(
        "DANAFLOW_S3_SECRET_ACCESS_KEY",
        "R2_SECRET_ACCESS_KEY" if is_r2 else "",
        "AWS_SECRET_ACCESS_KEY",
        "S3_SECRET_KEY",
        "R2_SECRET_ACCESS_KEY",
    )
    session_tok = _env_first("DANAFLOW_S3_SESSION_TOKEN", "AWS_SESSION_TOKEN")

    raw_endpoint = _env_first(
        "DANAFLOW_S3_ENDPOINT",
        "R2_ENDPOINT" if is_r2 else "",
        "S3_ENDPOINT",
        "AWS_ENDPOINT_URL",
        "R2_ENDPOINT",
    )
    if not raw_endpoint and is_r2:
        acct = _env_first("R2_ACCOUNT_ID")
        if acct:
            raw_endpoint = f"https://{acct}.r2.cloudflarestorage.com"

    region = _env_first("DANAFLOW_S3_REGION", "AWS_REGION", "AWS_DEFAULT_REGION")
    if not region:
        region = "auto" if is_r2 else "us-east-1"

    url_style = _env_first("DANAFLOW_S3_URL_STYLE").lower()
    use_ssl_override = _env_first("DANAFLOW_S3_USE_SSL").lower()

    if not (key_id or secret or raw_endpoint):
        # Allow anonymous public S3/HTTPS reads cleanly without empty secret errors
        return

    opts: list[str] = ["TYPE S3", f"REGION {_quote_lit(region)}"]
    if key_id:
        opts.append(f"KEY_ID {_quote_lit(key_id)}")
    if secret:
        opts.append(f"SECRET {_quote_lit(secret)}")
    if session_tok:
        opts.append(f"SESSION_TOKEN {_quote_lit(session_tok)}")

    if raw_endpoint:
        ep = raw_endpoint.strip()
        use_ssl = True
        if ep.lower().startswith("http://"):
            use_ssl = False
            ep = ep[len("http://") :]
        elif ep.lower().startswith("https://"):
            ep = ep[len("https://") :]
        ep = ep.rstrip("/")
        if use_ssl_override in ("false", "0", "no"):
            use_ssl = False
        elif use_ssl_override in ("true", "1", "yes"):
            use_ssl = True
        opts.append(f"ENDPOINT {_quote_lit(ep)}")
        opts.append(f"USE_SSL {'true' if use_ssl else 'false'}")
        opts.append(f"URL_STYLE {_quote_lit(url_style or 'path')}")
    elif url_style:
        opts.append(f"URL_STYLE {_quote_lit(url_style)}")

    con.execute(f"CREATE OR REPLACE SECRET _df_s3 ({', '.join(opts)});")


def _rewrite_r2_in_sql(sql: str) -> str:
    return re.sub(r"r2://", "s3://", sql, flags=re.IGNORECASE)


def _ensure_local_copy_dirs(sql: str) -> None:
    for m in COPY_TO_RE.finditer(sql):
        target = m.group(1).strip()
        if not target or _is_remote_uri(target):
            continue
        # If target ends with .parquet/.pq/.csv/.json, ensure its parent dir;
        # if target is a partitioned directory (no file suffix), create the dir itself.
        low = target.lower()
        if low.endswith((".parquet", ".pq", ".csv", ".json", ".jsonl", ".tsv")):
            parent = os.path.dirname(os.path.abspath(target))
            if parent:
                os.makedirs(parent, exist_ok=True)
        else:
            os.makedirs(os.path.abspath(target), exist_ok=True)


def _apply_search_path(con: Any, search_path: str | None) -> None:
    if not search_path:
        return
    parts = [p.strip() for p in search_path.split(",") if p.strip() and IDENT_RE.match(p.strip())]
    if not parts:
        return
    for p in parts:
        if p.lower() != "main":
            con.execute(f"CREATE SCHEMA IF NOT EXISTS {_quote_ident(p)};")
    con.execute(f"SET search_path = {_quote_lit(','.join(parts))};")


def _connect_duckdb(uri: str, *, read_only: bool = False) -> tuple[Any, str]:
    db_target = _duckdb_path_from_uri(uri)
    if _is_file_duckdb_path(db_target):
        if read_only:
            if not os.path.exists(db_target):
                raise FileNotFoundError(db_target)
            return duckdb.connect(db_target, read_only=True), db_target
        parent = os.path.dirname(os.path.abspath(db_target))
        if parent:
            os.makedirs(parent, exist_ok=True)
        return duckdb.connect(db_target), db_target
    return duckdb.connect(db_target), db_target


def _json_safe(v: Any) -> Any:
    if v is None:
        return None
    if isinstance(v, bool):
        return v
    if isinstance(v, int):
        return v
    if isinstance(v, float):
        return v if math.isfinite(v) else None
    if isinstance(v, decimal.Decimal):
        if v == v.to_integral_value():
            return int(v)
        fv = float(v)
        return fv if math.isfinite(fv) else str(v)
    if isinstance(v, (dt.datetime, dt.date, dt.time)):
        return v.isoformat()
    if isinstance(v, (bytes, bytearray)):
        return bytes(v).decode("utf-8", "replace")
    if isinstance(v, dict):
        return {str(k): _json_safe(val) for k, val in v.items()}
    if isinstance(v, (list, tuple)):
        return [_json_safe(item) for item in v]
    return v


def _rows_to_json(cur: Any) -> list[dict[str, Any]]:
    if cur is None or not cur.description:
        return []
    cols = [d[0] for d in cur.description]
    rows = cur.fetchall()
    return [{cols[i]: _json_safe(row[i]) for i in range(len(cols))} for row in rows]


def _resolve_parquet_expr(raw_path: str) -> tuple[str, str, bool]:
    """Returns `(read_parquet_expr, normalized_uri_or_path, is_remote)`."""
    norm, _was_r2 = _normalize_object_uri(raw_path)
    is_rem = _is_remote_uri(norm)
    resolved = norm
    if not is_rem:
        abs_p = norm
        if os.path.isdir(abs_p):
            resolved = os.path.join(abs_p.rstrip("/"), "**", "*.parquet")
    else:
        stripped = norm.rstrip("/")
        if "*" not in stripped and not stripped.lower().endswith((".parquet", ".pq")):
            resolved = stripped + "/**/*.parquet"
    expr = f"read_parquet({_quote_lit(resolved)}, hive_partitioning = true)"
    return expr, resolved, is_rem


def _local_parquet_bytes(raw_path: str, resolved_path: str) -> tuple[int, int]:
    if _is_remote_uri(raw_path):
        return 0, 0
    if os.path.isfile(raw_path):
        return os.path.getsize(raw_path), 1
    matches = glob.glob(resolved_path, recursive=True)
    if not matches and os.path.isdir(raw_path):
        for root, _dirs, files in os.walk(raw_path):
            for fn in files:
                if fn.lower().endswith((".parquet", ".pq")):
                    matches.append(os.path.join(root, fn))
    total = sum(os.path.getsize(m) for m in matches if os.path.isfile(m))
    return total, len([m for m in matches if os.path.isfile(m)])


def _duck_ddl_type(ty: str) -> str:
    return {
        "int": "BIGINT",
        "float": "DOUBLE",
        "bool": "BOOLEAN",
        "text": "VARCHAR",
        "json": "VARCHAR",
    }.get(ty, "VARCHAR")


def _ingest_type_from_duck(duck_ty: str) -> str:
    t = duck_ty.strip().lower()
    if any(x in t for x in ("int", "hugeint")):
        return "int"
    if any(x in t for x in ("double", "float", "decimal", "numeric", "real")):
        return "float"
    if "bool" in t:
        return "bool"
    if "json" in t:
        return "json"
    return "text"


def _sqlite_type_to_duck(sq_ty: str) -> str:
    t = sq_ty.strip().upper()
    if "INT" in t:
        return "BIGINT"
    if any(x in t for x in ("REAL", "FLOA", "DOUB", "NUM", "DEC")):
        return "DOUBLE"
    if "BOOL" in t:
        return "BOOLEAN"
    return "VARCHAR"


def _duck_bind_val(val: Any, ty: str) -> Any:
    if val is None:
        return None
    if ty == "json" and isinstance(val, (dict, list)):
        return json.dumps(val, separators=(",", ":"))
    return val


def _table_type_in_duck(con: Any, sch: str, tbl: str) -> str | None:
    row = con.execute(
        "SELECT table_type FROM information_schema.tables "
        "WHERE table_schema = ? AND table_name = ? LIMIT 1;",
        [sch, tbl],
    ).fetchone()
    return str(row[0]).upper() if row and row[0] else None


def _inspect_duck_relation(con: Any, sch: str, tbl: str) -> tuple[int | None, list[str], dict[str, str]]:
    ttype = _table_type_in_duck(con, sch, tbl)
    if ttype is None:
        return None, [], {}
    rel_q = f"{_quote_ident(sch)}.{_quote_ident(tbl)}"
    desc_rows = con.execute(f"DESCRIBE SELECT * FROM {rel_q};").fetchall()
    cols: list[str] = []
    types: dict[str, str] = {}
    for r in desc_rows:
        if r and r[0]:
            cname = str(r[0])
            cols.append(cname)
            types[cname] = str(r[1] or "VARCHAR")
    cnt_row = con.execute(f"SELECT COUNT(*) FROM {rel_q};").fetchone()
    rc = int(cnt_row[0]) if cnt_row else 0
    return rc, cols, types


def cmd_health(_args: argparse.Namespace) -> int:
    print(
        json.dumps(
            {
                "ok": True,
                "engine": "duckdb",
                "duckdb_version": getattr(duckdb, "__version__", "unknown"),
                "python": platform.python_version(),
            }
        )
    )
    return 0


def cmd_exec(args: argparse.Namespace) -> int:
    if args.sql_file:
        with open(args.sql_file, "r", encoding="utf-8") as f:
            sql = f.read()
    elif args.sql is not None:
        sql = args.sql
    else:
        sql = sys.stdin.read()

    if args.ensure_dir:
        os.makedirs(args.ensure_dir, exist_ok=True)

    sql_rewritten = _rewrite_r2_in_sql(sql)
    _ensure_local_copy_dirs(sql_rewritten)

    con, _db_target = _connect_duckdb(args.uri, read_only=False)
    try:
        _configure_object_store(con, sql)
        _apply_search_path(con, args.search_path)
        res = con.execute(sql_rewritten)
        if res is not None and res.description:
            rows = res.fetchall()
            if rows and rows[-1]:
                val = rows[-1][0]
                if val is not None:
                    print(_json_safe(val))
    finally:
        con.close()
    return 0


def cmd_query_json(args: argparse.Namespace) -> int:
    sql_rewritten = _rewrite_r2_in_sql(args.sql)
    db_target = _duckdb_path_from_uri(args.uri)
    ro = _is_file_duckdb_path(db_target) and os.path.exists(db_target)
    if _is_file_duckdb_path(db_target) and not os.path.exists(db_target):
        raise DuckLakeError(f"DuckDB database does not exist yet: {db_target}")

    con, _ = _connect_duckdb(args.uri, read_only=ro)
    try:
        _configure_object_store(con, args.sql)
        _apply_search_path(con, args.search_path)
        cur = con.execute(sql_rewritten)
        out = _rows_to_json(cur)
        print(json.dumps(out))
    finally:
        con.close()
    return 0


def cmd_inspect(args: argparse.Namespace) -> int:
    db_target = _duckdb_path_from_uri(args.uri)
    if _is_file_duckdb_path(db_target) and not os.path.exists(db_target):
        print(json.dumps({"exists": False, "row_count": None, "columns": [], "column_types": {}}))
        return 0

    con, _ = _connect_duckdb(args.uri, read_only=_is_file_duckdb_path(db_target))
    try:
        _configure_object_store(con, args.target)
        _apply_search_path(con, args.search_path)
        target_raw = args.target.strip()
        if target_raw.lower().startswith("read_parquet("):
            rel_expr = _rewrite_r2_in_sql(target_raw)
        elif "." in target_raw:
            sch, tbl = _split_rel(target_raw, "prod")
            if _table_type_in_duck(con, sch, tbl) is None:
                print(json.dumps({"exists": False, "row_count": None, "columns": [], "column_types": {}}))
                return 0
            rel_expr = f"{_quote_ident(sch)}.{_quote_ident(tbl)}"
        else:
            rel_expr = _quote_rel(target_raw)

        try:
            desc_rows = con.execute(f"DESCRIBE SELECT * FROM {rel_expr};").fetchall()
        except Exception:
            print(json.dumps({"exists": False, "row_count": None, "columns": [], "column_types": {}}))
            return 0

        cols: list[str] = []
        col_types: dict[str, str] = {}
        for r in desc_rows:
            if r and r[0]:
                cname = str(r[0])
                cols.append(cname)
                col_types[cname] = str(r[1] or "VARCHAR")
        if not cols:
            print(json.dumps({"exists": False, "row_count": None, "columns": [], "column_types": {}}))
            return 0

        cnt_row = con.execute(f"SELECT COUNT(*) FROM {rel_expr};").fetchone()
        rc = int(cnt_row[0]) if cnt_row else 0
        print(json.dumps({"exists": True, "row_count": rc, "columns": cols, "column_types": col_types}))
    finally:
        con.close()
    return 0


def cmd_read_parquet_json(args: argparse.Namespace) -> int:
    expr, resolved, _is_rem = _resolve_parquet_expr(args.path)
    lim_sql = f" LIMIT {max(1, min(100000, int(args.limit)))}" if args.limit and args.limit > 0 else ""
    con = duckdb.connect(":memory:")
    try:
        _configure_object_store(con, f"{args.path} {resolved}")
        cur = con.execute(f"SELECT * FROM {expr}{lim_sql};")
        print(json.dumps(_rows_to_json(cur)))
    finally:
        con.close()
    return 0


def cmd_inspect_parquet(args: argparse.Namespace) -> int:
    expr, resolved, is_rem = _resolve_parquet_expr(args.path)
    lim = max(1, min(100, int(args.limit or 10)))
    con = duckdb.connect(":memory:")
    try:
        _configure_object_store(con, f"{args.path} {resolved}")
        desc_rows = con.execute(f"DESCRIBE SELECT * FROM {expr};").fetchall()
        columns = [{"name": str(r[0]), "type": str(r[1] or "VARCHAR")} for r in desc_rows if r and r[0]]
        cnt_row = con.execute(f"SELECT COUNT(*) FROM {expr};").fetchone()
        row_count = int(cnt_row[0]) if cnt_row else 0

        row_groups = 0
        meta_files: set[str] = set()
        try:
            meta_rows = con.execute(
                f"SELECT file_name, row_group_id FROM parquet_metadata({_quote_lit(resolved)});"
            ).fetchall()
            row_groups = len({(r[0], r[1]) for r in meta_rows})
            meta_files = {str(r[0]) for r in meta_rows if r and r[0]}
        except Exception:
            row_groups = 0

        sample_cur = con.execute(f"SELECT * FROM {expr} LIMIT {lim};")
        sample_rows = _rows_to_json(sample_cur)
        local_bytes, local_files = _local_parquet_bytes(args.path, resolved)
        file_count = len(meta_files) if meta_files else local_files

        print(
            json.dumps(
                {
                    "ok": True,
                    "path": args.path,
                    "resolved_path": resolved,
                    "remote": is_rem,
                    "row_count": row_count,
                    "row_groups": row_groups,
                    "file_count": file_count,
                    "size_bytes": local_bytes,
                    "columns": columns,
                    "sample_rows": sample_rows,
                }
            )
        )
    finally:
        con.close()
    return 0


def cmd_export(args: argparse.Namespace) -> int:
    comp = (args.compression or "zstd").strip().upper()
    if comp not in ("ZSTD", "SNAPPY", "GZIP", "UNCOMPRESSED"):
        raise DuckLakeError(f"unsupported parquet compression '{args.compression}'")

    part_by: list[str] = []
    if args.partition_by:
        for p in args.partition_by.split(","):
            ps = p.strip()
            if not ps:
                continue
            if not IDENT_RE.match(ps):
                raise DuckLakeError(f"invalid partition_by column identifier '{ps}'")
            part_by.append(ps)

    norm_out, _was_r2 = _normalize_object_uri(args.output)
    is_rem = _is_remote_uri(norm_out)
    if not is_rem:
        abs_out = os.path.abspath(norm_out)
        if part_by:
            os.makedirs(abs_out, exist_ok=True)
        else:
            parent = os.path.dirname(abs_out)
            if parent:
                os.makedirs(parent, exist_ok=True)

    copy_opts = [f"FORMAT PARQUET", f"COMPRESSION {_quote_lit(comp)}"]
    if part_by:
        cols_s = ", ".join(_quote_ident(c) for c in part_by)
        copy_opts.append(f"PARTITION_BY ({cols_s})")
        copy_opts.append("OVERWRITE_OR_IGNORE 1")
    copy_opts_sql = ", ".join(copy_opts)

    sq_path = _sqlite_path_from_uri(args.uri)
    if sq_path is not None:
        if not os.path.exists(sq_path):
            raise DuckLakeError(f"SQLite database does not exist: {sq_path}")
        sq_conn = sqlite3.connect(sq_path)
        try:
            bare_target = args.target.strip().strip('"').split(".")[-1]
            q_sq = _quote_ident(bare_target)
            pragma_rows = sq_conn.execute(f"PRAGMA table_info({q_sq});").fetchall()
            if not pragma_rows:
                raise DuckLakeError(f"SQLite relation '{bare_target}' does not exist or has no columns")
            col_defs = ", ".join(
                f"{_quote_ident(str(pr[1]))} {_sqlite_type_to_duck(str(pr[2] or 'TEXT'))}" for pr in pragma_rows
            )
            cur = sq_conn.execute(f"SELECT * FROM {q_sq};")
            rows = cur.fetchall()
            row_count = len(rows)
        finally:
            sq_conn.close()

        con = duckdb.connect(":memory:")
        try:
            _configure_object_store(con, f"{args.output} {norm_out}")
            con.execute(f"CREATE TEMP TABLE _df_export ({col_defs});")
            if rows:
                ph = ", ".join("?" for _ in pragma_rows)
                con.executemany(f"INSERT INTO _df_export VALUES ({ph});", rows)
            con.execute(f"COPY (SELECT * FROM _df_export) TO {_quote_lit(norm_out)} ({copy_opts_sql});")
        finally:
            con.close()
        dialect = "sqlite"
    else:
        db_target = _duckdb_path_from_uri(args.uri)
        if _is_file_duckdb_path(db_target) and not os.path.exists(db_target):
            raise DuckLakeError(f"DuckDB database does not exist: {db_target}")
        con, _ = _connect_duckdb(args.uri, read_only=_is_file_duckdb_path(db_target))
        try:
            _configure_object_store(con, f"{args.output} {norm_out}")
            _apply_search_path(con, args.search_path)
            rel_ref = _quote_rel(args.target)
            cnt_row = con.execute(f"SELECT COUNT(*) FROM {rel_ref};").fetchone()
            row_count = int(cnt_row[0]) if cnt_row else 0
            con.execute(f"COPY (SELECT * FROM {rel_ref}) TO {_quote_lit(norm_out)} ({copy_opts_sql});")
        finally:
            con.close()
        dialect = "duckdb"

    size_bytes, _ = _local_parquet_bytes(args.output, os.path.join(args.output.rstrip("/"), "**", "*.parquet") if part_by else args.output)
    print(
        json.dumps(
            {
                "ok": True,
                "target": args.target,
                "output": args.output,
                "dialect": dialect,
                "row_count": row_count,
                "size_bytes": size_bytes,
                "compression": comp.lower(),
                "partition_by": part_by,
            }
        )
    )
    return 0


def cmd_register_parquet_view(args: argparse.Namespace) -> int:
    with open(args.spec_file, "r", encoding="utf-8") as f:
        spec = json.load(f)

    uri = spec.get("target_uri") or "duckdb://.danaflow/warehouse.duckdb"
    src_path = spec.get("path") or spec.get("url") or ""
    if not src_path:
        raise DuckLakeError("parquet source requires path or url")
    virtual_env = spec.get("virtual_env") or "prod"
    target_raw = spec.get("target_table") or spec.get("source_key") or "raw_parquet"
    quarantine_raw = spec.get("quarantine_table") or f"{target_raw}__quarantine"

    sch, tbl = _split_rel(target_raw, virtual_env)
    if virtual_env != "prod" or "." not in target_raw:
        sch = virtual_env
    q_sch, q_tbl = _split_rel(quarantine_raw, sch)
    if virtual_env != "prod" or "." not in quarantine_raw:
        q_sch = sch

    expr, resolved, _is_rem = _resolve_parquet_expr(src_path)
    rel_q = f"{_quote_ident(sch)}.{_quote_ident(tbl)}"

    con, _ = _connect_duckdb(uri, read_only=False)
    try:
        _configure_object_store(con, f"{src_path} {resolved}")
        before_rc, before_cols, _ = _inspect_duck_relation(con, sch, tbl)
        existing_ttype = _table_type_in_duck(con, sch, tbl)

        con.execute("BEGIN TRANSACTION;")
        con.execute(f"CREATE SCHEMA IF NOT EXISTS {_quote_ident(sch)};")
        if existing_ttype == "BASE TABLE":
            con.execute(f"DROP TABLE IF EXISTS {rel_q} CASCADE;")
        con.execute(f"CREATE OR REPLACE VIEW {rel_q} AS SELECT * FROM {expr};")
        con.execute("COMMIT;")

        after_rc, after_cols, after_types = _inspect_duck_relation(con, sch, tbl)
        inferred_schema = {c: _ingest_type_from_duck(after_types.get(c, "VARCHAR")) for c in after_cols}
        print(
            json.dumps(
                {
                    "ok": True,
                    "relation": f"{sch}.{tbl}",
                    "quarantine_relation": f"{q_sch}.{q_tbl}",
                    "resolved_path": resolved,
                    "before_row_count": before_rc,
                    "after_row_count": after_rc or 0,
                    "before_columns": before_cols,
                    "after_columns": after_cols,
                    "schema": inferred_schema,
                }
            )
        )
    finally:
        con.close()
    return 0


def cmd_write_table(args: argparse.Namespace) -> int:
    with open(args.spec_file, "r", encoding="utf-8") as f:
        spec = json.load(f)

    uri = spec.get("target_uri") or "duckdb://.danaflow/warehouse.duckdb"
    target_raw = spec.get("target_table") or "raw_source"
    quarantine_raw = spec.get("quarantine_table") or f"{target_raw}__quarantine"
    virtual_env = spec.get("virtual_env") or "prod"
    write_mode = (spec.get("write_mode") or "replace").lower()
    primary_key = spec.get("primary_key")
    schema: dict[str, str] = spec.get("schema") or {}
    rows: list[dict[str, Any]] = spec.get("rows") or []
    quarantined: list[dict[str, Any]] = spec.get("quarantined") or []
    source_key = spec.get("source_key") or "source"
    run_id = spec.get("run_id") or "manual"
    ingested_at = spec.get("ingested_at") or dt.datetime.now(dt.timezone.utc).isoformat().replace("+00:00", "Z")

    sch, tbl = _split_rel(target_raw, virtual_env)
    if virtual_env != "prod" or "." not in target_raw:
        sch = virtual_env
    q_sch, q_tbl = _split_rel(quarantine_raw, sch)
    if virtual_env != "prod" or "." not in quarantine_raw:
        q_sch = sch

    rel_q = f"{_quote_ident(sch)}.{_quote_ident(tbl)}"
    quar_q = f"{_quote_ident(q_sch)}.{_quote_ident(q_tbl)}"
    cols = list(schema.keys())

    con, _ = _connect_duckdb(uri, read_only=False)
    try:
        before_rc, before_cols, _before_types = _inspect_duck_relation(con, sch, tbl)
        existing_ttype = _table_type_in_duck(con, sch, tbl)

        con.execute("BEGIN TRANSACTION;")
        con.execute(f"CREATE SCHEMA IF NOT EXISTS {_quote_ident(sch)};")
        if q_sch != sch:
            con.execute(f"CREATE SCHEMA IF NOT EXISTS {_quote_ident(q_sch)};")

        if write_mode == "replace" or existing_ttype == "VIEW":
            if existing_ttype == "VIEW":
                con.execute(f"DROP VIEW IF EXISTS {rel_q} CASCADE;")
            else:
                con.execute(f"DROP TABLE IF EXISTS {rel_q} CASCADE;")
            if cols:
                col_defs = ", ".join(f"{_quote_ident(c)} {_duck_ddl_type(schema[c])}" for c in cols)
                con.execute(f"CREATE TABLE {rel_q} ({col_defs});")
        else:
            if before_rc is None:
                if cols:
                    col_defs = ", ".join(f"{_quote_ident(c)} {_duck_ddl_type(schema[c])}" for c in cols)
                    con.execute(f"CREATE TABLE IF NOT EXISTS {rel_q} ({col_defs});")
            else:
                existing_set = set(before_cols)
                for c in cols:
                    if c not in existing_set:
                        con.execute(f"ALTER TABLE {rel_q} ADD COLUMN {_quote_ident(c)} {_duck_ddl_type(schema[c])};")

        if rows and cols:
            if write_mode == "merge" and primary_key and primary_key in schema:
                pk_q = _quote_ident(primary_key)
                pk_ty = schema[primary_key]
                pk_vals = list(
                    dict.fromkeys(_duck_bind_val(r.get(primary_key), pk_ty) for r in rows if r.get(primary_key) is not None)
                )
                chunk = 400
                for i in range(0, len(pk_vals), chunk):
                    sub = pk_vals[i : i + chunk]
                    ph = ", ".join("?" for _ in sub)
                    con.execute(f"DELETE FROM {rel_q} WHERE {pk_q} IN ({ph});", sub)

            col_list = ", ".join(_quote_ident(c) for c in cols)
            placeholders = ", ".join("?" for _ in cols)
            params = [tuple(_duck_bind_val(r.get(c), schema[c]) for c in cols) for r in rows]
            con.executemany(f"INSERT INTO {rel_q} ({col_list}) VALUES ({placeholders});", params)

        if quarantined:
            con.execute(
                f"CREATE TABLE IF NOT EXISTS {quar_q} ("
                "_df_source_key VARCHAR, _df_run_id VARCHAR, _df_ingested_at VARCHAR, "
                "_df_quarantine_reason VARCHAR, _df_raw_payload VARCHAR);"
            )
            qparams = [
                (
                    source_key,
                    run_id,
                    ingested_at,
                    str(q["reason"]),
                    json.dumps(q["raw"], separators=(",", ":"), default=str),
                )
                for q in quarantined
            ]
            con.executemany(
                f"INSERT INTO {quar_q} "
                "(_df_source_key, _df_run_id, _df_ingested_at, _df_quarantine_reason, _df_raw_payload) "
                "VALUES (?, ?, ?, ?, ?);",
                qparams,
            )

        con.execute("COMMIT;")
        after_rc, after_cols, _ = _inspect_duck_relation(con, sch, tbl)
        print(
            json.dumps(
                {
                    "ok": True,
                    "relation": f"{sch}.{tbl}",
                    "quarantine_relation": f"{q_sch}.{q_tbl}",
                    "before_row_count": before_rc,
                    "after_row_count": after_rc or 0,
                    "before_columns": before_cols,
                    "after_columns": after_cols,
                }
            )
        )
    finally:
        con.close()
    return 0


def main() -> int:
    parser = argparse.ArgumentParser(description="DanaFlow DuckDB & Parquet Lakehouse helper")
    sub = parser.add_subparsers(dest="subcmd", required=True)

    sub.add_parser("health", help="Check DuckDB runtime health")

    p_exec = sub.add_parser("exec", help="Execute SQL statements against DuckDB")
    p_exec.add_argument("--uri", required=True)
    p_exec.add_argument("--sql")
    p_exec.add_argument("--sql-file")
    p_exec.add_argument("--search-path")
    p_exec.add_argument("--ensure-dir")

    p_qj = sub.add_parser("query-json", help="Execute query against DuckDB and emit JSON row array")
    p_qj.add_argument("--uri", required=True)
    p_qj.add_argument("--sql", required=True)
    p_qj.add_argument("--search-path")

    p_insp = sub.add_parser("inspect", help="Inspect DuckDB relation or Parquet view")
    p_insp.add_argument("--uri", required=True)
    p_insp.add_argument("--target", required=True)
    p_insp.add_argument("--search-path")

    p_ip = sub.add_parser("inspect-parquet", help="Zero-copy inspect local/glob/S3/R2 Parquet")
    p_ip.add_argument("--path", required=True)
    p_ip.add_argument("--limit", type=int, default=10)

    p_rp = sub.add_parser("read-parquet-json", help="Read Parquet file(s) as JSON row array")
    p_rp.add_argument("--path", required=True)
    p_rp.add_argument("--limit", type=int, default=0)

    p_exp = sub.add_parser("export", help="Export DuckDB or SQLite relation to ZSTD Parquet")
    p_exp.add_argument("--uri", required=True)
    p_exp.add_argument("--target", required=True)
    p_exp.add_argument("--output", required=True)
    p_exp.add_argument("--partition-by", default="")
    p_exp.add_argument("--compression", default="zstd")
    p_exp.add_argument("--search-path")

    p_reg = sub.add_parser("register-parquet-view", help="Register zero-copy Parquet view in DuckDB")
    p_reg.add_argument("--spec-file", required=True)

    p_wt = sub.add_parser("write-table", help="Write transactional ingestion batch to DuckDB")
    p_wt.add_argument("--spec-file", required=True)

    args = parser.parse_args()
    try:
        if args.subcmd == "health":
            return cmd_health(args)
        if args.subcmd == "exec":
            return cmd_exec(args)
        if args.subcmd == "query-json":
            return cmd_query_json(args)
        if args.subcmd == "inspect":
            return cmd_inspect(args)
        if args.subcmd == "inspect-parquet":
            return cmd_inspect_parquet(args)
        if args.subcmd == "read-parquet-json":
            return cmd_read_parquet_json(args)
        if args.subcmd == "export":
            return cmd_export(args)
        if args.subcmd == "register-parquet-view":
            return cmd_register_parquet_view(args)
        if args.subcmd == "write-table":
            return cmd_write_table(args)
        raise DuckLakeError(f"unknown subcommand: {args.subcmd}")
    except Exception as exc:
        print(f"danaflow-duckdb error: {exc}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main())
