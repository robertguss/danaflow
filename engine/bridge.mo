## Two-way DanaFlow <-> DanaBook workbench bridge: notebook session handoff (`Open in DanaBook`)
## and reviewed promotion acceptance (`assets/promoted/<key>.*` + `danaflow.promoted.toml`).
module Engine.Bridge
expose is_valid_asset_key?,
build_danabook_handoff,
open_in_danabook,
accept_proposal_files

use Auth.Guard{OperatorPrincipal}
use Auth.Rbac
use Http
use Json
use Manifest.Config{AssetKind, Manifest, load_manifest}
use Store.Schema{BridgeProposalRecord}

## Strict snake_case identifier guard blocking path traversal (`..`, `/`, `\`) or TOML injection.
fn is_valid_asset_key?(raw: Text) : Bool
  s = raw.trim
  bs = s.bytes
  return false if bs.size == 0 or bs.size > 64
  var i = 0
  while i < bs.size
    b = bs.get(i).map(fn(x) x.to_int end) or 0
    lower? = b >= 97 and b <= 122
    digit? = b >= 48 and b <= 57
    if i == 0
      return false if not lower?
    else
      return false if not (lower? or digit? or b == 95)
    end
    i += 1
  end
  true
end

fn trim_slash(raw: Text) : Text
  t = raw.trim
  t.drop_suffix("/") or t
end

fn escape_toml_str(raw: Text) : Text
  raw.replace("\\", "\\\\").replace("\"", "\\\"").replace("\n", " ").replace("\r", "")
end

fn parent_prefix(path: Text) : Text
  clean = path.trim
  parts = clean.split("/")
  return "" if parts.size <= 1
  dir = parts.take(parts.size - 1).join("/")
  if dir.empty? or dir == ".": "" else: "#{dir}/"
end

## Builds a seeded notebook handoff payload with `Arvo.Dana.Policy` role ceiling for DanaBook.
fn build_danabook_handoff(
  _rf: ReadFiles,
  m: Manifest,
  principal: OperatorPrincipal,
  asset_key_opt: Option(Text),
  metric_key_opt: Option(Text),
  run_id_opt: Option(Text),
  danaflow_url: Option(Text)
) : Json
  pol_txt = Rbac.render_role_policy_text(principal.role, m)
  clean_ak = case asset_key_opt
    Some(s) if not s.trim.empty?: Some(s.trim)
    Some(_) | None: None
  end
  clean_mk = case metric_key_opt
    Some(s) if not s.trim.empty?: Some(s.trim)
    Some(_) | None: None
  end
  clean_rid = case run_id_opt
    Some(s) if not s.trim.empty?: Some(s.trim)
    Some(_) | None: None
  end

  title = case clean_ak
    Some(ak): "Explore asset: #{ak} (#{m.project.name})"
    None:
      case clean_mk
        Some(mk): "Explore metric: #{mk} (#{m.project.name})"
        None:
          case clean_rid
            Some(rid): "Triage run: #{rid} (#{m.project.name})"
            None: "DanaFlow Workbench (#{m.project.name})"
          end
      end
  end

  desc = "Handed off from DanaFlow project '#{m.project.name}' for #{principal.email} (role: #{principal.role})"
  md_lines = [
    "# #{title}",
    "",
    "- **Project:** `#{m.project.name}`",
    "- **Operator:** `#{principal.email}` (`role:#{principal.role}`)"
  ]
  (code_kind, code_src) = case clean_ak
    Some(ak):
      case m.assets.find(fn(a) a.key == ak end)
        Some(ad):
          case ad.kind
            DanaAsset(file: fp, allow_export: _, dialect: _, args: _):
              pol_ref = m.project.policy or "dana.policy"
              (
                "code",
                "# Explore Dana asset '#{ak}' (source: #{fp}, policy: #{pol_ref})\n# Write exploratory Dana expressions against Lake below.\nsummary = table\n  | asset | source_file | policy |\n  | \"#{ak}\" | \"#{fp}\" | \"#{pol_ref}\" |\nend\nsummary"
              )
            SqlAsset(file: _, dialect: _, db: _) | KeelAsset(tool: _, args: _) | CommandAsset(
              cmd: _
            ) | SourceAsset(source_key: _, connector: _):
              tbl = ad.target_table or ad.key
              ("sql", "-- Explore promoted or staged rows for asset '#{ak}'\nSELECT * FROM #{tbl} LIMIT 50;")
          end
        None: ("sql", "-- Explore asset '#{ak}'\nSELECT * FROM #{ak} LIMIT 50;")
      end
    None:
      case clean_mk
        Some(mk):
          (
            "sql",
            "-- Explore governed metric '#{mk}' breakdown\n-- Promote validated transform cells back to DanaFlow when ready.\nSELECT 1 AS ready;"
          )
        None:
          (
            "code",
            "# Write reactive Dana transformations and promote ready cells back to DanaFlow\nresult = [1, 2, 3]\nresult"
          )
      end
  end

  src_url = case danaflow_url
    Some(u) if not u.trim.empty?:
      base = trim_slash(u)
      case clean_ak
        Some(ak): "#{base}/assets/#{ak}"
        None:
          case clean_mk
            Some(_): "#{base}/metrics"
            None: "#{base}/"
          end
      end
    Some(_) | None: ""
  end

  cells = [
    Json.Object({
      "cell_id": Json.String("c_context"),
      "kind": Json.String("markdown"),
      "source": Json.String(md_lines.join("\n"))
    }),
    Json.Object({
      "cell_id": Json.String("c_explore"),
      "kind": Json.String(code_kind),
      "source": Json.String(code_src)
    })
  ]

  Json.Object({
    "title": Json.String(title),
    "description": Json.String(desc),
    "policy_text": Json.String(pol_txt),
    "source_danaflow_url": Json.String(src_url),
    "source_asset_key": case clean_ak
      Some(v): Json.String(v)
      None: Json.Null
    end,
    "source_metric_key": case clean_mk
      Some(v): Json.String(v)
      None: Json.Null
    end,
    "source_run_id": case clean_rid
      Some(v): Json.String(v)
      None: Json.Null
    end,
    "cells": Json.Array(cells)
  })
end

## Sends a DanaFlow -> DanaBook session import when `DANABOOK_URL` is configured, else returns handoff JSON.
fn open_in_danabook(
  rf: ReadFiles,
  net: Network,
  env: Env,
  m: Manifest,
  principal: OperatorPrincipal,
  asset_key_opt: Option(Text),
  metric_key_opt: Option(Text),
  run_id_opt: Option(Text),
  danaflow_url: Option(Text)
) : Result(Json, Text)
  payload = build_danabook_handoff(
    rf,
    m,
    principal,
    asset_key_opt,
    metric_key_opt,
    run_id_opt,
    danaflow_url
  )
  dbk_url = trim_slash((env.get("DANABOOK_URL") or ""))
  if dbk_url.empty?
    return Ok(
      Json.Object({
        "connected": Json.Boolean(false),
        "notebook_url": Json.Null,
        "danabook_url": Json.Null,
        "payload": payload
      })
    )
  end
  dbk_tok = (env.get("DANABOOK_API_TOKEN") or (env.get("DANABOOK_AUTH_TOKEN") or "")).trim
  base_req = Http.post("#{dbk_url}/api/bridge/import-session").header(
    "Content-Type",
    "application/json"
  )
  out_req = if dbk_tok.empty?
    base_req.json(payload)
  else
    base_req.header("Authorization", "Bearer #{dbk_tok}").json(payload)
  end
  res = case out_req.send(net)
    Ok(r): r
    Error(e): return Error("failed reaching DanaBook at #{dbk_url}: #{e}")
  end
  if res.status < 200 or res.status >= 300
    return Error("DanaBook import-session failed (HTTP #{res.status}): #{res.text or ""}")
  end
  doc = case Json.parse(res.text or "{}")
    Ok(j): j
    Error(e): return Error("invalid DanaBook JSON response: #{e}")
  end
  rel_url = (doc.text_at("url") or "/").trim
  full_url = if rel_url.starts_with?("http://") or rel_url.starts_with?("https://")
    rel_url
  else
    "#{dbk_url}#{rel_url}"
  end
  Ok(
    Json.Object({
      "connected": Json.Boolean(true),
      "notebook_id": Json.String(doc.text_at("notebook_id") or ""),
      "notebook_url": Json.String(full_url),
      "danabook_url": Json.String(dbk_url),
      "cell_count": Json.int(doc.int_at("cell_count") or 0),
      "policy_path": case doc.text_at("policy_path")
        Some(p): Json.String(p)
        None: Json.Null
      end
    })
  )
end

fn render_promoted_asset_toml(prop: BridgeProposalRecord, rel_src: Text) : Text
  header = "[asset.#{prop.asset_key}]"
  var lines = [header]
  if prop.kind == "sql"
    lines = lines.append("sql = \"#{rel_src}\"")
    lines = lines.append("materialization = \"table\"")
    lines = lines.append("target_table = \"#{prop.asset_key}\"")
  else if prop.kind == "cmd"
    lines = lines.append("cmd = \"bash #{rel_src}\"")
  else
    lines = lines.append("dana = \"#{rel_src}\"")
  end
  if not prop.description.trim.empty?
    lines = lines.append("description = \"#{escape_toml_str(prop.description.trim)}\"")
  end
  if not prop.tags.empty?
    tags_toml = prop.tags.map(fn(t) "\"#{escape_toml_str(t.trim.ascii_lowercase)}\"" end).join(", ")
    lines = lines.append("tags = [#{tags_toml}]")
  end
  case prop.schedule
    Some(sc) if not sc.trim.empty?:
      lines = lines.append("schedule = \"#{escape_toml_str(sc.trim)}\"")
    Some(_) | None: Unit
  end
  "#{lines.join("\n")}\n"
end

fn upsert_asset_toml_block(existing: Text, asset_key: Text, block: Text) : Text
  header = "[asset.#{asset_key}]"
  if not existing.contains?(header)
    trimmed = existing.trim
    if trimmed.empty?: block else: "#{trimmed}\n\n#{block}"
  else
    var out = []
    var skipping = false
    for raw_line in existing.lines
      tr = raw_line.trim
      if tr == header
        skipping = true
        out = out.append(block.trim)
      else if skipping and tr.starts_with?("[")
        skipping = false
        out = out.append(raw_line)
      else if not skipping
        out = out.append(raw_line)
      end
    end
    "#{out.join("\n").trim}\n"
  end
end

fn ensure_manifest_includes_promoted(toml_src: Text) : Text
  return toml_src if toml_src.contains?("danaflow.promoted.toml")
  if toml_src.contains?("include = [")
    return toml_src.replace("include = [", "include = [\"danaflow.promoted.toml\", ")
  end
  if toml_src.contains?("[project]")
    return toml_src.replace("[project]", "[project]\ninclude = [\"danaflow.promoted.toml\"]")
  end
  "[project]\ninclude = [\"danaflow.promoted.toml\"]\n\n#{toml_src}"
end

## Writes promoted notebook source code under `assets/promoted/` + modular `danaflow.promoted.toml`.
fn accept_proposal_files(
  files: Files,
  manifest_path: Text,
  prop: BridgeProposalRecord
) : Result(List(Text), Text)
  if not is_valid_asset_key?(prop.asset_key)
    return Error(
      "invalid asset_key '#{prop.asset_key}' (must match ^[a-z][a-z0-9_]{0,63}$ with no path separators)"
    )
  end
  ext = if prop.kind == "sql"
    ".sql"
  else if prop.kind == "cmd"
    ".sh"
  else
    ".dana"
  end
  rel_src = "assets/promoted/#{prop.asset_key}#{ext}"
  pfx = parent_prefix(manifest_path)
  full_src = "#{pfx}#{rel_src}"
  promoted_toml_path = "#{pfx}danaflow.promoted.toml"

  _mk1 = files.make_folder("#{pfx}assets")
  _mk2 = files.make_folder("#{pfx}assets/promoted")
  try files.write_text(full_src, prop.source_code).map_error(fn(e) "failed writing #{full_src}: #{e}" end)

  existing_prom = case files.read_only.read_text(promoted_toml_path)
    Ok(t): t
    Error(_): "# Auto-managed by DanaFlow <-> DanaBook Workbench Bridge\n"
  end
  block = render_promoted_asset_toml(prop, rel_src)
  next_prom = upsert_asset_toml_block(existing_prom, prop.asset_key, block)
  try files.write_text(promoted_toml_path, next_prom).map_error(
    fn(e) "failed writing #{promoted_toml_path}: #{e}" end
  )

  man_src = try files.read_only.read_text(manifest_path).map_error(
    fn(e) "failed reading #{manifest_path}: #{e}" end
  )
  next_man = ensure_manifest_includes_promoted(man_src)
  var written = [full_src, promoted_toml_path]
  if next_man != man_src
    try files.write_text(manifest_path, next_man).map_error(
      fn(e) "failed updating #{manifest_path}: #{e}" end
    )
    written = written.append(manifest_path)
  end
  Ok(written)
end

test "Engine.Bridge validates keys, hands off to DanaBook, and accepts safe promoted files"
  assert is_valid_asset_key?("course_summary_v2")
  assert not is_valid_asset_key?("../etc/passwd")
  assert not is_valid_asset_key?("UpperCase")
  assert not is_valid_asset_key?("has/slash")

  files = Files.in_memory({
    "proj/danaflow.toml": "[project]\nname = \"bridge-test\"\n\n[asset.seed_tbl]\ncmd = \"echo ok\"\ntarget_table = \"seed_tbl\"\n"
  })
  m = case load_manifest(files.read_only, "proj/danaflow.toml", Env.of({}))
    Ok(v): v
    Error(_): stop "load manifest"
  end
  principal = OperatorPrincipal(
    id: "u1",
    email: "analyst@acme.io",
    display_name: "Analyst",
    role: "analyst",
    mode: "token",
    scopes: ["assets:read", "metrics:query"],
    token_id: None,
    session: None
  )

  off = case open_in_danabook(
    files.read_only,
    Network.fake(Http.replies([])),
    Env.of({}),
    m,
    principal,
    Some("seed_tbl"),
    None,
    None,
    Some("http://127.0.0.1:8095")
  )
    Ok(j): j
    Error(_): stop "off"
  end
  assert off.bool_at("connected") == Some(false)
  assert (off.text_at("payload.policy_text") or "").contains?("forbid manual_declassify")

  payload = build_danabook_handoff(
    files.read_only,
    m,
    principal,
    Some("seed_tbl"),
    None,
    None,
    Some("http://127.0.0.1:8095")
  )
  imp_req = Http.post("http://danabook.test:8080/api/bridge/import-session").header(
    "Content-Type",
    "application/json"
  ).header("Authorization", "Bearer dbk_secret").json(payload)
  net_on = Network.fake(
    Http.replies([
      (imp_req, Http.reply(201, "{\"notebook_id\":\"nb_9\",\"url\":\"/notebooks/nb_9\",\"cell_count\":2}"))
    ])
  )
  on_res = case open_in_danabook(
    files.read_only,
    net_on,
    Env.of({"DANABOOK_URL": "http://danabook.test:8080", "DANABOOK_AUTH_TOKEN": "dbk_secret"}),
    m,
    principal,
    Some("seed_tbl"),
    None,
    None,
    Some("http://127.0.0.1:8095")
  )
    Ok(j): j
    Error(_): stop "on"
  end
  assert on_res.bool_at("connected") == Some(true)
  assert on_res.text_at("notebook_url") == Some("http://danabook.test:8080/notebooks/nb_9")

  bad_prop = BridgeProposalRecord(
    id: "p1",
    status: "pending",
    asset_key: "../evil",
    kind: "dana",
    title: "Bad",
    description: "",
    source_code: "0",
    suggested_path: "",
    tags: [],
    schedule: None,
    notebook_id: "nb_9",
    notebook_title: "Exp",
    cell_id: "c1",
    source_danabook_url: None,
    proposed_by: "a",
    proposed_at: "2026-11-29T00:00:00Z",
    reviewed_by: None,
    reviewed_at: None,
    review_note: None,
    written_files_json: "[]"
  )
  assert accept_proposal_files(files, "proj/danaflow.toml", bad_prop) is Error(_)

  ok_prop = BridgeProposalRecord(
    id: "p2",
    status: "pending",
    asset_key: "promoted_kpis",
    kind: "sql",
    title: "Promoted KPIs",
    description: "From DanaBook",
    source_code: "SELECT 1 AS n;",
    suggested_path: "assets/promoted/promoted_kpis.sql",
    tags: ["aggregate"],
    schedule: Some("0 6 * * *"),
    notebook_id: "nb_9",
    notebook_title: "Exp",
    cell_id: "c2",
    source_danabook_url: Some("http://danabook.test:8080/notebooks/nb_9"),
    proposed_by: "analyst@acme.io",
    proposed_at: "2026-11-29T00:00:00Z",
    reviewed_by: None,
    reviewed_at: None,
    review_note: None,
    written_files_json: "[]"
  )
  written = case accept_proposal_files(files, "proj/danaflow.toml", ok_prop)
    Ok(ws): ws
    Error(_): stop "accept failed"
  end
  assert written.contains?("proj/assets/promoted/promoted_kpis.sql")
  assert written.contains?("proj/danaflow.promoted.toml")
  m2 = case load_manifest(files.read_only, "proj/danaflow.toml", Env.of({}))
    Ok(v): v
    Error(_): stop "reload promoted manifest"
  end
  assert m2.assets.any?(fn(a) a.key == "promoted_kpis" end)
end
