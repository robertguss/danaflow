#!/usr/bin/env python3
"""
Zero-dependency declarative ingestion & schema-drift quarantine worker for DanaFlow.

Supports three source connectors (`rest`, `file`, `sql`), incremental cursor watermarks,
transactional `replace | append | merge` writes to SQLite or PostgreSQL (via `bin/danaflow-pg.py`),
and compile/runtime schema drift policies (`strict | evolve | quarantine`) writing rejected
records to `__quarantine` audit tables.
"""

from __future__ import annotations

import argparse
import csv
import datetime as dt
import importlib.util
import io
import json
import math
import os
import re
import sqlite3
import subprocess
import sys
import tempfile
import urllib.error
import urllib.parse
import urllib.request
from typing import Any

IDENT_RE = re.compile(r"^[A-Za-z_][A-Za-z0-9_]*$")
INT_STR_RE = re.compile(r"^[+-]?\d+$")
ALLOWED_TYPES = ("int", "float", "bool", "text", "json")


class IngestError(RuntimeError):
    """Raised on configuration, connector, or strict schema drift failure."""


def _load_pg_module() -> Any:
    here = os.path.dirname(os.path.abspath(__file__))
    pg_path = os.path.join(here, "danaflow-pg.py")
    spec = importlib.util.spec_from_file_location("danaflow_pg", pg_path)
    if spec is None or spec.loader is None:
        raise IngestError(f"unable to load Postgres helper at {pg_path}")
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


def _sanitize_ident(raw: str) -> str:
    cleaned = re.sub(r"[^A-Za-z0-9_]", "_", raw.strip())
    return cleaned if cleaned else "unnamed"


def _quote_ident(ident: str) -> str:
    return '"' + ident.replace('"', '""') + '"'


def _quote_lit(val: str) -> str:
    return "'" + val.replace("'", "''") + "'"


def _sqlite_path_from_uri(uri: str) -> str | None:
    clean = uri.strip()
    if clean.startswith("sqlite:///"):
        return clean[len("sqlite:///") :]
    if clean.startswith("sqlite://"):
        return clean[len("sqlite://") :]
    if clean.startswith("sqlite:"):
        return clean[len("sqlite:") :]
    if clean.endswith((".sqlite", ".db", ".sqlite3")):
        return clean
    return None


def _is_duckdb_uri(uri: str) -> bool:
    clean = uri.strip().lower()
    return (
        clean.startswith(("duckdb://", "duckdb:", "md:", "motherduck:"))
        or clean == ":memory:"
        or clean.endswith((".duckdb", ".ddb"))
    )


def _detect_dialect(uri: str) -> str:
    if _sqlite_path_from_uri(uri) is not None:
        return "sqlite"
    if _is_duckdb_uri(uri):
        return "duckdb"
    return "postgres"


def _duckdb_helper_path() -> str:
    here = os.path.dirname(os.path.abspath(__file__))
    return os.path.join(here, "danaflow-duckdb.py")


def _run_duckdb_helper(args: list[str]) -> Any:
    proc = subprocess.run(
        [sys.executable, _duckdb_helper_path(), *args],
        stdin=subprocess.DEVNULL,
        capture_output=True,
        text=True,
        timeout=180,
    )
    if proc.returncode != 0:
        msg = proc.stderr.strip() or proc.stdout.strip() or f"exit {proc.returncode}"
        raise IngestError(f"DuckDB helper failed: {msg}")
    raw = proc.stdout.strip()
    return json.loads(raw) if raw else {}


def _resolve_relation(raw_target: str, virtual_env: str, dialect: str) -> tuple[str | None, str, str]:
    clean_env = _sanitize_ident(virtual_env or "prod")
    raw = raw_target.strip().strip('"')
    if dialect in ("postgres", "duckdb"):
        if "." in raw and clean_env == "prod":
            sch, tbl = raw.split(".", 1)
            sch_s, tbl_s = _sanitize_ident(sch), _sanitize_ident(tbl)
        else:
            sch_s = clean_env
            tbl_s = _sanitize_ident(raw.split(".")[-1])
        return sch_s, tbl_s, f"{_quote_ident(sch_s)}.{_quote_ident(tbl_s)}"
    tbl_s = _sanitize_ident(raw.split(".")[-1])
    full = tbl_s if clean_env == "prod" else f"{clean_env}__{tbl_s}"
    return None, full, _quote_ident(full)


def _extract_path(obj: Any, path: str | None) -> Any:
    if not path:
        return obj
    cur = obj
    for part in path.split("."):
        p = part.strip()
        if not p:
            continue
        if isinstance(cur, dict) and p in cur:
            cur = cur[p]
        elif isinstance(cur, list) and p.isdigit() and int(p) < len(cur):
            cur = cur[int(p)]
        else:
            return None
    return cur


def _decode_payload_records(
    raw_bytes: bytes,
    fmt: str,
    records_path: str | None,
    hint_name: str = "",
) -> tuple[list[dict[str, Any]], Any]:
    text = raw_bytes.decode("utf-8", "replace")
    eff_fmt = fmt.lower().strip() if fmt else "auto"
    if eff_fmt == "auto":
        lower_hint = hint_name.lower().split("?", 1)[0]
        if lower_hint.endswith(".csv"):
            eff_fmt = "csv"
        elif lower_hint.endswith((".jsonl", ".ndjson")):
            eff_fmt = "jsonl"
        else:
            stripped = text.lstrip()
            if stripped.startswith(("[", "{")):
                eff_fmt = "json"
            elif "," in stripped.splitlines()[0] if stripped.splitlines() else False:
                eff_fmt = "csv"
            else:
                eff_fmt = "jsonl"

    if eff_fmt == "csv":
        reader = csv.DictReader(io.StringIO(text))
        rows: list[dict[str, Any]] = []
        for row in reader:
            cleaned = {str(k): v for k, v in row.items() if k is not None}
            rows.append(cleaned)
        return rows, rows

    if eff_fmt == "jsonl":
        rows = []
        for line in text.splitlines():
            s = line.strip()
            if not s:
                continue
            item = json.loads(s)
            if not isinstance(item, dict):
                raise IngestError("JSONL lines must decode to JSON objects")
            rows.append(item)
        return rows, rows

    parsed = json.loads(text) if text.strip() else []
    target = _extract_path(parsed, records_path) if records_path else parsed
    if records_path and target is None:
        return [], parsed
    if isinstance(target, list):
        for item in target:
            if not isinstance(item, dict):
                raise IngestError("each record in JSON array must be an object")
        return target, parsed
    if isinstance(target, dict) and not records_path:
        for fallback_key in ("data", "items", "results", "records"):
            sub = target.get(fallback_key)
            if isinstance(sub, list) and all(isinstance(x, dict) for x in sub):
                return sub, parsed
        if not target:
            return [], parsed
    raise IngestError("REST/JSON payload did not yield a list of objects (set records_path if nested)")


def _set_url_param(base_url: str, key: str, value: str) -> str:
    parsed = urllib.parse.urlparse(base_url)
    qs = urllib.parse.parse_qs(parsed.query, keep_blank_values=True)
    qs[key] = [value]
    flat: list[tuple[str, str]] = []
    for k, vals in qs.items():
        for v in vals:
            flat.append((k, v))
    new_query = urllib.parse.urlencode(flat)
    return urllib.parse.urlunparse(parsed._replace(query=new_query))


def _fetch_rest(spec: dict[str, Any], full_refresh: bool) -> tuple[list[dict[str, Any]], int]:
    base_url = spec["url"]
    headers = {"Accept": "application/json", "User-Agent": "danaflow-ingest/0.3"}
    for k, v in (spec.get("headers") or {}).items():
        headers[str(k)] = str(v)

    pagination = (spec.get("pagination") or "none").lower()
    page_param = spec.get("page_param") or "page"
    next_cursor_path = spec.get("next_cursor_path")
    cursor_param = spec.get("cursor_param")
    watermark = None if full_refresh else spec.get("watermark")
    max_pages = max(1, min(500, int(spec.get("max_pages") or 25)))
    records_path = spec.get("records_path")
    fmt = spec.get("format") or "auto"
    timeout_sec = max(5, int(spec.get("timeout_sec") or 60))

    if watermark and cursor_param:
        base_url = _set_url_param(base_url, cursor_param, str(watermark))

    all_rows: list[dict[str, Any]] = []
    pages_fetched = 0
    cursor_val: str | None = None
    seen_cursors: set[str] = set()
    offset = 0

    for page_idx in range(1, max_pages + 1):
        req_url = base_url
        if pagination == "page":
            req_url = _set_url_param(req_url, page_param, str(page_idx))
        elif pagination == "offset":
            req_url = _set_url_param(req_url, page_param, str(offset))
        elif pagination == "cursor" and cursor_val is not None:
            req_url = _set_url_param(req_url, page_param, cursor_val)

        req = urllib.request.Request(req_url, headers=headers, method="GET")
        try:
            with urllib.request.urlopen(req, timeout=timeout_sec) as resp:
                raw_bytes = resp.read()
        except urllib.error.HTTPError as exc:
            body_preview = exc.read().decode("utf-8", "replace")[:300]
            raise IngestError(f"REST HTTP {exc.code} fetching page {page_idx}: {body_preview}") from exc
        except Exception as exc:
            raise IngestError(f"REST fetch failed on page {page_idx}: {exc}") from exc

        pages_fetched += 1
        page_rows, envelope = _decode_payload_records(raw_bytes, fmt, records_path, req_url)
        all_rows.extend(page_rows)

        if pagination == "none":
            break
        if pagination == "page":
            if not page_rows:
                break
        elif pagination == "offset":
            if not page_rows:
                break
            offset += len(page_rows)
        elif pagination == "cursor":
            next_cur = None
            if isinstance(envelope, dict):
                if next_cursor_path:
                    next_cur = _extract_path(envelope, next_cursor_path)
                else:
                    for cand in ("next_cursor", "next", "cursor"):
                        if cand in envelope and envelope[cand]:
                            next_cur = envelope[cand]
                            break
            if next_cur is None or str(next_cur).strip() == "":
                break
            next_s = str(next_cur).strip()
            if next_s in seen_cursors:
                break
            seen_cursors.add(next_s)
            cursor_val = next_s

    return all_rows, pages_fetched


def _is_parquet_location(fmt: str, loc: str) -> bool:
    fmt_l = (fmt or "").strip().lower()
    if fmt_l == "parquet":
        return True
    low = loc.strip().lower().split("?", 1)[0]
    if low.endswith((".parquet", ".pq")):
        return True
    if fmt_l == "auto" and low.startswith(("s3://", "r2://", "gs://", "az://", "abfs://", "hf://")):
        return True
    return False


def _fetch_file(spec: dict[str, Any]) -> tuple[list[dict[str, Any]], int]:
    fmt = spec.get("format") or "auto"
    records_path = spec.get("records_path")
    path = spec.get("path")
    url = spec.get("url")
    if path:
        if _is_parquet_location(fmt, path):
            if not path.lower().startswith(("s3://", "r2://", "gs://", "az://", "abfs://", "hf://")) and not any(
                ch in path for ch in "*?["
            ) and not os.path.exists(path):
                raise IngestError(f"parquet source path not found: {path}")
            rows = _run_duckdb_helper(["read-parquet-json", "--path", path])
            if not isinstance(rows, list):
                raise IngestError("expected JSON array from DuckDB parquet reader")
            return rows, 1
        if not os.path.exists(path):
            raise IngestError(f"source file not found: {path}")
        with open(path, "rb") as f:
            raw = f.read()
        rows, _ = _decode_payload_records(raw, fmt, records_path, path)
        return rows, 1
    if url:
        if _is_parquet_location(fmt, url):
            rows = _run_duckdb_helper(["read-parquet-json", "--path", url])
            if not isinstance(rows, list):
                raise IngestError("expected JSON array from DuckDB parquet reader")
            return rows, 1
        headers = {"User-Agent": "danaflow-ingest/0.3"}
        for k, v in (spec.get("headers") or {}).items():
            headers[str(k)] = str(v)
        req = urllib.request.Request(url, headers=headers, method="GET")
        with urllib.request.urlopen(req, timeout=int(spec.get("timeout_sec") or 60)) as resp:
            raw = resp.read()
        rows, _ = _decode_payload_records(raw, fmt, records_path, url)
        return rows, 1
    raise IngestError("file source requires path or url")


def _build_incremental_sql(spec: dict[str, Any], full_refresh: bool) -> str:
    src_tbl = spec.get("source_table")
    src_query = spec.get("source_query")
    cursor_field = spec.get("cursor_field")
    watermark = None if full_refresh else spec.get("watermark")

    if src_query:
        base_sql = f"SELECT * FROM ({src_query}) AS _df_src"
    elif src_tbl:
        parts = [_quote_ident(p.strip()) for p in src_tbl.split(".")]
        base_sql = f"SELECT * FROM {'.'.join(parts)}"
    else:
        raise IngestError("sql source requires source_table or source_query")

    if cursor_field:
        cf_q = _quote_ident(cursor_field)
        if watermark is not None and str(watermark).strip() != "":
            wm_s = str(watermark).strip()
            try:
                num_val = float(wm_s)
                if math.isfinite(num_val):
                    wm_lit = wm_s if INT_STR_RE.match(wm_s) else repr(num_val)
                else:
                    wm_lit = _quote_lit(wm_s)
            except ValueError:
                wm_lit = _quote_lit(wm_s)
            return f"{base_sql} WHERE {cf_q} > {wm_lit} ORDER BY {cf_q} ASC;"
        return f"{base_sql} ORDER BY {cf_q} ASC;"
    return f"{base_sql};"


def _fetch_sql(spec: dict[str, Any], full_refresh: bool, pg_mod: Any) -> tuple[list[dict[str, Any]], int]:
    uri = spec.get("source_uri") or ""
    if not uri:
        raise IngestError("sql source missing resolved source_uri")
    sql = _build_incremental_sql(spec, full_refresh)
    sq_path = _sqlite_path_from_uri(uri)
    if sq_path is not None:
        if not os.path.exists(sq_path) and not sq_path.startswith("/") and os.path.exists("/" + sq_path):
            sq_path = "/" + sq_path
        if not os.path.exists(sq_path):
            raise IngestError(f"SQLite source database not found: {sq_path}")
        conn = sqlite3.connect(sq_path)
        conn.row_factory = sqlite3.Row
        try:
            cur = conn.execute(sql)
            return [dict(r) for r in cur.fetchall()], 1
        finally:
            conn.close()

    if _is_duckdb_uri(uri):
        rows = _run_duckdb_helper(["query-json", "--uri", uri, "--sql", sql])
        if not isinstance(rows, list):
            raise IngestError("expected JSON array from DuckDB sql query")
        return rows, 1

    with pg_mod.PgClient(uri) as client:
        rsets = client.simple_query(sql)
        out: list[dict[str, Any]] = []
        if rsets:
            cols, rows = rsets[-1]
            for row in rows:
                out.append({cname: pg_mod._decode_pg_value(row[i], toid) for i, (cname, toid) in enumerate(cols)})
        return out, 1


def _compare_watermark(a: Any, b: Any) -> int:
    try:
        fa = float(a)
        fb = float(b)
        if math.isfinite(fa) and math.isfinite(fb):
            return -1 if fa < fb else (1 if fa > fb else 0)
    except (TypeError, ValueError):
        pass
    sa, sb = str(a), str(b)
    return -1 if sa < sb else (1 if sa > sb else 0)


def _filter_watermark(
    rows: list[dict[str, Any]],
    cursor_field: str | None,
    prior_watermark: str | None,
    full_refresh: bool,
) -> list[dict[str, Any]]:
    if full_refresh or not cursor_field or not prior_watermark:
        return rows
    kept = []
    for row in rows:
        if cursor_field not in row or row[cursor_field] is None:
            kept.append(row)
        elif _compare_watermark(row[cursor_field], prior_watermark) > 0:
            kept.append(row)
    return kept


def _infer_value_type(val: Any) -> str:
    if isinstance(val, bool):
        return "bool"
    if isinstance(val, int):
        return "int"
    if isinstance(val, float):
        return "float"
    if isinstance(val, (dict, list)):
        return "json"
    return "text"


def _merge_inferred_type(a: str | None, b: str) -> str:
    if a is None:
        return b
    if a == b:
        return a
    if {a, b} == {"int", "float"}:
        return "float"
    return "text"


def _infer_schema_from_rows(rows: list[dict[str, Any]]) -> dict[str, str]:
    col_types: dict[str, str] = {}
    for row in rows:
        for k, v in row.items():
            if not IDENT_RE.match(k):
                continue
            if v is None or v == "":
                col_types.setdefault(k, "text")
                continue
            vt = _infer_value_type(v)
            prev = col_types.get(k)
            col_types[k] = _merge_inferred_type(prev, vt)
    return col_types


def _coerce_value(val: Any, target_type: str, is_csv_like: bool) -> tuple[bool, Any]:
    if val is None:
        return True, None
    if is_csv_like and val == "" and target_type != "text":
        return True, None

    if target_type == "text":
        if isinstance(val, (dict, list)):
            return True, json.dumps(val, separators=(",", ":"))
        return True, str(val)

    if target_type == "bool":
        if isinstance(val, bool):
            return True, val
        if isinstance(val, int) and val in (0, 1):
            return True, bool(val)
        if isinstance(val, str):
            s = val.strip().lower()
            if s in ("true", "t", "1", "yes"):
                return True, True
            if s in ("false", "f", "0", "no"):
                return True, False
        return False, None

    if target_type == "int":
        if isinstance(val, bool):
            return False, None
        if isinstance(val, int):
            return True, val
        if isinstance(val, float):
            if math.isfinite(val) and val.is_integer():
                return True, int(val)
            return False, None
        if isinstance(val, str):
            s = val.strip()
            if INT_STR_RE.match(s):
                return True, int(s)
        return False, None

    if target_type == "float":
        if isinstance(val, bool):
            return False, None
        if isinstance(val, (int, float)):
            fv = float(val)
            return (True, fv) if math.isfinite(fv) else (False, None)
        if isinstance(val, str):
            s = val.strip()
            if not s:
                return False, None
            try:
                fv = float(s)
                return (True, fv) if math.isfinite(fv) else (False, None)
            except ValueError:
                return False, None
        return False, None

    if target_type == "json":
        if isinstance(val, (dict, list)):
            return True, json.dumps(val, separators=(",", ":"))
        if isinstance(val, str):
            try:
                parsed = json.loads(val)
                return True, json.dumps(parsed, separators=(",", ":"))
            except Exception:
                return False, None
        return False, None

    return False, None


def _evaluate_drift_and_coerce(
    rows: list[dict[str, Any]],
    spec: dict[str, Any],
    is_csv_like: bool,
) -> tuple[dict[str, str], list[dict[str, Any]], list[dict[str, str]], list[dict[str, Any]], list[str]]:
    policy = (spec.get("drift_policy") or "evolve").lower()
    explicit_schema: dict[str, str] = {str(k): str(v).lower() for k, v in (spec.get("schema") or {}).items()}
    prev_schema: dict[str, str] = {
        str(k): str(v).lower() for k, v in (spec.get("previous_schema") or {}).items()
    }
    primary_key = spec.get("primary_key")
    cursor_field = spec.get("cursor_field")

    if explicit_schema:
        baseline = dict(explicit_schema)
        if policy == "evolve" and prev_schema:
            for k, v in prev_schema.items():
                baseline.setdefault(k, v)
    elif prev_schema:
        baseline = dict(prev_schema)
    else:
        baseline = _infer_schema_from_rows(rows)

    evolved_schema = dict(baseline)
    added_columns: set[str] = set()
    widened_columns: set[str] = set()
    drift_events: list[dict[str, Any]] = []
    drift_seen: set[str] = set()

    def add_drift(kind: str, column: str, detail: str) -> None:
        sig = f"{kind}:{column}"
        if sig not in drift_seen:
            drift_seen.add(sig)
            drift_events.append({"kind": kind, "column": column, "detail": detail})

    # Detect columns dropped compared to baseline across non-empty batch
    if rows and baseline:
        present_keys = {k for r in rows for k in r.keys()}
        for bcol in baseline.keys():
            if bcol not in present_keys:
                if policy == "strict":
                    raise IngestError(f"strict schema drift: expected column '{bcol}' missing from incoming batch")
                add_drift("column_dropped", bcol, f"column '{bcol}' omitted in batch")

    valid_rows: list[dict[str, Any]] = []
    quarantined: list[dict[str, str]] = []

    for row in rows:
        # Check unsafe column identifiers first
        unsafe = [k for k in row.keys() if not IDENT_RE.match(k)]
        if unsafe:
            reason = f"invalid_column_identifier:{unsafe[0]}"
            add_drift("invalid_column", unsafe[0], reason)
            if policy == "strict":
                raise IngestError(f"strict schema drift: {reason}")
            quarantined.append({"reason": reason, "raw": row})
            continue

        # Required key checks
        if primary_key and (primary_key not in row or row[primary_key] is None or str(row[primary_key]).strip() == ""):
            reason = f"missing_primary_key:{primary_key}"
            add_drift("missing_key", primary_key, reason)
            if policy == "strict":
                raise IngestError(f"strict schema drift: {reason}")
            quarantined.append({"reason": reason, "raw": row})
            continue

        if cursor_field and (cursor_field not in row or row[cursor_field] is None or str(row[cursor_field]).strip() == ""):
            reason = f"missing_cursor_field:{cursor_field}"
            add_drift("missing_cursor", cursor_field, reason)
            if policy == "strict":
                raise IngestError(f"strict schema drift: {reason}")
            quarantined.append({"reason": reason, "raw": row})
            continue

        # Check unexpected columns
        extra_cols = [k for k in row.keys() if k not in evolved_schema]
        if extra_cols:
            if policy == "strict":
                add_drift("column_added", extra_cols[0], f"unexpected column '{extra_cols[0]}'")
                raise IngestError(f"strict schema drift: unexpected column '{extra_cols[0]}'")
            if policy == "quarantine":
                add_drift("column_added", extra_cols[0], f"quarantined unexpected column '{extra_cols[0]}'")
                quarantined.append({"reason": f"unexpected_column:{extra_cols[0]}", "raw": row})
                continue
            # policy == "evolve"
            for ec in extra_cols:
                inferred = _infer_value_type(row[ec]) if row[ec] is not None else "text"
                evolved_schema[ec] = inferred
                added_columns.add(ec)
                add_drift("column_added", ec, f"evolved column '{ec}' as {inferred}")

        # Strict check if explicit schema declared and a required column is missing in this row under quarantine
        if explicit_schema and policy == "quarantine":
            missing_req = [c for c in explicit_schema.keys() if c not in row]
            if missing_req:
                add_drift("column_dropped", missing_req[0], f"missing declared column '{missing_req[0]}'")
                quarantined.append({"reason": f"missing_column:{missing_req[0]}", "raw": row})
                continue

        # Coerce known columns
        coerced_row: dict[str, Any] = {}
        row_failed_reason: str | None = None
        for col, expected_ty in list(evolved_schema.items()):
            raw_v = row.get(col)
            ok, val = _coerce_value(raw_v, expected_ty, is_csv_like)
            if ok:
                coerced_row[col] = val
            else:
                if policy == "strict":
                    add_drift("type_mismatch", col, f"value {raw_v!r} invalid for {expected_ty}")
                    raise IngestError(f"strict schema drift on '{col}': expected {expected_ty}, got {raw_v!r}")
                if policy == "quarantine":
                    add_drift("type_mismatch", col, f"quarantined invalid {expected_ty} on '{col}'")
                    row_failed_reason = f"type_mismatch:{col}:expected_{expected_ty}"
                    break
                # policy == "evolve" -> widen column to text
                evolved_schema[col] = "text"
                widened_columns.add(col)
                add_drift("type_widened", col, f"widened '{col}' from {expected_ty} to text")
                _, text_val = _coerce_value(raw_v, "text", is_csv_like)
                coerced_row[col] = text_val

        if row_failed_reason:
            quarantined.append({"reason": row_failed_reason, "raw": row})
            continue

        valid_rows.append(coerced_row)

    # Re-normalize previously accepted rows if evolve widened a column mid-batch
    if widened_columns and valid_rows:
        for r in valid_rows:
            for wc in widened_columns:
                if r.get(wc) is not None:
                    r[wc] = str(r[wc])

    return evolved_schema, valid_rows, quarantined, drift_events, sorted(added_columns)


def _sqlite_ddl_type(ty: str) -> str:
    return {"int": "INTEGER", "float": "REAL", "bool": "INTEGER", "text": "TEXT", "json": "TEXT"}.get(ty, "TEXT")


def _pg_ddl_type(ty: str) -> str:
    return {"int": "BIGINT", "float": "DOUBLE PRECISION", "bool": "BOOLEAN", "text": "TEXT", "json": "JSONB"}.get(
        ty, "TEXT"
    )


def _pg_literal(val: Any, ty: str) -> str:
    if val is None:
        return "NULL"
    if ty == "bool":
        return "TRUE" if bool(val) else "FALSE"
    if ty == "int":
        return str(int(val))
    if ty == "float":
        fv = float(val)
        if not math.isfinite(fv):
            return "NULL"
        return repr(fv)
    if ty == "json":
        s = val if isinstance(val, str) else json.dumps(val, separators=(",", ":"))
        return f"{_quote_lit(s)}::jsonb"
    return _quote_lit(str(val))


def _sqlite_bind_val(val: Any, ty: str) -> Any:
    if val is None:
        return None
    if ty == "bool":
        return 1 if bool(val) else 0
    return val


def _inspect_sqlite(conn: sqlite3.Connection, tbl_ident: str) -> tuple[int | None, list[str]]:
    row = conn.execute(
        "SELECT name FROM sqlite_master WHERE type IN ('table', 'view') AND name = ?;", (tbl_ident,)
    ).fetchone()
    if row is None:
        return None, []
    cols = [r[1] for r in conn.execute(f"PRAGMA table_info({_quote_ident(tbl_ident)});").fetchall()]
    cnt_row = conn.execute(f"SELECT COUNT(*) FROM {_quote_ident(tbl_ident)};").fetchone()
    cnt = int(cnt_row[0]) if cnt_row else 0
    return cnt, cols


def _write_sqlite(
    uri: str,
    target_rel_raw: str,
    quarantine_rel_raw: str,
    virtual_env: str,
    write_mode: str,
    primary_key: str | None,
    schema: dict[str, str],
    rows: list[dict[str, Any]],
    quarantined: list[dict[str, Any]],
    source_key: str,
    run_id: str,
    ingested_at: str,
) -> tuple[str, str, int | None, int, list[str], list[str]]:
    sq_path = _sqlite_path_from_uri(uri)
    if sq_path is None:
        raise IngestError(f"expected SQLite URI, got {uri}")
    parent = os.path.dirname(sq_path)
    if parent:
        os.makedirs(parent, exist_ok=True)

    _, tbl_ident, q_tbl = _resolve_relation(target_rel_raw, virtual_env, "sqlite")
    _, q_ident, q_quar = _resolve_relation(quarantine_rel_raw, virtual_env, "sqlite")

    conn = sqlite3.connect(sq_path)
    try:
        before_rc, before_cols = _inspect_sqlite(conn, tbl_ident)
        cols = list(schema.keys())

        with conn:
            if write_mode == "replace":
                conn.execute(f"DROP VIEW IF EXISTS {q_tbl};")
                conn.execute(f"DROP TABLE IF EXISTS {q_tbl};")
                if cols:
                    col_defs = ", ".join(f"{_quote_ident(c)} {_sqlite_ddl_type(schema[c])}" for c in cols)
                    conn.execute(f"CREATE TABLE {q_tbl} ({col_defs});")
            else:
                if before_rc is None:
                    if cols:
                        col_defs = ", ".join(f"{_quote_ident(c)} {_sqlite_ddl_type(schema[c])}" for c in cols)
                        conn.execute(f"CREATE TABLE IF NOT EXISTS {q_tbl} ({col_defs});")
                else:
                    existing_set = set(before_cols)
                    for c in cols:
                        if c not in existing_set:
                            conn.execute(
                                f"ALTER TABLE {q_tbl} ADD COLUMN {_quote_ident(c)} {_sqlite_ddl_type(schema[c])};"
                            )

            if rows and cols:
                if write_mode == "merge" and primary_key and primary_key in schema:
                    pk_q = _quote_ident(primary_key)
                    pk_ty = schema[primary_key]
                    pk_vals = list(
                        dict.fromkeys(_sqlite_bind_val(r.get(primary_key), pk_ty) for r in rows if r.get(primary_key) is not None)
                    )
                    chunk = 400
                    for i in range(0, len(pk_vals), chunk):
                        sub = pk_vals[i : i + chunk]
                        ph = ", ".join("?" for _ in sub)
                        conn.execute(f"DELETE FROM {q_tbl} WHERE {pk_q} IN ({ph});", sub)

                col_list = ", ".join(_quote_ident(c) for c in cols)
                placeholders = ", ".join("?" for _ in cols)
                params = [tuple(_sqlite_bind_val(r.get(c), schema[c]) for c in cols) for r in rows]
                conn.executemany(f"INSERT INTO {q_tbl} ({col_list}) VALUES ({placeholders});", params)

            if quarantined:
                conn.execute(
                    f"CREATE TABLE IF NOT EXISTS {q_quar} ("
                    "_df_source_key TEXT, _df_run_id TEXT, _df_ingested_at TEXT, "
                    "_df_quarantine_reason TEXT, _df_raw_payload TEXT);"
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
                conn.executemany(
                    f"INSERT INTO {q_quar} (_df_source_key, _df_run_id, _df_ingested_at, _df_quarantine_reason, _df_raw_payload) "
                    "VALUES (?, ?, ?, ?, ?);",
                    qparams,
                )

        after_rc, after_cols = _inspect_sqlite(conn, tbl_ident)
        return tbl_ident, q_ident, before_rc, after_rc or 0, before_cols, after_cols
    finally:
        conn.close()


def _inspect_pg(client: Any, sch: str, tbl: str) -> tuple[int | None, list[str], dict[str, str]]:
    cols_sql = (
        "SELECT column_name, data_type FROM information_schema.columns "
        f"WHERE table_schema = {_quote_lit(sch)} AND table_name = {_quote_lit(tbl)} "
        "ORDER BY ordinal_position;"
    )
    rsets = client.simple_query(cols_sql)
    cols: list[str] = []
    types: dict[str, str] = {}
    if rsets:
        for r in rsets[-1][1]:
            if r and r[0]:
                cols.append(r[0])
                types[r[0]] = (r[1] or "").lower()
    if not cols:
        return None, [], {}
    cnt_rsets = client.simple_query(f"SELECT COUNT(*) FROM {_quote_ident(sch)}.{_quote_ident(tbl)};")
    rc = int(cnt_rsets[-1][1][0][0]) if (cnt_rsets and cnt_rsets[-1][1]) else 0
    return rc, cols, types


def _write_postgres(
    uri: str,
    pg_mod: Any,
    target_rel_raw: str,
    quarantine_rel_raw: str,
    virtual_env: str,
    write_mode: str,
    primary_key: str | None,
    schema: dict[str, str],
    rows: list[dict[str, Any]],
    quarantined: list[dict[str, Any]],
    source_key: str,
    run_id: str,
    ingested_at: str,
) -> tuple[str, str, int | None, int, list[str], list[str]]:
    sch_opt, tbl_s, q_tbl = _resolve_relation(target_rel_raw, virtual_env, "postgres")
    sch = sch_opt or "prod"
    q_sch_opt, q_tbl_s, q_quar = _resolve_relation(quarantine_rel_raw, virtual_env, "postgres")
    q_sch = q_sch_opt or sch

    with pg_mod.PgClient(uri) as client:
        before_rc, before_cols, before_pg_types = _inspect_pg(client, sch, tbl_s)
        cols = list(schema.keys())

        stmts: list[str] = [
            "BEGIN;",
            f"CREATE SCHEMA IF NOT EXISTS {_quote_ident(sch)};",
        ]
        if q_sch != sch:
            stmts.append(f"CREATE SCHEMA IF NOT EXISTS {_quote_ident(q_sch)};")

        if write_mode == "replace":
            stmts.append(f"DROP VIEW IF EXISTS {q_tbl} CASCADE;")
            stmts.append(f"DROP TABLE IF EXISTS {q_tbl} CASCADE;")
            if cols:
                col_defs = ", ".join(f"{_quote_ident(c)} {_pg_ddl_type(schema[c])}" for c in cols)
                stmts.append(f"CREATE TABLE {q_tbl} ({col_defs});")
        else:
            if before_rc is None:
                if cols:
                    col_defs = ", ".join(f"{_quote_ident(c)} {_pg_ddl_type(schema[c])}" for c in cols)
                    stmts.append(f"CREATE TABLE IF NOT EXISTS {q_tbl} ({col_defs});")
            else:
                existing_set = set(before_cols)
                for c in cols:
                    if c not in existing_set:
                        stmts.append(f"ALTER TABLE {q_tbl} ADD COLUMN {_quote_ident(c)} {_pg_ddl_type(schema[c])};")
                    elif schema[c] == "text" and before_pg_types.get(c, "text") != "text":
                        cq = _quote_ident(c)
                        stmts.append(f"ALTER TABLE {q_tbl} ALTER COLUMN {cq} TYPE TEXT USING {cq}::TEXT;")

        if rows and cols:
            if write_mode == "merge" and primary_key and primary_key in schema:
                pk_q = _quote_ident(primary_key)
                pk_ty = schema[primary_key]
                pk_lits = list(
                    dict.fromkeys(_pg_literal(r.get(primary_key), pk_ty) for r in rows if r.get(primary_key) is not None)
                )
                chunk = 400
                for i in range(0, len(pk_lits), chunk):
                    sub = pk_lits[i : i + chunk]
                    stmts.append(f"DELETE FROM {q_tbl} WHERE {pk_q} IN ({', '.join(sub)});")

            col_list = ", ".join(_quote_ident(c) for c in cols)
            batch = 250
            for i in range(0, len(rows), batch):
                tuples_sql = ", ".join(
                    "(" + ", ".join(_pg_literal(r.get(c), schema[c]) for c in cols) + ")"
                    for r in rows[i : i + batch]
                )
                stmts.append(f"INSERT INTO {q_tbl} ({col_list}) VALUES {tuples_sql};")

        if quarantined:
            stmts.append(
                f"CREATE TABLE IF NOT EXISTS {q_quar} ("
                "_df_source_key TEXT, _df_run_id TEXT, _df_ingested_at TEXT, "
                "_df_quarantine_reason TEXT, _df_raw_payload JSONB);"
            )
            q_tuples = ", ".join(
                "("
                + ", ".join(
                    [
                        _quote_lit(source_key),
                        _quote_lit(run_id),
                        _quote_lit(ingested_at),
                        _quote_lit(str(q["reason"])),
                        _quote_lit(json.dumps(q["raw"], separators=(",", ":"), default=str)) + "::jsonb",
                    ]
                )
                + ")"
                for q in quarantined
            )
            stmts.append(
                f"INSERT INTO {q_quar} "
                "(_df_source_key, _df_run_id, _df_ingested_at, _df_quarantine_reason, _df_raw_payload) "
                f"VALUES {q_tuples};"
            )

        stmts.append("COMMIT;")
        client.simple_query("\n".join(stmts))

        after_rc, after_cols, _ = _inspect_pg(client, sch, tbl_s)
        return f"{sch}.{tbl_s}", f"{q_sch}.{q_tbl_s}", before_rc, after_rc or 0, before_cols, after_cols


def _write_duckdb(
    uri: str,
    target_rel_raw: str,
    quarantine_rel_raw: str,
    virtual_env: str,
    write_mode: str,
    primary_key: str | None,
    schema: dict[str, str],
    rows: list[dict[str, Any]],
    quarantined: list[dict[str, Any]],
    source_key: str,
    run_id: str,
    ingested_at: str,
) -> tuple[str, str, int | None, int, list[str], list[str]]:
    payload = {
        "target_uri": uri,
        "target_table": target_rel_raw,
        "quarantine_table": quarantine_rel_raw,
        "virtual_env": virtual_env,
        "write_mode": write_mode,
        "primary_key": primary_key,
        "schema": schema,
        "rows": rows,
        "quarantined": quarantined,
        "source_key": source_key,
        "run_id": run_id,
        "ingested_at": ingested_at,
    }
    tmp_path = ""
    try:
        with tempfile.NamedTemporaryFile(mode="w", suffix=".json", delete=False, encoding="utf-8") as tf:
            json.dump(payload, tf, separators=(",", ":"), default=str)
            tmp_path = tf.name
        res = _run_duckdb_helper(["write-table", "--spec-file", tmp_path])
        return (
            str(res["relation"]),
            str(res["quarantine_relation"]),
            res.get("before_row_count"),
            int(res.get("after_row_count") or 0),
            list(res.get("before_columns") or []),
            list(res.get("after_columns") or []),
        )
    finally:
        if tmp_path and os.path.exists(tmp_path):
            try:
                os.remove(tmp_path)
            except OSError:
                pass


def run_sync(spec: dict[str, Any]) -> dict[str, Any]:
    connector = (spec.get("connector") or "").lower()
    source_key = spec["source_key"]
    full_refresh = bool(spec.get("full_refresh"))
    target_uri = spec.get("target_uri") or "sqlite://.danaflow/warehouse.sqlite"
    dialect = _detect_dialect(target_uri)
    virtual_env = spec.get("virtual_env") or "prod"
    write_mode = (spec.get("write_mode") or "replace").lower()
    drift_policy = (spec.get("drift_policy") or "evolve").lower()
    primary_key = spec.get("primary_key")
    cursor_field = spec.get("cursor_field")
    prior_watermark = None if full_refresh else spec.get("watermark")
    target_table = spec.get("target_table") or source_key
    quarantine_table = spec.get("quarantine_table") or f"{target_table}__quarantine"
    run_id = spec.get("run_id") or "manual"
    ingested_at = spec.get("ingested_at") or dt.datetime.now(dt.timezone.utc).isoformat().replace("+00:00", "Z")

    if write_mode == "view":
        if dialect != "duckdb":
            raise IngestError("write_mode='view' zero-copy Parquet registration requires a duckdb:// target URI")
        tmp_path = ""
        try:
            with tempfile.NamedTemporaryFile(mode="w", suffix=".json", delete=False, encoding="utf-8") as tf:
                json.dump(spec, tf, separators=(",", ":"), default=str)
                tmp_path = tf.name
            res = _run_duckdb_helper(["register-parquet-view", "--spec-file", tmp_path])
        finally:
            if tmp_path and os.path.exists(tmp_path):
                try:
                    os.remove(tmp_path)
                except OSError:
                    pass
        after_rc = int(res.get("after_row_count") or 0)
        return {
            "ok": True,
            "source_key": source_key,
            "connector": connector,
            "relation": str(res["relation"]),
            "quarantine_relation": str(res["quarantine_relation"]),
            "dialect": dialect,
            "write_mode": write_mode,
            "drift_policy": drift_policy,
            "pages_fetched": 1,
            "rows_fetched": after_rc,
            "rows_loaded": after_rc,
            "row_count": after_rc,
            "quarantine_rows": 0,
            "new_watermark": prior_watermark,
            "schema": res.get("schema") or {},
            "drift_events": [],
            "before_row_count": res.get("before_row_count"),
            "after_row_count": after_rc,
            "before_columns": list(res.get("before_columns") or []),
            "after_columns": list(res.get("after_columns") or []),
            "error": None,
        }

    src_uri_for_sql = spec.get("source_uri") or ""
    need_pg = dialect == "postgres" or (connector == "sql" and _detect_dialect(src_uri_for_sql) == "postgres")
    pg_mod = _load_pg_module() if need_pg else None

    if connector == "rest":
        fetched_rows, pages = _fetch_rest(spec, full_refresh)
        is_csv_like = (spec.get("format") or "").lower() == "csv"
    elif connector in ("file", "parquet"):
        eff_spec = spec if connector == "file" else {**spec, "format": "parquet"}
        fetched_rows, pages = _fetch_file(eff_spec)
        fmt_l = (eff_spec.get("format") or "auto").lower()
        hint = (eff_spec.get("path") or eff_spec.get("url") or "").lower()
        is_csv_like = fmt_l == "csv" or (fmt_l == "auto" and hint.endswith(".csv"))
    elif connector == "sql":
        fetched_rows, pages = _fetch_sql(spec, full_refresh, pg_mod)
        is_csv_like = False
    else:
        raise IngestError(f"unsupported connector '{connector}'")

    filtered_rows = _filter_watermark(fetched_rows, cursor_field, prior_watermark, full_refresh)
    evolved_schema, valid_rows, quarantined, drift_events, _added = _evaluate_drift_and_coerce(
        filtered_rows, spec, is_csv_like
    )

    # Do not wipe existing append/merge table when no schema could be inferred on an empty batch
    if dialect == "sqlite":
        rel_name, q_rel_name, before_rc, after_rc, before_cols, after_cols = _write_sqlite(
            target_uri,
            target_table,
            quarantine_table,
            virtual_env,
            write_mode,
            primary_key,
            evolved_schema,
            valid_rows,
            quarantined,
            source_key,
            run_id,
            ingested_at,
        )
    elif dialect == "duckdb":
        rel_name, q_rel_name, before_rc, after_rc, before_cols, after_cols = _write_duckdb(
            target_uri,
            target_table,
            quarantine_table,
            virtual_env,
            write_mode,
            primary_key,
            evolved_schema,
            valid_rows,
            quarantined,
            source_key,
            run_id,
            ingested_at,
        )
    else:
        rel_name, q_rel_name, before_rc, after_rc, before_cols, after_cols = _write_postgres(
            target_uri,
            pg_mod,
            target_table,
            quarantine_table,
            virtual_env,
            write_mode,
            primary_key,
            evolved_schema,
            valid_rows,
            quarantined,
            source_key,
            run_id,
            ingested_at,
        )

    new_watermark = prior_watermark
    if cursor_field and valid_rows:
        cand_vals = [r[cursor_field] for r in valid_rows if r.get(cursor_field) is not None]
        if cand_vals:
            max_v = cand_vals[0]
            for cv in cand_vals[1:]:
                if _compare_watermark(cv, max_v) > 0:
                    max_v = cv
            if new_watermark is None or _compare_watermark(max_v, new_watermark) > 0:
                new_watermark = str(max_v)

    return {
        "ok": True,
        "source_key": source_key,
        "connector": connector,
        "relation": rel_name,
        "quarantine_relation": q_rel_name,
        "dialect": dialect,
        "write_mode": write_mode,
        "drift_policy": drift_policy,
        "pages_fetched": pages,
        "rows_fetched": len(filtered_rows),
        "rows_loaded": len(valid_rows),
        "row_count": after_rc,
        "quarantine_rows": len(quarantined),
        "new_watermark": new_watermark,
        "schema": evolved_schema,
        "drift_events": drift_events,
        "before_row_count": before_rc,
        "after_row_count": after_rc,
        "before_columns": before_cols,
        "after_columns": after_cols,
        "error": None,
    }


def main() -> int:
    parser = argparse.ArgumentParser(description="DanaFlow declarative source ingestion worker")
    sub = parser.add_subparsers(dest="subcmd", required=True)
    p_sync = sub.add_parser("sync", help="Sync a source defined by a JSON spec file")
    p_sync.add_argument("--spec-file", required=True)
    p_sync.add_argument("--delete-spec", action="store_true")

    args = parser.parse_args()
    spec: dict[str, Any] = {}
    try:
        with open(args.spec_file, "r", encoding="utf-8") as f:
            spec = json.load(f)
    finally:
        if args.delete_spec and os.path.exists(args.spec_file):
            try:
                os.remove(args.spec_file)
            except OSError:
                pass

    try:
        result = run_sync(spec)
        print(json.dumps(result, separators=(",", ":")))
        return 0
    except Exception as exc:
        err_out = {
            "ok": False,
            "source_key": spec.get("source_key", ""),
            "connector": spec.get("connector", ""),
            "error": str(exc),
        }
        print(json.dumps(err_out, separators=(",", ":")))
        print(f"danaflow-ingest error: {exc}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main())
