#!/usr/bin/env python3
"""
Zero-dependency GitHub PR comment upsert helper for DanaFlow CI Impact Diffs.

Reads GITHUB_TOKEN (fallback GH_TOKEN) strictly from environment variables and
creates or updates an idempotent PR issue comment tagged with:
  <!-- danaflow-ci-diff:<marker> -->
"""

from __future__ import annotations

import argparse
import json
import os
import sys
import urllib.error
import urllib.request
from typing import Any


def _gh_request(
    url: str,
    token: str,
    method: str = "GET",
    payload: dict[str, Any] | None = None,
) -> Any:
    headers = {
        "Accept": "application/vnd.github+json",
        "Authorization": f"Bearer {token}",
        "X-GitHub-Api-Version": "2022-11-28",
        "User-Agent": "danaflow-ci-diff/0.4",
    }
    data = None
    if payload is not None:
        data = json.dumps(payload).encode("utf-8")
        headers["Content-Type"] = "application/json"

    req = urllib.request.Request(url, data=data, headers=headers, method=method)
    try:
        with urllib.request.urlopen(req, timeout=30) as resp:
            raw = resp.read().decode("utf-8", "replace")
            return json.loads(raw) if raw.strip() else {}
    except urllib.error.HTTPError as exc:
        body = exc.read().decode("utf-8", "replace")[:400]
        if token:
            body = body.replace(token, "[REDACTED]")
        raise RuntimeError(f"GitHub API {method} {url} HTTP {exc.code}: {body}") from exc
    except Exception as exc:
        msg = str(exc)
        if token:
            msg = msg.replace(token, "[REDACTED]")
        raise RuntimeError(f"GitHub API request failed: {msg}") from exc


def main() -> int:
    parser = argparse.ArgumentParser(description="DanaFlow GitHub PR comment helper")
    sub = parser.add_subparsers(dest="subcmd", required=True)
    p_cmt = sub.add_parser("comment", help="Create or update a marked PR comment")
    p_cmt.add_argument("--repo", required=True, help="GitHub owner/repo")
    p_cmt.add_argument("--pr", required=True, type=int, help="Pull request number")
    p_cmt.add_argument("--marker", required=True, help="Idempotent comment marker")
    p_cmt.add_argument("--body-file", required=True, help="Path to Markdown body file")
    p_cmt.add_argument("--delete-body", action="store_true")
    p_cmt.add_argument("--api-base", default="", help="Override GitHub REST API base URL")

    args = parser.parse_args()
    body = ""
    try:
        with open(args.body_file, "r", encoding="utf-8") as f:
            body = f.read()
    finally:
        if args.delete_body and os.path.exists(args.body_file):
            try:
                os.remove(args.body_file)
            except OSError:
                pass

    token = (os.environ.get("GITHUB_TOKEN") or os.environ.get("GH_TOKEN") or "").strip()
    if not token:
        print("danaflow-github error: GITHUB_TOKEN or GH_TOKEN environment variable is required", file=sys.stderr)
        return 1

    repo = args.repo.strip().strip("/")
    if "/" not in repo:
        print(f"danaflow-github error: invalid --repo '{repo}' (expected owner/repo)", file=sys.stderr)
        return 1

    api_base = (args.api_base or os.environ.get("GITHUB_API_URL") or "https://api.github.com").strip().rstrip("/")
    marker_tag = f"<!-- danaflow-ci-diff:{args.marker.strip()} -->"
    if marker_tag not in body:
        body = f"{marker_tag}\n{body}"

    try:
        list_url = f"{api_base}/repos/{repo}/issues/{args.pr}/comments?per_page=100"
        existing = _gh_request(list_url, token, method="GET")
        match_id: int | None = None
        if isinstance(existing, list):
            for item in existing:
                if isinstance(item, dict) and marker_tag in str(item.get("body") or ""):
                    raw_id = item.get("id")
                    if raw_id is not None:
                        match_id = int(raw_id)
                        break

        if match_id is not None:
            patch_url = f"{api_base}/repos/{repo}/issues/comments/{match_id}"
            updated = _gh_request(patch_url, token, method="PATCH", payload={"body": body})
            out = {
                "ok": True,
                "action": "updated",
                "comment_id": int(updated.get("id") or match_id),
                "html_url": str(updated.get("html_url") or ""),
            }
        else:
            created = _gh_request(
                f"{api_base}/repos/{repo}/issues/{args.pr}/comments",
                token,
                method="POST",
                payload={"body": body},
            )
            out = {
                "ok": True,
                "action": "created",
                "comment_id": int(created.get("id") or 0),
                "html_url": str(created.get("html_url") or ""),
            }

        print(json.dumps(out, separators=(",", ":")))
        return 0
    except Exception as exc:
        print(f"danaflow-github error: {exc}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main())
