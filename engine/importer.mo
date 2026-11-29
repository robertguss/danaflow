## Upgraded migration importers converting dbt `manifest.json` (models, snapshots, incremental specs,
## sources + freshness, schema tests -> [contract.*], semantic models/metrics -> [metric.*]) and
## `runkeel.toml` (pipelines, env wrappers, typed Keel/Dana/SQL steps, retries, schedules) into
## typed `danaflow.toml` manifests, plus Render Blueprint YAML generation.
module Engine.Importer
expose ImportOptions(..),
ImportReport(..),
default_import_options,
import_dbt_manifest_rich,
import_runkeel_toml_rich,
render_blueprint_yaml

use Json
use Manifest.Config
use Manifest.Toml

struct ImportOptions
  dialect: Text
  project_name: Option(Text)
  db_name: Text
  db_uri: Option(Text)
  include_env_scaffold: Bool
end

struct ImportReport
  source_kind: Text
  project_name: Text
  dialect: Text
  toml: Text
  assets_imported: Int
  sources_imported: Int
  contracts_imported: Int
  metrics_imported: Int
  schedules_imported: Int
  jinja_warnings: List(Text)
  notes: List(Text)
end

struct ContractAccum
  contract_key: Text
  asset_key: Text
  owner: Text
  consumers: List(Text)
  severity: Text
  freshness_sla: Option(Text)
  not_null: List(Text)
  unique_keys: List(Text)
  accepted_values: Map(Text, List(Text))
  ranges: Map(Text, Text)
  schema: Map(Text, Text)
  tags: List(Text)
end

struct SemanticMeasureSpec
  name: Text
  agg: Text
  expr: Text
end

struct SemanticModelInfo
  name: Text
  asset_key: Text
  time_dimension: Option(Text)
  dimensions: List(Text)
  measures: Map(Text, SemanticMeasureSpec)
end

struct DbtIdMaps
  used_keys: Set(Text)
  key_by_nid: Map(Text, Text)
  source_nids: List(Text)
  model_nids: List(Text)
end

fn default_import_options(dialect: Text) : ImportOptions
  d = dialect.trim.ascii_lowercase
  ImportOptions(
    dialect: if d.empty?: "auto" else: d,
    project_name: None,
    db_name: if d == "duckdb": "Lake" else: "Warehouse",
    db_uri: None,
    include_env_scaffold: true
  )
end

fn sanitize_key(raw: Text) : Text
  var out = []
  var prev_sep = false
  for ch in raw.trim.ascii_lowercase.chars
    if ch.ascii_letter? or ch.ascii_digit? or ch == '_'
      out = out.append(ch.to_text)
      prev_sep = false
    else if (ch == '-' or ch == '.' or ch == ' ' or ch == '/') and not prev_sep
      out = out.append("_")
      prev_sep = true
    end
  end
  joined = out.join("")
  stripped = if joined.starts_with?("_"): Text.from_chars(joined.chars.drop(1)) else: joined
  res = if stripped.ends_with?("_"): Text.from_chars(stripped.chars.take(stripped.chars.size - 1)) else: stripped
  if res.empty?
    "asset"
  else
    first_c = res.chars.first or 'a'
    if first_c.ascii_digit?: "n_#{res}" else: res
  end
end

fn valid_ident?(raw: Text) : Bool
  s = raw.trim
  return false if s.empty?
  var idx = 0
  for ch in s.chars
    if idx == 0
      return false if not (ch.ascii_letter? or ch == '_')
    else
      return false if not (ch.ascii_letter? or ch.ascii_digit? or ch == '_')
    end
    idx += 1
  end
  true
end

fn unique_ident(base_raw: Text, used: Set(Text)) : Text
  base = sanitize_key(base_raw)
  cand = if valid_ident?(base): base else: "asset"
  if not used.has?(cand)
    return cand
  end
  var idx = 2
  while used.has?("#{cand}_#{idx}")
    idx += 1
  end
  "#{cand}_#{idx}"
end

fn toml_str(s: Text) : Text
  Json.String(s).to_text
end

fn toml_str_list(xs: List(Text)) : Text
  items = xs.map(fn(x) toml_str(x) end).join(", ")
  "[#{items}]"
end

fn map_sql_data_type(raw_ty: Text) : Text
  t = raw_ty.trim.ascii_lowercase
  if t.empty?
    "text"
  else if ["int", "integer", "bigint", "smallint", "tinyint", "hugeint", "int2", "int4", "int8"].any?(
    fn(k) t == k or t.starts_with?("#{k}(") end
  )
    "int"
  else if ["float", "float4", "float8", "double", "double precision", "real", "numeric", "decimal", "number"].any?(
    fn(k) t == k or t.starts_with?("#{k}(") end
  )
    "float"
  else if t == "bool" or t == "boolean"
    "bool"
  else if t == "json" or t == "jsonb" or t == "variant" or t == "object"
    "json"
  else
    "text"
  end
end

fn json_text_list_from(j: Json, path: Text) : List(Text)
  var out = []
  for item in j.list_at(path) or []
    case item
      Json.String(s) if not s.trim.empty?: out = out.append(s.trim)
      Json.Number(_): out = out.append(item.to_text)
      Json.Boolean(b): out = out.append(if b: "true" else: "false")
      Json.Null | Json.String(_) | Json.Array(_) | Json.Object(_): Unit
    end
  end
  out
end

fn json_scalar_opt(j: Json, path: Text) : Option(Text)
  case j.text_at(path)
    Some(s) if not s.trim.empty?: Some(s.trim)
    Some(_) | None:
      case j.int_at(path)
        Some(n): Some("#{n}")
        None:
          case j.get(path)
            Some(Json.Number(num)): Some(num.to_text)
            Some(_) | None: None
          end
      end
  end
end

fn privacy_tags_from(tags: List(Text), meta_j: Json) : List(Text)
  var ptags = []
  for t in tags
    low = t.trim.ascii_lowercase
    if ["pii", "ferpa", "hipaa", "phi", "restricted", "confidential", "sensitive"].contains?(low)
      ptags = ptags.append(low)
    end
  end
  case meta_j.text_at("privacy")
    Some(pv):
      for p in pv.split(",")
        pt = p.trim.ascii_lowercase
        if not pt.empty?
          ptags = ptags.append(pt)
        end
      end
    None: Unit
  end
  for pv2 in json_text_list_from(meta_j, "privacy_tags")
    pt = pv2.trim.ascii_lowercase
    if not pt.empty?
      ptags = ptags.append(pt)
    end
  end
  ptags.unique.sort
end

fn extract_node_columns_schema(node_j: Json) : Map(Text, Text)
  var sch = {}
  cols_obj = case node_j.get("columns") or Json.Null
    Json.Object(m): m
    Json.Null | Json.Boolean(_) | Json.Number(_) | Json.String(_) | Json.Array(_): {}
  end
  for (cname_raw, cval) in cols_obj.entries
    cname = cname_raw.trim
    if valid_ident?(cname)
      raw_ty = cval.text_at("data_type") or (cval.text_at("type") or "")
      if not raw_ty.trim.empty?
        sch = sch.set(cname, map_sql_data_type(raw_ty))
      end
    end
  end
  sch
end

fn parse_dbt_freshness_sla(src_j: Json) : (Option(Text), Option(Text))
  err_cnt = src_j.int_at("freshness.error_after.count")
  err_per = (src_j.text_at("freshness.error_after.period") or "").trim.ascii_lowercase
  case err_cnt
    Some(c) if c > 0:
      unit = if err_per == "minute": "m" else if err_per == "day": "d" else if err_per == "hour": "h" else: ""
      return (Some("#{c}#{unit}"), Some("block")) if not unit.empty?
    Some(_) | None: Unit
  end
  warn_cnt = src_j.int_at("freshness.warn_after.count")
  warn_per = (src_j.text_at("freshness.warn_after.period") or "").trim.ascii_lowercase
  case warn_cnt
    Some(c) if c > 0:
      unit = if warn_per == "minute": "m" else if warn_per == "day": "d" else if warn_per == "hour": "h" else: ""
      return (Some("#{c}#{unit}"), Some("warn")) if not unit.empty?
    Some(_) | None: Unit
  end
  (None, None)
end

fn resolve_dbt_dialect(parsed: Json, opts: ImportOptions) : Text
  req = opts.dialect.trim.ascii_lowercase
  if not req.empty? and req != "auto"
    if req == "postgresql": "postgres" else: req
  else
    ad = (parsed.text_at("metadata.adapter_type") or "postgres").trim.ascii_lowercase
    if ad.contains?("duckdb")
      "duckdb"
    else if ad.contains?("sqlite")
      "sqlite"
    else
      "postgres"
    end
  end
end

fn default_db_uri_for(dialect: Text, opts: ImportOptions) : Text
  case opts.db_uri
    Some(u) if not u.trim.empty?: u.trim
    Some(_) | None:
      if dialect == "duckdb"
        "duckdb://.danaflow/lakehouse.duckdb"
      else if dialect == "sqlite"
        "sqlite://.danaflow/warehouse.sqlite"
      else
        "$DATABASE_URL"
      end
  end
end

fn empty_contract_accum(asset_key: Text) : ContractAccum
  ContractAccum(
    contract_key: "#{asset_key}_contract",
    asset_key: asset_key,
    owner: "",
    consumers: [],
    severity: "block",
    freshness_sla: None,
    not_null: [],
    unique_keys: [],
    accepted_values: {},
    ranges: {},
    schema: {},
    tags: []
  )
end

fn resolve_target_asset_for_test(test_j: Json, key_by_nid: Map(Text, Text)) : Option(Text)
  case test_j.text_at("attached_node")
    Some(an):
      case key_by_nid.get(an.trim)
        Some(k): return Some(k)
        None: Unit
      end
    None: Unit
  end
  for dn in json_text_list_from(test_j, "depends_on.nodes")
    case key_by_nid.get(dn)
      Some(k): return Some(k)
      None: Unit
    end
  end
  None
end

fn parse_float_lit_opt(raw: Option(Text)) : Text
  case raw
    Some(s):
      t = s.trim
      case t.to_float
        Some(f) if not f.nan? and not f.infinite?: t
        Some(_) | None: ""
      end
    None: ""
  end
end

fn normalize_agg_name(raw_agg: Text) : Text
  a = raw_agg.trim.ascii_lowercase
  if a == "sum"
    "sum"
  else if a == "average" or a == "avg"
    "avg"
  else if a == "count_distinct" or a == "distinct_count"
    "count_distinct"
  else if a == "count"
    "count"
  else if a == "min"
    "min"
  else if a == "max"
    "max"
  else
    "sum"
  end
end

fn object_or_array_values(j: Json) : List(Json)
  case j
    Json.Object(m): m.keys.sort.filter_map(fn(k) m.get(k) end)
    Json.Array(items): items
    Json.Null | Json.Boolean(_) | Json.Number(_) | Json.String(_): []
  end
end

fn build_dbt_id_maps(sources_map: Map(Text, Json), nodes_map: Map(Text, Json)) : DbtIdMaps
  var used_keys = Set.empty
  var key_by_nid = {}
  var source_nids = []
  var model_nids = []

  for sid in sources_map.keys.sort
    case sources_map.get(sid)
      Some(sj):
        sname = (sj.text_at("source_name") or "raw").trim
        tname = (sj.text_at("name") or (sj.text_at("identifier") or sid)).trim
        cand = if used_keys.has?(sanitize_key(tname)): "#{sname}_#{tname}" else: tname
        k = unique_ident(cand, used_keys)
        used_keys = used_keys.add(k)
        key_by_nid = key_by_nid.set(sid, k)
        source_nids = source_nids.append(sid)
      None: Unit
    end
  end

  for nid in nodes_map.keys.sort
    case nodes_map.get(nid)
      Some(nj):
        rtype = (nj.text_at("resource_type") or "").trim
        if rtype == "model" or rtype == "snapshot" or rtype == "seed"
          raw_n = (nj.text_at("name") or nid).trim
          k = unique_ident(raw_n, used_keys)
          used_keys = used_keys.add(k)
          key_by_nid = key_by_nid.set(nid, k)
          model_nids = model_nids.append(nid)
        end
      None: Unit
    end
  end

  DbtIdMaps(
    used_keys: used_keys,
    key_by_nid: key_by_nid,
    source_nids: source_nids,
    model_nids: model_nids
  )
end

fn emit_dbt_sources(
  sources_map: Map(Text, Json),
  ids: DbtIdMaps,
  db_name: Text,
  contracts_in: Map(Text, ContractAccum)
) : (List(Text), Int, Map(Text, ContractAccum))
  var lines = []
  var count = 0
  var contracts = contracts_in
  for sid in ids.source_nids
    sj = sources_map.get(sid) or Json.Null
    skey = ids.key_by_nid.get(sid) or "raw_source"
    count += 1
    src_sch_raw = (sj.text_at("schema") or "public").trim
    src_ident_raw = (sj.text_at("identifier") or (sj.text_at("name") or skey)).trim
    src_tbl = if valid_ident?(src_sch_raw) and valid_ident?(src_ident_raw)
      "#{src_sch_raw}.#{src_ident_raw}"
    else if valid_ident?(src_ident_raw)
      src_ident_raw
    else
      skey
    end
    desc = (sj.text_at("description") or "").trim
    own = (sj.text_at("meta.owner") or (sj.text_at("config.meta.owner") or "")).trim
    tags = json_text_list_from(sj, "tags").unique
    col_sch = extract_node_columns_schema(sj)
    (sla_opt, sla_sev_opt) = parse_dbt_freshness_sla(sj)

    lines = lines.concat([
      "[source.#{skey}]",
      "kind = \"sql\"",
      "source_db = #{toml_str(db_name)}",
      "source_table = #{toml_str(src_tbl)}",
      "db = #{toml_str(db_name)}",
      "target_table = #{toml_str(skey)}",
      "write_mode = \"replace\"",
      "drift_policy = \"evolve\""
    ])
    if not desc.empty?
      lines = lines.append("description = #{toml_str(desc)}")
    end
    if not own.empty?
      lines = lines.append("owner = #{toml_str(own)}")
    end
    if not tags.empty?
      lines = lines.append("tags = #{toml_str_list(tags)}")
    end
    if not col_sch.empty?
      sch_items = col_sch.keys.sort.map(fn(ck) "#{ck} = #{toml_str(col_sch.get(ck) or "text")}" end)
      lines = lines.append("schema = { #{sch_items.join(", ")} }")
    end
    lines = lines.append("")

    if not col_sch.empty? or sla_opt is Some(_)
      acc = contracts.get(skey) or empty_contract_accum(skey)
      next_sev = case sla_sev_opt
        Some(sv): sv
        None: acc.severity
      end
      next_sla = if sla_opt is Some(_): sla_opt else: acc.freshness_sla
      contracts = contracts.set(
        skey,
        ContractAccum(
          contract_key: acc.contract_key,
          asset_key: skey,
          owner: if acc.owner.empty?: own else: acc.owner,
          consumers: acc.consumers,
          severity: next_sev,
          freshness_sla: next_sla,
          not_null: acc.not_null,
          unique_keys: acc.unique_keys,
          accepted_values: acc.accepted_values,
          ranges: acc.ranges,
          schema: col_sch,
          tags: acc.tags.concat(tags).unique
        )
      )
    end
  end
  (lines, count, contracts)
end

fn resolve_dbt_materialization(nj: Json, rtype: Text) : Text
  mat_raw = (nj.text_at("config.materialized") or "view").trim.ascii_lowercase
  if rtype == "snapshot"
    "scd2"
  else if mat_raw == "view" or mat_raw == "table"
    mat_raw
  else if mat_raw == "ephemeral"
    "view"
  else if mat_raw == "incremental"
    uk_s = json_scalar_opt(nj, "config.unique_key") or (json_text_list_from(nj, "config.unique_key").first or "")
    tcol_s = (nj.text_at("meta.time_column") or (nj.text_at("config.partition_by.field") or "")).trim
    if valid_ident?(uk_s)
      "incremental_key"
    else if valid_ident?(tcol_s)
      "incremental_time"
    else
      "table"
    end
  else
    "table"
  end
end

fn emit_dbt_models(
  nodes_map: Map(Text, Json),
  ids: DbtIdMaps,
  eff_dialect: Text,
  db_name: Text,
  contracts_in: Map(Text, ContractAccum)
) : (List(Text), Int, Map(Text, ContractAccum), List(Text))
  var lines = []
  var count = 0
  var contracts = contracts_in
  var jinja_warnings = []

  for nid in ids.model_nids
    nj = nodes_map.get(nid) or Json.Null
    akey = ids.key_by_nid.get(nid) or "model"
    count += 1
    rtype = (nj.text_at("resource_type") or "model").trim
    orig_path = (nj.text_at("original_file_path") or "models/#{akey}.sql").trim
    desc = (nj.text_at("description") or "").trim
    own = (nj.text_at("meta.owner") or (nj.text_at("config.meta.owner") or "")).trim
    tags = json_text_list_from(nj, "tags")
    meta_j = nj.get("meta") or Json.Null
    all_tags = tags.concat(privacy_tags_from(tags, meta_j)).unique
    mat = resolve_dbt_materialization(nj, rtype)

    var deps = []
    for dn in json_text_list_from(nj, "depends_on.nodes")
      case ids.key_by_nid.get(dn)
        Some(dk) if dk != akey: deps = deps.append(dk)
        Some(_) | None: Unit
      end
    end
    deps_u = deps.unique

    lines = lines.append("[asset.#{akey}]")
    lines = lines.append("group = #{toml_str(rtype)}")
    if not desc.empty?
      lines = lines.append("description = #{toml_str(desc)}")
    end
    if not own.empty?
      lines = lines.append("owner = #{toml_str(own)}")
    end
    lines = lines.append("sql = #{toml_str(orig_path)}")
    lines = lines.append("dialect = #{toml_str(eff_dialect)}")
    lines = lines.append("db = #{toml_str(db_name)}")
    lines = lines.append("materialization = #{toml_str(mat)}")
    if mat == "incremental_key"
      uk_s = json_scalar_opt(nj, "config.unique_key") or (json_text_list_from(nj, "config.unique_key").first or "id")
      lines = lines.append("unique_key = #{toml_str(uk_s)}")
    else if mat == "incremental_time"
      tcol_s = (nj.text_at("meta.time_column") or (nj.text_at("config.partition_by.field") or "updated_at")).trim
      lines = lines.append("time_column = #{toml_str(tcol_s)}")
      lines = lines.append("lookback_days = 3")
    else if mat == "scd2"
      uk_raw = json_scalar_opt(nj, "config.unique_key") or (json_text_list_from(nj, "config.unique_key").first or "id")
      uk_s = if valid_ident?(uk_raw): uk_raw else: "id"
      ua_raw = (nj.text_at("config.updated_at") or "updated_at").trim
      ua_s = if valid_ident?(ua_raw): ua_raw else: "updated_at"
      lines = lines.append("unique_key = #{toml_str(uk_s)}")
      lines = lines.append("updated_at = #{toml_str(ua_s)}")
    end
    lines = lines.append("target_table = #{toml_str(akey)}")
    if not deps_u.empty?
      lines = lines.append("deps = #{toml_str_list(deps_u)}")
    end
    if not all_tags.empty?
      lines = lines.append("tags = #{toml_str_list(all_tags)}")
    end
    lines = lines.append("checks = [{ name = \"sqlkeel_check\", kind = \"sqlkeel\", blocking = true }]")
    lines = lines.append("")

    raw_sql = (nj.text_at("raw_code") or (nj.text_at("raw_sql") or "")).trim
    if raw_sql.contains?("{{")
      jinja_warnings = jinja_warnings.append(
        "#{akey} (#{orig_path}): contains dbt Jinja `{{ ... }}` macros — replace ref()/source() with direct Virtual Env relation names or run `dbt compile`."
      )
    end

    col_sch = extract_node_columns_schema(nj)
    sla_meta = (nj.text_at("meta.freshness_sla") or (nj.text_at("config.meta.freshness_sla") or "")).trim
    enforced_contract = nj.bool_at("config.contract.enforced") or false
    consumers = json_text_list_from(nj, "meta.consumers").concat(json_text_list_from(nj, "config.meta.consumers")).unique
    if not col_sch.empty? or not sla_meta.empty? or enforced_contract
      acc = contracts.get(akey) or empty_contract_accum(akey)
      var next_sch = acc.schema
      for (ck, cty) in col_sch.entries
        next_sch = next_sch.set(ck, cty)
      end
      next_sla = if not sla_meta.empty? and Config.parse_duration_sec(sla_meta) is Some(_)
        Some(sla_meta)
      else
        acc.freshness_sla
      end
      contracts = contracts.set(
        akey,
        ContractAccum(
          contract_key: acc.contract_key,
          asset_key: akey,
          owner: if acc.owner.empty?: own else: acc.owner,
          consumers: acc.consumers.concat(consumers).unique,
          severity: acc.severity,
          freshness_sla: next_sla,
          not_null: acc.not_null,
          unique_keys: acc.unique_keys,
          accepted_values: acc.accepted_values,
          ranges: acc.ranges,
          schema: next_sch,
          tags: acc.tags.concat(all_tags).unique
        )
      )
    end
  end
  (lines, count, contracts, jinja_warnings.unique)
end

fn apply_one_dbt_test(
  nj: Json,
  key_by_nid: Map(Text, Text),
  contracts_in: Map(Text, ContractAccum)
) : (Map(Text, ContractAccum), Option(Text))
  target_k = case resolve_target_asset_for_test(nj, key_by_nid)
    Some(k): k
    None: return (contracts_in, None)
  end
  tname = (nj.text_at("test_metadata.name") or "").trim.ascii_lowercase
  kwargs = case nj.get("test_metadata")
    Some(tm): tm.get("kwargs") or Json.Null
    None: Json.Null
  end
  col_raw = (nj.text_at("column_name") or (kwargs.text_at("column_name") or "")).trim
  sev_raw = (nj.text_at("config.severity") or "error").trim.ascii_lowercase
  sev = if sev_raw == "warn": "warn" else: "block"
  acc = contracts_in.get(target_k) or empty_contract_accum(target_k)
  next_sev = if sev == "block": "block" else: acc.severity

  if tname == "not_null" and valid_ident?(col_raw)
    next = ContractAccum(
      contract_key: acc.contract_key,
      asset_key: acc.asset_key,
      owner: acc.owner,
      consumers: acc.consumers,
      severity: next_sev,
      freshness_sla: acc.freshness_sla,
      not_null: acc.not_null.append(col_raw).unique,
      unique_keys: acc.unique_keys,
      accepted_values: acc.accepted_values,
      ranges: acc.ranges,
      schema: acc.schema,
      tags: acc.tags
    )
    return (contracts_in.set(target_k, next), None)
  end
  if tname == "unique" and valid_ident?(col_raw)
    next = ContractAccum(
      contract_key: acc.contract_key,
      asset_key: acc.asset_key,
      owner: acc.owner,
      consumers: acc.consumers,
      severity: next_sev,
      freshness_sla: acc.freshness_sla,
      not_null: acc.not_null,
      unique_keys: acc.unique_keys.append(col_raw).unique,
      accepted_values: acc.accepted_values,
      ranges: acc.ranges,
      schema: acc.schema,
      tags: acc.tags
    )
    return (contracts_in.set(target_k, next), None)
  end
  if tname.contains?("unique_combination_of_columns")
    ucols = json_text_list_from(kwargs, "combination_of_columns").filter(valid_ident?)
    if not ucols.empty?
      next = ContractAccum(
        contract_key: acc.contract_key,
        asset_key: acc.asset_key,
        owner: acc.owner,
        consumers: acc.consumers,
        severity: next_sev,
        freshness_sla: acc.freshness_sla,
        not_null: acc.not_null,
        unique_keys: acc.unique_keys.append(ucols.join(",")).unique,
        accepted_values: acc.accepted_values,
        ranges: acc.ranges,
        schema: acc.schema,
        tags: acc.tags
      )
      return (contracts_in.set(target_k, next), None)
    end
  end
  if tname.contains?("accepted_values") and valid_ident?(col_raw)
    vals = json_text_list_from(kwargs, "values")
    if not vals.empty?
      next = ContractAccum(
        contract_key: acc.contract_key,
        asset_key: acc.asset_key,
        owner: acc.owner,
        consumers: acc.consumers,
        severity: next_sev,
        freshness_sla: acc.freshness_sla,
        not_null: acc.not_null,
        unique_keys: acc.unique_keys,
        accepted_values: acc.accepted_values.set(col_raw, vals.unique),
        ranges: acc.ranges,
        schema: acc.schema,
        tags: acc.tags
      )
      return (contracts_in.set(target_k, next), None)
    end
  end
  if (tname.contains?("accepted_range") or tname.contains?("expect_column_values_to_be_between")) and
    valid_ident?(col_raw)
    lo = parse_float_lit_opt(json_scalar_opt(kwargs, "min_value"))
    hi = parse_float_lit_opt(json_scalar_opt(kwargs, "max_value"))
    if not lo.empty? or not hi.empty?
      next = ContractAccum(
        contract_key: acc.contract_key,
        asset_key: acc.asset_key,
        owner: acc.owner,
        consumers: acc.consumers,
        severity: next_sev,
        freshness_sla: acc.freshness_sla,
        not_null: acc.not_null,
        unique_keys: acc.unique_keys,
        accepted_values: acc.accepted_values,
        ranges: acc.ranges.set(col_raw, "#{lo}..#{hi}"),
        schema: acc.schema,
        tags: acc.tags
      )
      return (contracts_in.set(target_k, next), None)
    end
  end
  if not tname.empty?
    return (contracts_in, Some("Skipped custom dbt test '#{tname}' on #{target_k}"))
  end
  (contracts_in, None)
end

fn emit_contract_blocks(
  contracts_map: Map(Text, ContractAccum),
  used_in: Set(Text)
) : (List(Text), Int, Set(Text))
  var lines = []
  var count = 0
  var used = used_in
  for ak in contracts_map.keys.sort
    acc = case contracts_map.get(ak)
      Some(a): a
      None: continue
    end
    has_rules = (not acc.not_null.empty?) or (not acc.unique_keys.empty?) or (not acc.accepted_values.empty?) or (
      not acc.ranges.empty?
    ) or (not acc.schema.empty?) or (acc.freshness_sla is Some(_))
    continue if not has_rules
    ckey = unique_ident(acc.contract_key, used)
    used = used.add(ckey)
    count += 1
    lines = lines.append("[contract.#{ckey}]")
    lines = lines.append("asset = #{toml_str(acc.asset_key)}")
    if not acc.owner.empty?
      lines = lines.append("owner = #{toml_str(acc.owner)}")
    end
    if not acc.consumers.empty?
      lines = lines.append("consumers = #{toml_str_list(acc.consumers)}")
    end
    lines = lines.append("severity = #{toml_str(acc.severity)}")
    case acc.freshness_sla
      Some(sla): lines = lines.append("freshness_sla = #{toml_str(sla)}")
      None: Unit
    end
    if not acc.not_null.empty?
      lines = lines.append("not_null = #{toml_str_list(acc.not_null)}")
    end
    if not acc.unique_keys.empty?
      lines = lines.append("unique = #{toml_str_list(acc.unique_keys)}")
    end
    if not acc.accepted_values.empty?
      av_items = acc.accepted_values.keys.sort.map(
        fn(c) "#{c} = #{toml_str_list(acc.accepted_values.get(c) or [])}" end
      )
      lines = lines.append("accepted_values = { #{av_items.join(", ")} }")
    end
    if not acc.ranges.empty?
      rng_items = acc.ranges.keys.sort.map(
        fn(c) "#{c} = #{toml_str(acc.ranges.get(c) or "")}" end
      )
      lines = lines.append("range = { #{rng_items.join(", ")} }")
    end
    if not acc.schema.empty?
      sch_items = acc.schema.keys.sort.map(
        fn(c) "#{c} = #{toml_str(acc.schema.get(c) or "text")}" end
      )
      lines = lines.append("schema = { #{sch_items.join(", ")} }")
    end
    if not acc.tags.empty?
      lines = lines.append("tags = #{toml_str_list(acc.tags)}")
    end
    lines = lines.append("")
  end
  (lines, count, used)
end

fn index_dbt_measures(
  parsed: Json,
  ids: DbtIdMaps
) : Map(Text, (Text, SemanticMeasureSpec, List(Text), Option(Text)))
  var sem_by_measure = {}
  for sm_j in object_or_array_values(parsed.get("semantic_models") or Json.Null)
    sm_name = (sm_j.text_at("name") or "").trim
    continue if sm_name.empty?
    var asset_opt = None
    for dn in json_text_list_from(sm_j, "depends_on.nodes")
      case ids.key_by_nid.get(dn)
        Some(k):
          asset_opt = Some(k)
          break
        None: Unit
      end
    end
    if asset_opt is None
      rel_alias = sanitize_key((sm_j.text_at("node_relation.alias") or "").trim)
      if ids.used_keys.has?(rel_alias)
        asset_opt = Some(rel_alias)
      end
    end
    sm_asset = case asset_opt
      Some(a): a
      None: continue
    end
    var dims = []
    var td_opt = None
    for d_j in sm_j.list_at("dimensions") or []
      dname = (d_j.text_at("name") or "").trim
      continue if not valid_ident?(dname)
      dims = dims.append(dname)
      if (d_j.text_at("type") or "").trim.ascii_lowercase == "time" and td_opt is None
        td_opt = Some(dname)
      end
    end
    u_dims = dims.unique
    for m_j in sm_j.list_at("measures") or []
      mname = (m_j.text_at("name") or "").trim
      continue if mname.empty?
      spec = SemanticMeasureSpec(
        name: mname,
        agg: normalize_agg_name(m_j.text_at("agg") or "sum"),
        expr: (m_j.text_at("expr") or mname).trim
      )
      sem_by_measure = sem_by_measure.set(mname, (sm_asset, spec, u_dims, td_opt))
    end
  end
  sem_by_measure
end

fn emit_dbt_metrics(
  parsed: Json,
  ids: DbtIdMaps,
  sem_by_measure: Map(Text, (Text, SemanticMeasureSpec, List(Text), Option(Text))),
  used_in: Set(Text)
) : (List(Text), Int, List(Text))
  var lines = []
  var count = 0
  var used = used_in
  var notes = []

  for mt_j in object_or_array_values(parsed.get("metrics") or Json.Null)
    raw_mk = (mt_j.text_at("name") or "").trim
    continue if raw_mk.empty?
    mkey = unique_ident(raw_mk, used)
    lbl = (mt_j.text_at("label") or raw_mk).trim
    desc = (mt_j.text_at("description") or "").trim
    m_type = (mt_j.text_at("type") or "").trim.ascii_lowercase
    m_ref = (mt_j.text_at("type_params.measure.name") or (mt_j.text_at("type_params.measure") or "")).trim
    tags = json_text_list_from(mt_j, "tags")
    meta_j = mt_j.get("meta") or Json.Null
    ptags = privacy_tags_from(tags, meta_j)
    own = (mt_j.text_at("meta.owner") or "").trim

    var asset_opt = None
    var measure_kind = "count"
    var col_opt = None
    var expr_opt = None
    var dims = []
    var td_opt = None

    if not m_ref.empty?
      case sem_by_measure.get(m_ref)
        Some((sa, spec, sdims, std)):
          asset_opt = Some(sa)
          dims = sdims
          td_opt = std
          if spec.agg == "count"
            measure_kind = "count"
          else if valid_ident?(spec.expr)
            measure_kind = spec.agg
            col_opt = Some(spec.expr)
          else
            measure_kind = "expr"
            agg_fn = if spec.agg == "count_distinct"
              "COUNT(DISTINCT #{spec.expr})"
            else
              "#{spec.agg.ascii_uppercase}(#{spec.expr})"
            end
            expr_opt = Some(agg_fn)
          end
        None: Unit
      end
    end

    if asset_opt is None and m_type == "ratio"
      num_ref = (mt_j.text_at("type_params.numerator.name") or "").trim
      if not num_ref.empty?
        case sem_by_measure.get(num_ref)
          Some((sa, nspec, sdims, std)):
            den_ref = (mt_j.text_at("type_params.denominator.name") or "").trim
            den_col = case sem_by_measure.get(den_ref)
              Some((_, dspec, _, _)): dspec.expr
              None: "1"
            end
            asset_opt = Some(sa)
            dims = sdims
            td_opt = std
            measure_kind = "expr"
            expr_opt = Some("100.0 * SUM(#{nspec.expr}) / NULLIF(SUM(#{den_col}), 0)")
          None: Unit
        end
      end
    end

    if asset_opt is None
      for dn in json_text_list_from(mt_j, "depends_on.nodes")
        case ids.key_by_nid.get(dn)
          Some(k):
            asset_opt = Some(k)
            break
          None: Unit
        end
      end
    end

    target_asset = case asset_opt
      Some(a): a
      None:
        notes = notes.append("Skipped dbt metric '#{raw_mk}': unable to resolve backing asset")
        continue
    end
    used = used.add(mkey)
    count += 1

    raw_fmt = (mt_j.text_at("meta.format") or "").trim.ascii_lowercase
    fmt = if ["percent", "currency", "decimal", "number"].contains?(raw_fmt)
      raw_fmt
    else if m_type == "ratio"
      "percent"
    else
      "decimal"
    end
    min_gs = case mt_j.int_at("meta.min_group_size")
      Some(n) if n >= 0: n
      Some(_) | None: if not ptags.empty?: 10 else: 0
    end

    lines = lines.append("[metric.#{mkey}]")
    lines = lines.append("asset = #{toml_str(target_asset)}")
    lines = lines.append("label = #{toml_str(lbl)}")
    if not desc.empty?
      lines = lines.append("description = #{toml_str(desc)}")
    end
    lines = lines.append("measure = #{toml_str(measure_kind)}")
    case col_opt
      Some(c): lines = lines.append("column = #{toml_str(c)}")
      None: Unit
    end
    case expr_opt
      Some(ex): lines = lines.append("expr = #{toml_str(ex)}")
      None: Unit
    end
    lines = lines.append("format = #{toml_str(fmt)}")
    if not dims.empty?
      lines = lines.append("dimensions = #{toml_str_list(dims)}")
    end
    case td_opt
      Some(td): lines = lines.append("time_dimension = #{toml_str(td)}")
      None: Unit
    end
    if not ptags.empty?
      lines = lines.append("privacy_tags = #{toml_str_list(ptags)}")
    end
    if min_gs > 0
      lines = lines.append("min_group_size = #{min_gs}")
    end
    lines = lines.append("certified = true")
    if not own.empty?
      lines = lines.append("owner = #{toml_str(own)}")
    end
    lines = lines.append("")
  end
  (lines, count, notes)
end

## Converts dbt `manifest.json` (`sources`, `models`/`snapshots`, schema `test`s -> `[contract.*]`,
## and `semantic_models`/`metrics` -> `[metric.*]`) into a rich `danaflow.toml`.
fn import_dbt_manifest_rich(manifest_json: Text, opts: ImportOptions) : Result(ImportReport, Text)
  parsed = try Json.parse(manifest_json).map_error(
    fn(e) "invalid dbt manifest.json: #{e}" end
  )
  nodes_map = case parsed.get("nodes") or Json.Null
    Json.Object(m): m
    Json.Null | Json.Boolean(_) | Json.Number(_) | Json.String(_) | Json.Array(_):
      return Error("dbt manifest.json missing 'nodes' object")
  end
  sources_map = case parsed.get("sources") or Json.Null
    Json.Object(m): m
    Json.Null | Json.Boolean(_) | Json.Number(_) | Json.String(_) | Json.Array(_): {}
  end

  eff_dialect = resolve_dbt_dialect(parsed, opts)
  raw_proj = case opts.project_name
    Some(pn) if not pn.trim.empty?: pn.trim
    Some(_) | None: (parsed.text_at("metadata.project_name") or "").trim
  end
  proj_name = if raw_proj.empty?: "imported-dbt-project" else: sanitize_key(raw_proj)
  db_name = if opts.db_name.trim.empty?
    if eff_dialect == "duckdb": "Lake" else: "Warehouse"
  else
    opts.db_name.trim
  end
  db_uri = default_db_uri_for(eff_dialect, opts)

  ids = build_dbt_id_maps(sources_map, nodes_map)
  var lines = [
    "# Migrated from dbt manifest.json by `danaflow import dbt`",
    "[project]",
    "name = #{toml_str(proj_name)}",
    "default_env = \"local\"",
    "max_parallel = 4",
    ""
  ]
  if opts.include_env_scaffold
    lines = lines.concat([
      "[env.local]",
      "db = { #{db_name} = #{toml_str(db_uri)} }",
      "virtual_env = \"prod\"",
      "auth = \"off\"",
      "",
      "[env.prod]",
      "db = { #{db_name} = #{toml_str(db_uri)} }",
      "virtual_env = \"prod\"",
      "auth = \"required\"",
      ""
    ])
  end

  (src_lines, sources_cnt, contracts_after_src) = emit_dbt_sources(sources_map, ids, db_name, {})
  (mod_lines, assets_cnt, contracts_after_mod, jinja_warnings) = emit_dbt_models(
    nodes_map,
    ids,
    eff_dialect,
    db_name,
    contracts_after_src
  )
  lines = lines.concat(src_lines).concat(mod_lines)

  var contracts_map = contracts_after_mod
  var notes = []
  for nid in nodes_map.keys.sort
    nj = nodes_map.get(nid) or Json.Null
    continue if (nj.text_at("resource_type") or "").trim != "test"
    (next_map, note_opt) = apply_one_dbt_test(nj, ids.key_by_nid, contracts_map)
    contracts_map = next_map
    case note_opt
      Some(nt): notes = notes.append(nt)
      None: Unit
    end
  end

  (ct_lines, contracts_cnt, used_after_ct) = emit_contract_blocks(contracts_map, ids.used_keys)
  sem_by_measure = index_dbt_measures(parsed, ids)
  (mt_lines, metrics_cnt, mt_notes) = emit_dbt_metrics(parsed, ids, sem_by_measure, used_after_ct)
  lines = lines.concat(ct_lines).concat(mt_lines)

  Ok(
    ImportReport(
      source_kind: "dbt",
      project_name: proj_name,
      dialect: eff_dialect,
      toml: lines.join("\n"),
      assets_imported: assets_cnt,
      sources_imported: sources_cnt,
      contracts_imported: contracts_cnt,
      metrics_imported: metrics_cnt,
      schedules_imported: 0,
      jinja_warnings: jinja_warnings,
      notes: notes.concat(mt_notes)
    )
  )
end

keel_tools = [
  "fetchkeel",
  "dapkeel",
  "datakeel",
  "loadkeel",
  "feakeel",
  "scorekeel",
  "driftkeel",
  "auditkeel",
  "evalkeel",
  "maskkeel",
  "sqlkeel"
]

## Minimal quote-aware shell command splitter preserving quoted arguments safely.
fn split_cli_tokens(raw_cmd: Text) : List(Text)
  var tokens = []
  var cur = []
  var in_single = false
  var in_double = false
  for ch in raw_cmd.trim.chars
    if ch == '\'' and not in_double
      in_single = not in_single
    else if ch == '"' and not in_single
      in_double = not in_double
    else if (ch == ' ' or ch == '\t') and not in_single and not in_double
      if not cur.empty?
        tokens = tokens.append(Text.from_chars(cur))
        cur = []
      end
    else
      cur = cur.append(ch)
    end
  end
  if not cur.empty?
    tokens = tokens.append(Text.from_chars(cur))
  end
  tokens
end

fn parse_env_section_lines(doc: Map(Text, Json), dialect: Text, opts: ImportOptions) : List(Text)
  env_tbl = Toml.obj_table(doc, "env")
  if env_tbl.empty?
    if not opts.include_env_scaffold
      return []
    end
    uri = default_db_uri_for(dialect, opts)
    dbn = if opts.db_name.trim.empty?: "Primary" else: opts.db_name.trim
    return [
      "[env.local]",
      "db = { #{dbn} = #{toml_str(uri)} }",
      "virtual_env = \"prod\"",
      "auth = \"off\"",
      ""
    ]
  end
  var lines = []
  for ek in env_tbl.keys.sort
    case env_tbl.get(ek)
      Some(Json.Object(etbl)):
        lines = lines.append("[env.#{sanitize_key(ek)}]")
        wrap = Toml.obj_str_list(etbl, "wrapper")
        if not wrap.empty?
          lines = lines.append("wrapper = #{toml_str_list(wrap)}")
        end
        db_m = Toml.obj_str_map(etbl, "db")
        if not db_m.empty?
          items = db_m.keys.sort.filter(valid_ident?).map(
            fn(k) "#{k} = #{toml_str(db_m.get(k) or "")}" end
          )
          if not items.empty?
            lines = lines.append("db = { #{items.join(", ")} }")
          end
        end
        vars_m = Toml.obj_str_map(etbl, "vars")
        if not vars_m.empty?
          items = vars_m.keys.sort.filter(valid_ident?).map(
            fn(k) "#{k} = #{toml_str(vars_m.get(k) or "")}" end
          )
          if not items.empty?
            lines = lines.append("vars = { #{items.join(", ")} }")
          end
        end
        case Toml.obj_str(etbl, "alert_webhook")
          Some(h) if not h.trim.empty?: lines = lines.append("alert_webhook = #{toml_str(h.trim)}")
          Some(_) | None: Unit
        end
        ve = (Toml.obj_str(etbl, "virtual_env") or "prod").trim
        au = (Toml.obj_str(etbl, "auth") or (if ek == "prod": "required" else: "off")).trim
        lines = lines.append("virtual_env = #{toml_str(ve)}")
        lines = lines.append("auth = #{toml_str(au)}")
        lines = lines.append("")
      Some(_) | None: Unit
    end
  end
  lines
end

fn collect_runkeel_steps(doc: Map(Text, Json)) : List((Text, Map(Text, Json)))
  var items = []
  for lst_key in ["steps", "step"]
    for tbl in Toml.obj_table_list(doc, lst_key)
      raw_k = (Toml.obj_str(tbl, "id") or (Toml.obj_str(tbl, "name") or "step_#{items.size + 1}")).trim
      items = items.append((raw_k, tbl))
    end
  end
  for map_key in ["step", "steps", "tasks"]
    tbl_map = Toml.obj_table(doc, map_key)
    for k in tbl_map.keys.sort
      case tbl_map.get(k)
        Some(Json.Object(st)): items = items.append((k, st))
        Some(_) | None: Unit
      end
    end
  end
  items
end

fn emit_runkeel_step(
  key: Text,
  tbl: Map(Text, Json),
  eff_dialect: Text,
  used_keys: Set(Text),
  key_by_raw: Map(Text, Text)
) : List(Text)
  grp = (Toml.obj_str(tbl, "group") or "imported").trim
  desc = (Toml.obj_str(tbl, "description") or "").trim
  own = (Toml.obj_str(tbl, "owner") or "").trim
  raw_deps = Toml.obj_str_list(tbl, "deps").concat(Toml.obj_str_list(tbl, "depends_on"))
  var deps = []
  for d in raw_deps
    low = d.trim.ascii_lowercase
    dk = key_by_raw.get(low) or sanitize_key(d)
    if used_keys.has?(dk) and dk != key
      deps = deps.append(dk)
    end
  end
  deps_u = deps.unique
  tags = Toml.obj_str_list(tbl, "tags").unique
  arts = Toml.obj_str_list(tbl, "artifacts").unique
  retries = Toml.obj_int(tbl, "retries") or 0
  backoff = Toml.obj_int(tbl, "retry_backoff_sec") or 10

  var lines = ["[asset.#{key}]", "group = #{toml_str(grp)}"]
  if not desc.empty?
    lines = lines.append("description = #{toml_str(desc)}")
  end
  if not own.empty?
    lines = lines.append("owner = #{toml_str(own)}")
  end

  dana_opt = Toml.obj_str(tbl, "dana")
  sql_opt = Toml.obj_str(tbl, "sql")
  keel_opt = case Toml.obj_str(tbl, "keel")
    Some(k) if not k.trim.empty?: Some(k)
    Some(_) | None: Toml.obj_str(tbl, "tool")
  end
  cmd_raw = (Toml.obj_str(tbl, "cmd") or (Toml.obj_str(tbl, "command") or "")).trim

  case dana_opt
    Some(dp) if not dp.trim.empty?:
      lines = lines.append("dana = #{toml_str(dp.trim)}")
      allow_exp = Toml.obj_str_list(tbl, "allow_export")
      if not allow_exp.empty?
        lines = lines.append("allow_export = #{toml_str_list(allow_exp)}")
      end
      lines = lines.append("checks = [{ name = \"dana_tests\", kind = \"dana_test\", blocking = true }]")
    Some(_) | None:
      case sql_opt
        Some(sp) if not sp.trim.empty?:
          sdial = (Toml.obj_str(tbl, "dialect") or eff_dialect).trim
          smat = (Toml.obj_str(tbl, "materialization") or "table").trim
          lines = lines.append("sql = #{toml_str(sp.trim)}")
          lines = lines.append("dialect = #{toml_str(sdial)}")
          lines = lines.append("materialization = #{toml_str(smat)}")
          lines = lines.append("target_table = #{toml_str((Toml.obj_str(tbl, "target_table") or key).trim)}")
          lines = lines.append("checks = [{ name = \"sqlkeel_check\", kind = \"sqlkeel\", blocking = true }]")
        Some(_) | None:
          case keel_opt
            Some(kt) if not kt.trim.empty?:
              kargs = Toml.obj_str_list(tbl, "args")
              lines = lines.append("keel = #{toml_str(kt.trim)}")
              if not kargs.empty?
                lines = lines.append("args = #{toml_str_list(kargs)}")
              end
            Some(_) | None:
              toks = split_cli_tokens(cmd_raw)
              head_bin = ((toks.first or "").split("/").last or "").trim.ascii_lowercase
              if keel_tools.contains?(head_bin) and not cmd_raw.contains?("|") and not cmd_raw.contains?("&&") and
                not cmd_raw.contains?(";")
                lines = lines.append("keel = #{toml_str(head_bin)}")
                rest_args = toks.drop(1)
                if not rest_args.empty?
                  lines = lines.append("args = #{toml_str_list(rest_args)}")
                end
              else if head_bin == "dana" and not cmd_raw.contains?("|") and not cmd_raw.contains?("&&")
                dana_file = toks.find(fn(t) t.ends_with?(".dana") end)
                case dana_file
                  Some(dfp):
                    lines = lines.append("dana = #{toml_str(dfp)}")
                    lines = lines.append("checks = [{ name = \"dana_tests\", kind = \"dana_test\", blocking = true }]")
                  None:
                    lines = lines.append("cmd = #{toml_str(if cmd_raw.empty?: "echo #{key}" else: cmd_raw)}")
                end
              else
                lines = lines.append("cmd = #{toml_str(if cmd_raw.empty?: "echo #{key}" else: cmd_raw)}")
              end
          end
      end
  end

  if not deps_u.empty?
    lines = lines.append("deps = #{toml_str_list(deps_u)}")
  end
  case Toml.obj_str(tbl, "schedule")
    Some(sc) if not sc.trim.empty?: lines = lines.append("schedule = #{toml_str(sc.trim)}")
    Some(_) | None: Unit
  end
  if retries > 0
    lines = lines.append("retries = #{retries}")
    lines = lines.append("retry_backoff_sec = #{backoff}")
  end
  case Toml.obj_int(tbl, "timeout_sec")
    Some(ts) if ts > 0: lines = lines.append("timeout_sec = #{ts}")
    Some(_) | None:
      case Toml.obj_str(tbl, "timeout")
        Some(tstr) if not tstr.trim.empty?: lines = lines.append("timeout = #{toml_str(tstr.trim)}")
        Some(_) | None: Unit
      end
  end
  case Toml.obj_int(tbl, "min_rows")
    Some(mr) if mr >= 0: lines = lines.append("min_rows = #{mr}")
    Some(_) | None: Unit
  end
  if not arts.empty?
    lines = lines.append("artifacts = #{toml_str_list(arts)}")
  end
  if not tags.empty?
    lines = lines.append("tags = #{toml_str_list(tags)}")
  end
  lines.append("")
end

fn emit_runkeel_schedules(
  doc: Map(Text, Json),
  used_keys: Set(Text),
  key_by_raw: Map(Text, Text)
) : (List(Text), Int, List(Text))
  var lines = []
  var sched_cnt = 0
  var notes = []
  for sched_sec in ["schedule", "schedules"]
    stbl = Toml.obj_table(doc, sched_sec)
    for sk in stbl.keys.sort
      case stbl.get(sk)
        Some(Json.Object(sv)):
          cron_s = (Toml.obj_str(sv, "cron") or "").trim
          continue if cron_s.empty?
          target_assets = Toml.obj_str_list(sv, "assets")
            .map(fn(a) key_by_raw.get(a.trim.ascii_lowercase) or sanitize_key(a) end)
            .filter(fn(a) used_keys.has?(a) end)
            .unique
          if not target_assets.empty?
            sched_cnt += 1
            lines = lines.concat([
              "[schedule.#{sanitize_key(sk)}]",
              "cron = #{toml_str(cron_s)}",
              "assets = #{toml_str_list(target_assets)}",
              ""
            ])
          else
            notes = notes.append("Skipped schedule '#{sk}': no matching imported assets")
          end
        Some(_) | None: Unit
      end
    end
  end
  (lines, sched_cnt, notes)
end

## Converts a `runkeel.toml` manifest (`[pipeline]`, `[env.*]`, `[[steps]]` / `[step.*]` / `[tasks.*]`,
## typed Keel/Dana/SQL commands, retries, timeouts, tags, and schedules) into `danaflow.toml`.
fn import_runkeel_toml_rich(src: Text, opts: ImportOptions) : Result(ImportReport, Text)
  doc = try Toml.parse(src).map_error(
    fn(e) "invalid runkeel.toml at line #{e.line}:#{e.col}: #{e.message}" end
  )
  pipe_tbl = Toml.obj_table(doc, "pipeline")
  proj_tbl = if pipe_tbl.empty?: Toml.obj_table(doc, "project") else: pipe_tbl

  raw_proj = case opts.project_name
    Some(pn) if not pn.trim.empty?: pn.trim
    Some(_) | None: (Toml.obj_str(proj_tbl, "name") or "imported-runkeel-project").trim
  end
  proj_name = if raw_proj.empty?: "imported-runkeel-project" else: sanitize_key(raw_proj)
  max_par = Toml.obj_int(proj_tbl, "max_parallel") or (Toml.obj_int(proj_tbl, "concurrency") or 4)
  safe_par = if max_par < 1: 1 else: max_par
  def_env = (Toml.obj_str(proj_tbl, "default_env") or "local").trim
  eff_dialect = if opts.dialect.trim.empty? or opts.dialect.trim == "auto"
    (Toml.obj_str(proj_tbl, "dialect") or "postgres").trim.ascii_lowercase
  else
    opts.dialect.trim.ascii_lowercase
  end

  var lines = [
    "# Migrated from runkeel.toml by `danaflow import runkeel`",
    "[project]",
    "name = #{toml_str(proj_name)}",
    "default_env = #{toml_str(def_env)}",
    "max_parallel = #{safe_par}"
  ]
  case Toml.obj_str(proj_tbl, "policy")
    Some(p) if not p.trim.empty?: lines = lines.append("policy = #{toml_str(p.trim)}")
    Some(_) | None: Unit
  end
  case Toml.obj_str(proj_tbl, "dana_bin")
    Some(dbin) if not dbin.trim.empty?: lines = lines.append("dana_bin = #{toml_str(dbin.trim)}")
    Some(_) | None: Unit
  end
  lines = lines.append("")
  lines = lines.concat(parse_env_section_lines(doc, eff_dialect, opts))

  raw_steps = collect_runkeel_steps(doc)
  var used_keys = Set.empty
  var key_by_raw = {}
  var keyed_steps = []
  for (rk, stbl) in raw_steps
    k = unique_ident(rk, used_keys)
    used_keys = used_keys.add(k)
    key_by_raw = key_by_raw.set(rk.trim.ascii_lowercase, k)
    keyed_steps = keyed_steps.append((k, stbl))
  end

  for (key, tbl) in keyed_steps
    lines = lines.concat(emit_runkeel_step(key, tbl, eff_dialect, used_keys, key_by_raw))
  end
  (sched_lines, sched_cnt, notes) = emit_runkeel_schedules(doc, used_keys, key_by_raw)
  lines = lines.concat(sched_lines)

  Ok(
    ImportReport(
      source_kind: "runkeel",
      project_name: proj_name,
      dialect: eff_dialect,
      toml: lines.join("\n"),
      assets_imported: keyed_steps.size,
      sources_imported: 0,
      contracts_imported: 0,
      metrics_imported: 0,
      schedules_imported: sched_cnt,
      jinja_warnings: [],
      notes: notes
    )
  )
end

## Generates a turnkey 1-Click Render Blueprint (`render.yaml`) with Managed Postgres,
## persistent MoDB disk, Fail-Closed Auth, optional S3/R2 lakehouse, and Copilot LLM vars.
fn render_blueprint_yaml(project_name: Text) : Text
  pname = if project_name.trim.empty?: "danaflow" else: sanitize_key(project_name)
  db_res = "#{pname}-warehouse"
  [
    "# Generated by DanaFlow (`danaflow init --render`) — 1-Click Production Render Blueprint",
    "databases:",
    "  - name: #{db_res}",
    "    plan: basic-256mb",
    "    databaseName: #{pname}",
    "    user: #{pname}",
    "",
    "services:",
    "  - type: web",
    "    name: #{pname}",
    "    runtime: docker",
    "    plan: standard",
    "    healthCheckPath: /health",
    "    disk:",
    "      name: #{pname}-modb",
    "      mountPath: /var/data",
    "      sizeGB: 10",
    "    envVars:",
    "      - key: PORT",
    "        value: \"8095\"",
    "      - key: DANAFLOW_BIND",
    "        value: \"0.0.0.0\"",
    "      - key: DANAFLOW_AUTH",
    "        value: \"required\"",
    "      - key: DANAFLOW_ENV",
    "        value: \"prod\"",
    "      - key: DANAFLOW_DB_PATH",
    "        value: .danaflow/danaflow.modb",
    "      - key: DANAFLOW_SESSIONS_DB_PATH",
    "        value: .danaflow/danaflow_sessions.modb",
    "      - key: DANAFLOW_MANIFEST",
    "        value: /var/data/project/danaflow.toml",
    "      - key: DATABASE_URL",
    "        fromDatabase:",
    "          name: #{db_res}",
    "          property: connectionString",
    "      - key: ARVO_SECRET_KEY",
    "        generateValue: true",
    "      - key: DANAFLOW_API_TOKEN",
    "        generateValue: true",
    "      - key: DANAFLOW_ADMIN_EMAIL",
    "        value: admin@danaflow.local",
    "      - key: DANAFLOW_ADMIN_PASSWORD",
    "        sync: false",
    "      - key: DANAFLOW_ALERT_WEBHOOK_URL",
    "        sync: false",
    "      - key: DANABOOK_URL",
    "        sync: false",
    "      - key: DANAFLOW_S3_ENDPOINT",
    "        sync: false",
    "      - key: DANAFLOW_S3_REGION",
    "        sync: false",
    "      - key: DANAFLOW_S3_ACCESS_KEY_ID",
    "        sync: false",
    "      - key: DANAFLOW_S3_SECRET_ACCESS_KEY",
    "        sync: false",
    "      - key: DANAFLOW_LLM_URL",
    "        sync: false",
    "      - key: DANAFLOW_LLM_API_KEY",
    "        sync: false",
    "      - key: DANAFLOW_LLM_MODEL",
    "        sync: false"
  ].join("\n")
end

test "Engine.Importer converts dbt manifest and runkeel.toml into valid contracts, metrics, and typed assets"
  dbt_json = """
  {
    "metadata": { "project_name": "academy_dbt", "adapter_type": "postgres" },
    "sources": {
      "source.academy_dbt.sis.raw_enrollments": {
        "source_name": "sis",
        "name": "raw_enrollments",
        "schema": "raw",
        "identifier": "enrollments",
        "description": "SIS enrollments source",
        "tags": ["ferpa"],
        "meta": { "owner": "data-eng" },
        "freshness": { "error_after": { "count": 12, "period": "hour" } },
        "columns": {
          "student_id": { "data_type": "varchar" },
          "gpa": { "data_type": "double precision" }
        }
      }
    },
    "nodes": {
      "model.academy_dbt.stg_enrollments": {
        "resource_type": "model",
        "name": "stg_enrollments",
        "original_file_path": "models/staging/stg_enrollments.sql",
        "description": "Cleaned student enrollments",
        "raw_code": "SELECT student_id, term, department, gpa FROM {{ source('sis', 'raw_enrollments') }}",
        "config": { "materialized": "incremental", "unique_key": "student_id", "contract": { "enforced": true } },
        "depends_on": { "nodes": ["source.academy_dbt.sis.raw_enrollments"] },
        "tags": ["ferpa"],
        "meta": { "owner": "ir-team", "consumers": ["board-bi"] },
        "columns": {
          "student_id": { "data_type": "text" },
          "term": { "data_type": "varchar" },
          "department": { "data_type": "varchar" },
          "gpa": { "data_type": "float8" }
        }
      },
      "snapshot.academy_dbt.dim_students": {
        "resource_type": "snapshot",
        "name": "dim_students",
        "original_file_path": "snapshots/dim_students.sql",
        "config": { "unique_key": "student_id", "updated_at": "updated_at" },
        "depends_on": { "nodes": ["model.academy_dbt.stg_enrollments"] }
      },
      "test.academy_dbt.not_null_stg_enrollments_student_id": {
        "resource_type": "test",
        "attached_node": "model.academy_dbt.stg_enrollments",
        "column_name": "student_id",
        "depends_on": { "nodes": ["model.academy_dbt.stg_enrollments"] },
        "test_metadata": { "name": "not_null", "kwargs": { "column_name": "student_id" } }
      },
      "test.academy_dbt.unique_combo_stg_enrollments": {
        "resource_type": "test",
        "attached_node": "model.academy_dbt.stg_enrollments",
        "depends_on": { "nodes": ["model.academy_dbt.stg_enrollments"] },
        "test_metadata": {
          "name": "dbt_utils.unique_combination_of_columns",
          "kwargs": { "combination_of_columns": ["student_id", "term"] }
        }
      },
      "test.academy_dbt.accepted_values_department": {
        "resource_type": "test",
        "attached_node": "model.academy_dbt.stg_enrollments",
        "column_name": "department",
        "depends_on": { "nodes": ["model.academy_dbt.stg_enrollments"] },
        "test_metadata": {
          "name": "accepted_values",
          "kwargs": { "column_name": "department", "values": ["CS", "Math", "Theology"] }
        }
      },
      "test.academy_dbt.accepted_range_gpa": {
        "resource_type": "test",
        "attached_node": "model.academy_dbt.stg_enrollments",
        "column_name": "gpa",
        "depends_on": { "nodes": ["model.academy_dbt.stg_enrollments"] },
        "test_metadata": {
          "name": "dbt_expectations.expect_column_values_to_be_between",
          "kwargs": { "column_name": "gpa", "min_value": 0.0, "max_value": 4.0 }
        }
      }
    },
    "semantic_models": [
      {
        "name": "enrollments_sem",
        "depends_on": { "nodes": ["model.academy_dbt.stg_enrollments"] },
        "dimensions": [
          { "name": "term", "type": "time" },
          { "name": "department", "type": "categorical" }
        ],
        "measures": [
          { "name": "mean_gpa", "agg": "average", "expr": "gpa" }
        ]
      }
    ],
    "metrics": [
      {
        "name": "avg_gpa",
        "label": "Average GPA",
        "description": "Mean GPA across enrollments",
        "type": "simple",
        "tags": ["ferpa"],
        "type_params": { "measure": { "name": "mean_gpa" } }
      }
    ]
  }
  """

  dbt_rep = case import_dbt_manifest_rich(dbt_json, default_import_options("auto"))
    Ok(r): r
    Error(_e): stop "dbt import failed"
  end
  assert dbt_rep.dialect == "postgres"
  assert dbt_rep.sources_imported == 1
  assert dbt_rep.assets_imported == 2
  assert dbt_rep.contracts_imported == 2
  assert dbt_rep.metrics_imported == 1
  assert dbt_rep.jinja_warnings.size == 1

  parsed_dbt = case Config.parse_manifest_text(
    dbt_rep.toml,
    Env.of({"DATABASE_URL": "postgresql://u:p@127.0.0.1:5432/academy"})
  )
    Ok(m): m
    Error(_ce): stop "parsed dbt failed"
  end
  assert parsed_dbt.sources.size == 1
  assert parsed_dbt.contracts.size == 2
  assert parsed_dbt.metrics.size == 1
  stg_ct = parsed_dbt.contracts.find(fn(c) c.asset == "stg_enrollments" end) or stop "stg contract"
  assert stg_ct.not_null == ["student_id"]
  assert stg_ct.unique_keys == [["student_id", "term"]]
  assert stg_ct.ranges.size == 1
  m_gpa = parsed_dbt.metrics.first or stop "avg_gpa"
  assert m_gpa.measure == "avg"
  assert m_gpa.column == Some("gpa")
  assert m_gpa.min_group_size == 10
  assert m_gpa.time_dimension == Some("term")

  rk_toml = """
  [pipeline]
  name = "wts_lake"
  max_parallel = 6

  [env.local]
  wrapper = ["fnox", "exec", "--"]
  db = { WtsLake = "duckdb://.danaflow/wts.duckdb" }
  virtual_env = "prod"
  auth = "off"

  [[steps]]
  id = "fetch_populi"
  cmd = "fetchkeel --source populi --out data/raw.jsonl"
  retries = 3
  timeout = "5m"
  tags = ["ingest"]

  [[steps]]
  id = "build_cohorts"
  dana = "dana/cohorts.dana"
  depends_on = ["fetch_populi"]
  tags = ["ferpa"]

  [[steps]]
  id = "mart_kpis"
  sql = "sql/mart_kpis.sql"
  dialect = "duckdb"
  materialization = "table"
  depends_on = ["build_cohorts"]

  [schedule.nightly]
  cron = "0 3 * * *"
  assets = ["mart_kpis"]
  """

  rk_rep = case import_runkeel_toml_rich(rk_toml, default_import_options("duckdb"))
    Ok(r): r
    Error(_e): stop "runkeel import failed"
  end
  assert rk_rep.assets_imported == 3
  assert rk_rep.schedules_imported == 1
  assert rk_rep.toml.contains?("keel = \"fetchkeel\"")
  assert rk_rep.toml.contains?("dana = \"dana/cohorts.dana\"")
  assert rk_rep.toml.contains?("sql = \"sql/mart_kpis.sql\"")

  parsed_rk = case Config.parse_manifest_text(rk_rep.toml, Env.of({}))
    Ok(m): m
    Error(_ce): stop "parsed rk failed"
  end
  assert parsed_rk.project.max_parallel == 6
  assert parsed_rk.assets.size == 3
  a_fp = parsed_rk.assets.find(fn(a) a.key == "fetch_populi" end) or stop "fetch_populi"
  assert a_fp.retries == 3
  assert a_fp.timeout_sec == 300
  assert Config.asset_kind_tag(a_fp.kind) == "keel"

  bp = render_blueprint_yaml("academy-flow")
  assert bp.contains?("fromDatabase:")
  assert bp.contains?("DANAFLOW_AUTH")
  assert bp.contains?("generateValue: true")
end
