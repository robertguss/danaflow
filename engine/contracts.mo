## Declarative Data Contracts, Freshness SLA Enforcement, Blast-Radius Triage, and ODCS v3 Export.
module Engine.Contracts
expose ContractViolation(..),
BlastRadiusSummary(..),
ContractEvalReport(..),
ContractSuiteReport(..),
ContractCatalogView(..),
compute_blast_radius,
build_contract_catalog,
render_odcs_yaml,
verify_contracts,
check_freshness_slas

use Command
use Engine.Alerts
use Engine.Dag
use Engine.Metrics
use Engine.Scrub
use Engine.Venv
use Http
use Json
use Manifest.Config{
  ContractDef,
  Manifest,
  active_env_profile,
  parse_manifest_text,
  resolve_wrapper
}
use Store.ControlPlane
use Store.Schema{ContractStatusRecord, DashboardCardRecord, db_path}

struct ContractViolation
  rule: Text
  target: Text
  severity: Text
  failed_rows: Int
  message: Text
end

struct BlastRadiusSummary
  asset_key: Text
  downstream_assets: List(Text)
  impacted_metrics: List(Text)
  impacted_dashboards: List(Text)
  impacted_consumers: List(Text)
  privacy_tags: List(Text)
  total_impacted_objects: Int
end

struct ContractEvalReport
  contract_key: Text
  asset_key: Text
  description: Text
  owner: Text
  consumers: List(Text)
  tags: List(Text)
  virtual_env: Text
  dialect: Text
  relation: Text
  severity: Text
  status: Text
  freshness_ok: Bool
  age_seconds: Option(Int)
  freshness_sla_sec: Option(Int)
  freshness_sla_raw: Option(Text)
  row_count: Option(Int)
  checks_passed: Int
  checks_failed: Int
  violations: List(ContractViolation)
  blast_radius: BlastRadiusSummary
  last_verified_at: Text
  last_run_id: Option(Text)
end

struct ContractSuiteReport
  project_name: Text
  virtual_env: Text
  total: Int
  passed: Int
  warned: Int
  stale: Int
  breached: Int
  exit_code: Int
  contracts: List(ContractEvalReport)
  ledger_verified: Bool
  ledger_tip_hash: Text
  ledger_entries: Int
end

struct ContractCatalogView
  key: Text
  asset: Text
  description: Text
  owner: Text
  consumers: List(Text)
  severity: Text
  freshness_sla: Option(Text)
  freshness_sla_sec: Option(Int)
  min_rows: Option(Int)
  max_rows: Option(Int)
  not_null: List(Text)
  unique_keys: List(List(Text))
  accepted_values_json: Text
  ranges_json: Text
  schema_json: Text
  tags: List(Text)
  state: Option(ContractStatusRecord)
  blast_radius: BlastRadiusSummary
end

fn sql_quote_lit(v: Text) : Text
  escaped = v.replace("'", "''")
  "'#{escaped}'"
end

fn elapsed_seconds(now: Time, earlier: Time) : Int
  raw_sec = (now - earlier).in_milliseconds / 1000
  if raw_sec < 0: 0 else: raw_sec
end

fn yaml_quote(s: Text) : Text
  e1 = s.replace("\\", "\\\\").replace("\"", "\\\"").replace("\n", "\\n")
  "\"#{e1}\""
end

fn json_int_flex(row: Json, col: Text) : Option(Int)
  case row.int_at(col)
    Some(n): Some(n)
    None:
      case row.text_at(col)
        Some(t): t.trim.to_int
        None: None
      end
  end
end

fn sql_type_compatible?(expected: Text, actual_raw: Text) : Bool
  exp = expected.trim.ascii_lowercase
  act = actual_raw.trim.ascii_lowercase
  return true if act.empty?
  if exp == "int"
    [
      "int",
      "integer",
      "bigint",
      "smallint",
      "tinyint",
      "hugeint",
      "ubigint",
      "uinteger",
      "usmallint",
      "utinyint",
      "int1",
      "int2",
      "int4",
      "int8",
      "int128"
    ].contains?(act)
  else if exp == "float"
    [
      "real",
      "float",
      "float4",
      "float8",
      "double",
      "double precision",
      "numeric",
      "decimal",
      "hugeint",
      "bigint",
      "int",
      "integer",
      "smallint"
    ].contains?(act) or act.starts_with?("decimal") or act.starts_with?("numeric")
  else if exp == "bool"
    ["bool", "boolean", "int", "integer", "tinyint", "bit"].contains?(act)
  else if exp == "text"
    [
      "text",
      "varchar",
      "string",
      "character varying",
      "char",
      "character",
      "clob",
      "citext",
      "name",
      "uuid",
      "date",
      "timestamp",
      "timestamptz",
      "timestamp with time zone"
    ].contains?(act) or
      act.starts_with?("varchar") or
      act.starts_with?("char") or
      act.starts_with?("timestamp")
  else if exp == "json"
    ["json", "jsonb", "text", "varchar", "string"].contains?(act)
  else
    true
  end
end

## Traverses downstream asset dependencies to calculate full data contract blast radius:
## downstream assets, governed metrics, saved dashboard cards, consumers, and privacy tags.
fn compute_blast_radius(
  m: Manifest,
  asset_key: Text,
  dashboards: List(DashboardCardRecord)
) : BlastRadiusSummary
  var children = {}
  for a in m.assets
    for dep in a.deps.unique
      children = children.set(dep, (children.get(dep) or []).append(a.key))
    end
  end

  var visited = Set.empty.add(asset_key)
  var queue = children.get(asset_key) or []
  var downstream = []
  while not queue.empty?
    cur = queue.first or ""
    queue = queue.drop(1)
    if not visited.has?(cur)
      visited = visited.add(cur)
      downstream = downstream.append(cur)
      queue = queue.concat(children.get(cur) or [])
    end
  end
  downstream_sorted = downstream.sort

  impacted_metrics = m.metrics.filter(fn(mt) visited.has?(mt.asset) end).map(
    fn(mt) mt.key end
  ).unique.sort
  mset = impacted_metrics.to_set
  impacted_dashboards = dashboards.filter(fn(d) mset.has?(d.metric_key) end).map(
    fn(d) "#{d.title} (#{d.metric_key})" end
  ).unique.sort

  var consumers = []
  var ptags = []
  for a in m.assets
    if visited.has?(a.key)
      ptags = ptags.concat(a.tags)
    end
  end
  for mt in m.metrics
    if visited.has?(mt.asset)
      ptags = ptags.concat(mt.privacy_tags)
    end
  end
  for ct in m.contracts
    if visited.has?(ct.asset)
      consumers = consumers.concat(ct.consumers)
      ptags = ptags.concat(ct.tags)
    end
  end

  u_consumers = consumers.unique.sort
  u_tags = ptags.unique.sort
  total_objs = downstream_sorted.size + impacted_metrics.size + impacted_dashboards.size
  BlastRadiusSummary(
    asset_key: asset_key,
    downstream_assets: downstream_sorted,
    impacted_metrics: impacted_metrics,
    impacted_dashboards: impacted_dashboards,
    impacted_consumers: u_consumers,
    privacy_tags: u_tags,
    total_impacted_objects: total_objs
  )
end

## Builds the enriched catalog view of declared `[contract.*]` definitions with latest
## persisted MoDB status and live computed downstream blast radius (`ReadFiles`-only).
fn build_contract_catalog(rf: ReadFiles, dbp: Text, m: Manifest) : List(ContractCatalogView)
  dashboards = if rf.exists?(dbp)
    case ControlPlane.list_dashboards(rf, dbp)
      Ok(ds): ds
      Error(_): []
    end
  else
    []
  end
  states = if rf.exists?(dbp)
    case ControlPlane.list_contract_statuses(rf, dbp)
      Ok(xs): xs
      Error(_): []
    end
  else
    []
  end
  by_k = states.map(fn(s) (s.contract_key, s) end).to_map

  m.contracts.map(
    fn(c)
      var acc_obj = {}
      for (col, vals) in c.accepted_values.entries
        acc_obj = acc_obj.set(col, vals.to_json)
      end
      var rng_obj = {}
      for r in c.ranges
        rng_obj = rng_obj.set(r.column, Json.String(r.raw))
      end
      var sch_obj = {}
      for (col, ty) in c.schema.entries
        sch_obj = sch_obj.set(col, Json.String(ty))
      end
      ContractCatalogView(
        key: c.key,
        asset: c.asset,
        description: c.description,
        owner: c.owner,
        consumers: c.consumers,
        severity: c.severity,
        freshness_sla: c.freshness_sla_raw,
        freshness_sla_sec: c.freshness_sla_sec,
        min_rows: c.min_rows,
        max_rows: c.max_rows,
        not_null: c.not_null,
        unique_keys: c.unique_keys,
        accepted_values_json: Json.Object(acc_obj).to_text,
        ranges_json: Json.Object(rng_obj).to_text,
        schema_json: Json.Object(sch_obj).to_text,
        tags: c.tags,
        state: by_k.get(c.key),
        blast_radius: compute_blast_radius(m, c.asset, dashboards)
      )
    end
  )
end

fn matching_contracts(
  m: Manifest,
  filter_asset: Option(Text),
  filter_contract: Option(Text)
) : List(ContractDef)
  fa = case filter_asset
    Some(s): s.trim
    None: ""
  end
  fc = case filter_contract
    Some(s): s.trim
    None: ""
  end
  m.contracts.filter(
    fn(c)
      ok_a = fa.empty? or c.asset == fa
      ok_c = fc.empty? or c.key == fc
      ok_a and ok_c
    end
  )
end

## Exports matching `[contract.*]` definitions as Open Data Contract Standard (ODCS v3.0.0) YAML.
fn render_odcs_yaml(
  m: Manifest,
  filter_asset: Option(Text),
  filter_contract: Option(Text)
) : Text
  selected = matching_contracts(m, filter_asset, filter_contract)
  return "# No matching contracts declared in danaflow.toml\ncontracts: []\n" if selected.empty?

  var docs = []
  for c in selected
    var lines = [
      "apiVersion: v3.0.0",
      "kind: DataContract",
      "id: #{yaml_quote(c.key)}",
      "name: #{yaml_quote(c.key)}",
      "dataset: #{yaml_quote(c.asset)}",
      "status: active",
      "severity: #{yaml_quote(c.severity)}",
      "owner: #{yaml_quote(c.owner)}"
    ]
    if not c.description.empty?
      lines = lines.append("description: #{yaml_quote(c.description)}")
    end
    if not c.consumers.empty?
      lines = lines.append("consumers:")
      for cons in c.consumers
        lines = lines.append("  - #{yaml_quote(cons)}")
      end
    end
    if not c.tags.empty?
      lines = lines.append("tags:")
      for tg in c.tags
        lines = lines.append("  - #{yaml_quote(tg)}")
      end
    end

    lines = lines.append("schema:")
    lines = lines.append("  - name: #{yaml_quote(c.asset)}")
    lines = lines.append("    physicalType: table")
    if not c.schema.empty?
      lines = lines.append("    properties:")
      sch_keys = c.schema.keys.sort
      nn_set = c.not_null.to_set
      for col in sch_keys
        ty = c.schema.get(col) or "text"
        req_lbl = if nn_set.has?(col): "true" else: "false"
        lines = lines.append("      - name: #{yaml_quote(col)}")
        lines = lines.append("        logicalType: #{yaml_quote(ty)}")
        lines = lines.append("        required: #{req_lbl}")
      end
    end

    has_quality = (c.min_rows is Some(_)) or (c.max_rows is Some(_)) or (not c.not_null.empty?) or (
      not c.unique_keys.empty?
    ) or (not c.accepted_values.empty?) or (not c.ranges.empty?)
    if has_quality
      lines = lines.append("quality:")
      case c.min_rows
        Some(mr):
          lines = lines.append("  - type: rowCount")
          lines = lines.append("    mustBeGreaterOrEqualTo: #{mr}")
        None: Unit
      end
      case c.max_rows
        Some(mx):
          lines = lines.append("  - type: rowCount")
          lines = lines.append("    mustBeLessOrEqualTo: #{mx}")
        None: Unit
      end
      for col in c.not_null
        lines = lines.append("  - type: notNull")
        lines = lines.append("    column: #{yaml_quote(col)}")
      end
      for ucols in c.unique_keys
        lines = lines.append("  - type: unique")
        lines = lines.append("    columns: [#{ucols.map(yaml_quote).join(", ")}]")
      end
      for col in c.accepted_values.keys.sort
        vals = c.accepted_values.get(col) or []
        lines = lines.append("  - type: acceptedValues")
        lines = lines.append("    column: #{yaml_quote(col)}")
        lines = lines.append("    values: [#{vals.map(yaml_quote).join(", ")}]")
      end
      for rng in c.ranges
        lines = lines.append("  - type: range")
        lines = lines.append("    column: #{yaml_quote(rng.column)}")
        lines = lines.append("    spec: #{yaml_quote(rng.raw)}")
      end
    end

    case c.freshness_sla_sec
      Some(sec):
        lines = lines.append("slaProperties:")
        lines = lines.append("  - property: latency")
        lines = lines.append("    value: #{sec}")
        lines = lines.append("    unit: seconds")
        case c.freshness_sla_raw
          Some(raw_sla): lines = lines.append("    declared: #{yaml_quote(raw_sla)}")
          None: Unit
        end
      None: Unit
    end
    docs = docs.append(lines.join("\n"))
  end
  "#{docs.join("\n---\n")}\n"
end

fn split_pg_relation(relation: Text) : (Text, Text)
  parts = relation.trim.split(".")
  if parts.size >= 2
    (parts.get(0) or "public", parts.get(1) or relation)
  else
    ("public", relation.trim)
  end
end

fn inspect_relation_columns(
  cmd: Command,
  net: Network,
  env: Env,
  wrapper: List(Text),
  uri: Text,
  dialect: Text,
  relation: Text
) : Result(Map(Text, Text), Text)
  if dialect == "duckdb"
    sql_q = "SELECT column_name AS name, column_type AS type FROM (DESCRIBE #{relation});"
    rows = case Metrics.run_sql_json_rows(cmd, net, env, wrapper, uri, sql_q)
      Ok(rs): rs
      Error(msg):
        low = msg.ascii_lowercase
        if low.contains?("does not exist") or low.contains?("catalog error")
          return Ok({})
        end
        return Error(msg)
    end
    var cols = {}
    for r in rows
      cname = (r.text_at("name") or "").trim
      cty = (r.text_at("type") or "").trim
      if not cname.empty?
        cols = cols.set(cname, cty)
      end
    end
    return Ok(cols)
  end

  sql_q = if dialect == "postgres"
    (sch, tbl) = split_pg_relation(relation)
    "SELECT column_name AS name, data_type AS type FROM information_schema.columns WHERE table_schema = #{sql_quote_lit(sch)} AND table_name = #{sql_quote_lit(tbl)} ORDER BY ordinal_position;"
  else
    "PRAGMA table_info(#{relation});"
  end
  rows = try Metrics.run_sql_json_rows(cmd, net, env, wrapper, uri, sql_q)
  var cols = {}
  for r in rows
    cname = (r.text_at("name") or "").trim
    cty = (r.text_at("type") or "").trim
    if not cname.empty?
      cols = cols.set(cname, cty)
    end
  end
  Ok(cols)
end

fn query_single_int(
  cmd: Command,
  net: Network,
  env: Env,
  wrapper: List(Text),
  uri: Text,
  sql_q: Text,
  col: Text
) : Result(Int, Text)
  rows = try Metrics.run_sql_json_rows(cmd, net, env, wrapper, uri, sql_q)
  case rows.first
    Some(r):
      case json_int_flex(r, col)
        Some(n): Ok(n)
        None: Error("missing integer column '#{col}'")
      end
    None: Ok(0)
  end
end

fn read_asset_last_ts(rf: ReadFiles, dbp: Text, asset_key: Text) : (Option(Text), Option(Text))
  return (None, None) if not rf.exists?(dbp)
  case ControlPlane.get_asset(rf, dbp, asset_key)
    Ok(Some(ar)):
      case ar.last_materialized_at
        Some(ts) if not ts.trim.empty?: (Some(ts), ar.last_run_id)
        Some(_) | None:
          case ControlPlane.get_source_state(rf, dbp, asset_key)
            Ok(Some(sr)): (sr.last_synced_at, ar.last_run_id)
            Ok(None) | Error(_): (None, ar.last_run_id)
          end
      end
    Ok(None) | Error(_): (None, None)
  end
end

fn evaluate_one_contract(
  files: Files,
  cmd: Command,
  net: Network,
  clock: Clock,
  env: Env,
  m: Manifest,
  c: ContractDef,
  env_name: Text,
  target_venv: Text,
  wrapper: List(Text),
  dashboards: List(DashboardCardRecord),
  secrets: List(Text),
  check_freshness?: Bool,
  persist?: Bool,
  notify?: Bool,
  principal: Text
) : ContractEvalReport
  dbp = db_path(env)
  now_txt = clock.now.to_text
  blast = compute_blast_radius(m, c.asset, dashboards)
  asset_def_opt = m.assets.find(fn(a) a.key == c.asset end)

  (uri, dialect, tbl) = case asset_def_opt
    Some(ad):
      (u, d) = Metrics.resolve_asset_db(m, ad, env_name)
      (u, d, ad.target_table or ad.key)
    None:
      ("sqlite://.danaflow/warehouse.sqlite", "sqlite", c.asset)
  end
  relation = Venv.env_view_name(target_venv, tbl, dialect)

  var passed_cnt = 0
  var violations = []
  var row_count_opt = None
  var freshness_ok = true
  var age_sec_opt = None

  (ts_opt, last_rid_opt) = read_asset_last_ts(files.read_only, dbp, c.asset)
  case ts_opt
    Some(ts_raw):
      case Time.parse(ts_raw)
        Some(parsed_t): age_sec_opt = Some(elapsed_seconds(clock.now, parsed_t))
        None: Unit
      end
    None: Unit
  end

  if check_freshness?
    case c.freshness_sla_sec
      Some(sla_sec):
        case age_sec_opt
          Some(age):
            if age <= sla_sec
              passed_cnt += 1
            else
              freshness_ok = false
              violations = violations.append(
                ContractViolation(
                  rule: "freshness_sla",
                  target: c.asset,
                  severity: c.severity,
                  failed_rows: 1,
                  message: "Asset '#{c.asset}' age #{age}s exceeds SLA #{sla_sec}s (#{c.freshness_sla_raw or "#{sla_sec}s"})"
                )
              )
            end
          None:
            freshness_ok = false
            violations = violations.append(
              ContractViolation(
                rule: "freshness_sla",
                target: c.asset,
                severity: c.severity,
                failed_rows: 1,
                message: "Asset '#{c.asset}' has no recorded materialization within SLA #{sla_sec}s (#{c.freshness_sla_raw or "#{sla_sec}s"})"
              )
            )
        end
      None: Unit
    end
  end

  # 1. Inspect relation existence + schema columns
  cols_res = inspect_relation_columns(cmd, net, env, wrapper, uri, dialect, relation)
  case cols_res
    Error(ce):
      violations = violations.append(
        ContractViolation(
          rule: "relation_error",
          target: relation,
          severity: c.severity,
          failed_rows: 0,
          message: Scrub.redact_secrets("failed inspecting #{relation}: #{ce}", secrets)
        )
      )
    Ok(col_types) if col_types.empty?:
      violations = violations.append(
        ContractViolation(
          rule: "relation_missing",
          target: relation,
          severity: c.severity,
          failed_rows: 0,
          message: "Target relation '#{relation}' does not exist or has no columns in venv '#{target_venv}'"
        )
      )
    Ok(col_types):
      # Schema assertions
      for col in c.schema.keys.sort
        exp_ty = c.schema.get(col) or "text"
        case col_types.get(col)
          None:
            violations = violations.append(
              ContractViolation(
                rule: "schema",
                target: col,
                severity: c.severity,
                failed_rows: 0,
                message: "Required column '#{col}' (#{exp_ty}) is missing from #{relation}"
              )
            )
          Some(act_ty):
            var ty_ok = sql_type_compatible?(exp_ty, act_ty)
            if not ty_ok and dialect == "sqlite" and ["blob", "num"].contains?(act_ty.trim.ascii_lowercase)
              q_ty = "SELECT DISTINCT typeof(#{col}) AS t FROM #{relation} WHERE #{col} IS NOT NULL LIMIT 5;"
              case Metrics.run_sql_json_rows(cmd, net, env, wrapper, uri, q_ty)
                Ok(trows) if not trows.empty?:
                  ty_ok = trows.all?(
                    fn(tr) sql_type_compatible?(exp_ty, tr.text_at("t") or "") end
                  )
                Ok(_): ty_ok = true
                Error(_): Unit
              end
            end
            if ty_ok
              passed_cnt += 1
            else
              violations = violations.append(
                ContractViolation(
                  rule: "schema",
                  target: col,
                  severity: c.severity,
                  failed_rows: 0,
                  message: "Column '#{col}' has type '#{act_ty}', expected '#{exp_ty}'"
                )
              )
            end
        end
      end

      # 2. Row count & min/max_rows
      case query_single_int(cmd, net, env, wrapper, uri, "SELECT COUNT(*) AS cnt FROM #{relation};", "cnt")
        Error(re):
          violations = violations.append(
            ContractViolation(
              rule: "row_count",
              target: relation,
              severity: c.severity,
              failed_rows: 0,
              message: Scrub.redact_secrets(re, secrets)
            )
          )
        Ok(rc):
          row_count_opt = Some(rc)
          case c.min_rows
            Some(mn):
              if rc >= mn
                passed_cnt += 1
              else
                violations = violations.append(
                  ContractViolation(
                    rule: "min_rows",
                    target: relation,
                    severity: c.severity,
                    failed_rows: mn - rc,
                    message: "Row count #{rc} is below contract min_rows=#{mn}"
                  )
                )
              end
            None: Unit
          end
          case c.max_rows
            Some(mx):
              if rc <= mx
                passed_cnt += 1
              else
                violations = violations.append(
                  ContractViolation(
                    rule: "max_rows",
                    target: relation,
                    severity: c.severity,
                    failed_rows: rc - mx,
                    message: "Row count #{rc} exceeds contract max_rows=#{mx}"
                  )
                )
              end
            None: Unit
          end
      end

      # 3. not_null rules
      for col in c.not_null
        if not col_types.has?(col)
          violations = violations.append(
            ContractViolation(
              rule: "not_null",
              target: col,
              severity: c.severity,
              failed_rows: 0,
              message: "Column '#{col}' missing for not_null check on #{relation}"
            )
          )
        else
          q_nn = "SELECT COUNT(*) AS cnt FROM #{relation} WHERE #{col} IS NULL;"
          case query_single_int(cmd, net, env, wrapper, uri, q_nn, "cnt")
            Ok(bad_n) if bad_n == 0: passed_cnt += 1
            Ok(bad_n):
              violations = violations.append(
                ContractViolation(
                  rule: "not_null",
                  target: col,
                  severity: c.severity,
                  failed_rows: bad_n,
                  message: "Column '#{col}' has #{bad_n} NULL row(s)"
                )
              )
            Error(qe):
              violations = violations.append(
                ContractViolation(
                  rule: "not_null",
                  target: col,
                  severity: c.severity,
                  failed_rows: 0,
                  message: Scrub.redact_secrets(qe, secrets)
                )
              )
          end
        end
      end

      # 4. unique rules (supports composite keys)
      for ucols in c.unique_keys
        lbl = ucols.join(",")
        missing_u = ucols.filter(fn(col) not col_types.has?(col) end)
        if not missing_u.empty?
          violations = violations.append(
            ContractViolation(
              rule: "unique",
              target: lbl,
              severity: c.severity,
              failed_rows: 0,
              message: "Unique key column(s) [#{missing_u.join(", ")}] missing from #{relation}"
            )
          )
        else
          csv = ucols.join(", ")
          q_dup = "SELECT COALESCE(SUM(c - 1), 0) AS dup_rows FROM (SELECT #{csv}, COUNT(*) AS c FROM #{relation} GROUP BY #{csv} HAVING COUNT(*) > 1) AS _df_dups;"
          case query_single_int(cmd, net, env, wrapper, uri, q_dup, "dup_rows")
            Ok(dups) if dups == 0: passed_cnt += 1
            Ok(dups):
              violations = violations.append(
                ContractViolation(
                  rule: "unique",
                  target: lbl,
                  severity: c.severity,
                  failed_rows: dups,
                  message: "Unique key (#{lbl}) has #{dups} duplicate row(s)"
                )
              )
            Error(qe):
              violations = violations.append(
                ContractViolation(
                  rule: "unique",
                  target: lbl,
                  severity: c.severity,
                  failed_rows: 0,
                  message: Scrub.redact_secrets(qe, secrets)
                )
              )
          end
        end
      end

      # 5. accepted_values rules
      for col in c.accepted_values.keys.sort
        allowed = c.accepted_values.get(col) or []
        if not col_types.has?(col)
          violations = violations.append(
            ContractViolation(
              rule: "accepted_values",
              target: col,
              severity: c.severity,
              failed_rows: 0,
              message: "Column '#{col}' missing for accepted_values check on #{relation}"
            )
          )
        else
          lits = allowed.map(sql_quote_lit).join(", ")
          q_av = "SELECT COUNT(*) AS cnt FROM #{relation} WHERE #{col} IS NOT NULL AND CAST(#{col} AS TEXT) NOT IN (#{lits});"
          case query_single_int(cmd, net, env, wrapper, uri, q_av, "cnt")
            Ok(bad_n) if bad_n == 0: passed_cnt += 1
            Ok(bad_n):
              violations = violations.append(
                ContractViolation(
                  rule: "accepted_values",
                  target: col,
                  severity: c.severity,
                  failed_rows: bad_n,
                  message: "Column '#{col}' has #{bad_n} row(s) outside [#{allowed.join(", ")}]"
                )
              )
            Error(qe):
              violations = violations.append(
                ContractViolation(
                  rule: "accepted_values",
                  target: col,
                  severity: c.severity,
                  failed_rows: 0,
                  message: Scrub.redact_secrets(qe, secrets)
                )
              )
          end
        end
      end

      # 6. range rules
      for rng in c.ranges
        col = rng.column
        if not col_types.has?(col)
          violations = violations.append(
            ContractViolation(
              rule: "range",
              target: col,
              severity: c.severity,
              failed_rows: 0,
              message: "Column '#{col}' missing for range (#{rng.raw}) check on #{relation}"
            )
          )
        else
          cast_expr = if dialect == "postgres" or dialect == "duckdb"
            "CAST(#{col} AS DOUBLE PRECISION)"
          else
            "CAST(#{col} AS REAL)"
          end
          var conds = []
          if dialect == "sqlite"
            conds = conds.append("typeof(#{col}) NOT IN ('integer', 'real')")
          end
          case rng.min_val
            Some(lo): conds = conds.append("#{cast_expr} < #{lo}")
            None: Unit
          end
          case rng.max_val
            Some(hi): conds = conds.append("#{cast_expr} > #{hi}")
            None: Unit
          end
          pred = conds.join(" OR ")
          q_rng = "SELECT COUNT(*) AS cnt FROM #{relation} WHERE #{col} IS NOT NULL AND (#{pred});"
          case query_single_int(cmd, net, env, wrapper, uri, q_rng, "cnt")
            Ok(bad_n) if bad_n == 0: passed_cnt += 1
            Ok(bad_n):
              violations = violations.append(
                ContractViolation(
                  rule: "range",
                  target: col,
                  severity: c.severity,
                  failed_rows: bad_n,
                  message: "Column '#{col}' has #{bad_n} row(s) outside range #{rng.raw}"
                )
              )
            Error(qe):
              violations = violations.append(
                ContractViolation(
                  rule: "range",
                  target: col,
                  severity: c.severity,
                  failed_rows: 0,
                  message: Scrub.redact_secrets(qe, secrets)
                )
              )
          end
        end
      end
  end

  status = if violations.empty?
    "pass"
  else if c.severity == "warn"
    "warn"
  else if violations.all?(fn(v) v.rule == "freshness_sla" end)
    "stale"
  else
    "breached"
  end

  rep = ContractEvalReport(
    contract_key: c.key,
    asset_key: c.asset,
    description: c.description,
    owner: c.owner,
    consumers: c.consumers,
    tags: c.tags,
    virtual_env: target_venv,
    dialect: dialect,
    relation: relation,
    severity: c.severity,
    status: status,
    freshness_ok: freshness_ok,
    age_seconds: age_sec_opt,
    freshness_sla_sec: c.freshness_sla_sec,
    freshness_sla_raw: c.freshness_sla_raw,
    row_count: row_count_opt,
    checks_passed: passed_cnt,
    checks_failed: violations.size,
    violations: violations,
    blast_radius: blast,
    last_verified_at: now_txt,
    last_run_id: last_rid_opt
  )

  if persist?
    rec = ContractStatusRecord(
      contract_key: c.key,
      asset_key: c.asset,
      virtual_env: target_venv,
      status: status,
      severity: c.severity,
      freshness_ok: freshness_ok,
      age_seconds: age_sec_opt,
      freshness_sla_sec: c.freshness_sla_sec,
      row_count: row_count_opt,
      checks_passed: passed_cnt,
      checks_failed: violations.size,
      violations_json: violations.to_json.to_text,
      blast_radius_json: blast.to_json.to_text,
      last_verified_at: now_txt,
      last_run_id: last_rid_opt,
      verified_by: principal
    )
    _up = ControlPlane.upsert_contract_status(files, dbp, clock, rec, principal)
  end

  if notify? and (status == "breached" or status == "stale")
    prof = active_env_profile(m, env_name)
    msgs = violations.map(fn(v) v.message end).take(3).join("; ")
    summary = "Data contract '#{c.key}' (#{status}) — #{msgs} | Blast radius: #{blast.total_impacted_objects} downstream objects, consumers=[#{blast.impacted_consumers.join(", ")}]"
    _alt = Alerts.dispatch_failure_alert(
      files,
      dbp,
      net,
      clock,
      prof.alert_webhook,
      m.project.name,
      last_rid_opt or "contract_verify",
      c.asset,
      if status == "stale": "SLA_STALE" else: "CONTRACT_BREACH",
      summary,
      secrets
    )
  end

  rep
end

## Evaluates matching `[contract.*]` definitions against a Virtual Environment (`prod`, `pr_*`).
fn verify_contracts(
  files: Files,
  cmd: Command,
  net: Network,
  clock: Clock,
  env: Env,
  m: Manifest,
  filter_asset: Option(Text),
  filter_contract: Option(Text),
  virtual_env_opt: Option(Text),
  check_freshness?: Bool,
  persist?: Bool,
  notify?: Bool,
  strict?: Bool,
  principal: Text
) : Result(ContractSuiteReport, Text)
  selected = matching_contracts(m, filter_asset, filter_contract)
  env_name = case env.get("DANAFLOW_ENV")
    Some(v) if not v.trim.empty?: v.trim
    Some(_) | None: m.project.default_env
  end
  prof = active_env_profile(m, env_name)
  target_venv = case virtual_env_opt
    Some(ve) if not ve.trim.empty?: ve.trim
    Some(_) | None: prof.virtual_env
  end
  wrapper = resolve_wrapper(m, env_name)
  secrets = Scrub.collect_env_secrets(env, m.discovered_secret_vars)
  dbp = db_path(env)
  dashboards = if files.read_only.exists?(dbp)
    case ControlPlane.list_dashboards(files.read_only, dbp)
      Ok(ds): ds
      Error(_): []
    end
  else
    []
  end

  var reports = []
  var passed = 0
  var warned = 0
  var stale = 0
  var breached = 0
  for c in selected
    rep = evaluate_one_contract(
      files,
      cmd,
      net,
      clock,
      env,
      m,
      c,
      env_name,
      target_venv,
      wrapper,
      dashboards,
      secrets,
      check_freshness?,
      persist?,
      notify?,
      principal
    )
    if rep.status == "pass"
      passed += 1
    else if rep.status == "warn"
      warned += 1
    else if rep.status == "stale"
      stale += 1
    else
      breached += 1
    end
    reports = reports.append(rep)
  end

  exit_code = if breached > 0 or stale > 0 or (strict? and warned > 0)
    1
  else
    0
  end

  (ver, tip, cnt) = if files.read_only.exists?(dbp)
    case ControlPlane.verify_ledger(files.read_only, dbp)
      Ok(r): (true, r.audit.last_hash, r.audit.entry_count)
      Error(_): (false, "", 0)
    end
  else
    (false, "", 0)
  end

  Ok(
    ContractSuiteReport(
      project_name: m.project.name,
      virtual_env: target_venv,
      total: reports.size,
      passed: passed,
      warned: warned,
      stale: stale,
      breached: breached,
      exit_code: exit_code,
      contracts: reports,
      ledger_verified: ver,
      ledger_tip_hash: tip,
      ledger_entries: cnt
    )
  )
end

## Lightweight periodic Freshness SLA sweep called by the background scheduler tick.
## Only persists and alerts when an SLA transitions from healthy/unseen to stale.
fn check_freshness_slas(
  files: Files,
  _cmd: Command,
  net: Network,
  clock: Clock,
  env: Env,
  m: Manifest
) : Result(List(ContractEvalReport), Text)
  dbp = db_path(env)
  return Ok([]) if not files.read_only.exists?(dbp)
  env_name = case env.get("DANAFLOW_ENV")
    Some(v) if not v.trim.empty?: v.trim
    Some(_) | None: m.project.default_env
  end
  prof = active_env_profile(m, env_name)
  secrets = Scrub.collect_env_secrets(env, m.discovered_secret_vars)
  dashboards = case ControlPlane.list_dashboards(files.read_only, dbp)
    Ok(ds): ds
    Error(_): []
  end
  prev_list = case ControlPlane.list_contract_statuses(files.read_only, dbp)
    Ok(xs): xs
    Error(_): []
  end
  prev_by_k = prev_list.map(fn(s) (s.contract_key, s) end).to_map

  var breached_reports = []
  for c in m.contracts
    case c.freshness_sla_sec
      None: continue
      Some(sla_sec):
        (ts_opt, last_rid_opt) = read_asset_last_ts(files.read_only, dbp, c.asset)
        age_opt = case ts_opt
          Some(ts_raw):
            case Time.parse(ts_raw)
              Some(pt): Some(elapsed_seconds(clock.now, pt))
              None: None
            end
          None: None
        end
        stale_now? = case age_opt
          Some(age): age > sla_sec
          None: true
        end
        was_fresh? = case prev_by_k.get(c.key)
          Some(prev): prev.freshness_ok
          None: true
        end
        if stale_now? and was_fresh?
          msg = case age_opt
            Some(age): "Asset '#{c.asset}' age #{age}s exceeds SLA #{sla_sec}s"
            None: "Asset '#{c.asset}' missing recent materialization for SLA #{sla_sec}s"
          end
          v = ContractViolation(
            rule: "freshness_sla",
            target: c.asset,
            severity: c.severity,
            failed_rows: 1,
            message: msg
          )
          blast = compute_blast_radius(m, c.asset, dashboards)
          status = if c.severity == "warn": "warn" else: "stale"
          now_txt = clock.now.to_text
          rec = ContractStatusRecord(
            contract_key: c.key,
            asset_key: c.asset,
            virtual_env: prof.virtual_env,
            status: status,
            severity: c.severity,
            freshness_ok: false,
            age_seconds: age_opt,
            freshness_sla_sec: Some(sla_sec),
            row_count: case prev_by_k.get(c.key)
              Some(p): p.row_count
              None: None
            end,
            checks_passed: 0,
            checks_failed: 1,
            violations_json: [v].to_json.to_text,
            blast_radius_json: blast.to_json.to_text,
            last_verified_at: now_txt,
            last_run_id: last_rid_opt,
            verified_by: "scheduler:sla"
          )
          _up = ControlPlane.upsert_contract_status(files, dbp, clock, rec, "scheduler:sla")
          summary = "Freshness SLA breach on '#{c.key}' (#{c.asset}): #{msg} | Blast radius: #{blast.total_impacted_objects} downstream object(s)"
          _alt = Alerts.dispatch_failure_alert(
            files,
            dbp,
            net,
            clock,
            prof.alert_webhook,
            m.project.name,
            last_rid_opt or "sla_tick",
            c.asset,
            "SLA_STALE",
            summary,
            secrets
          )
          breached_reports = breached_reports.append(
            ContractEvalReport(
              contract_key: c.key,
              asset_key: c.asset,
              description: c.description,
              owner: c.owner,
              consumers: c.consumers,
              tags: c.tags,
              virtual_env: prof.virtual_env,
              dialect: "sqlite",
              relation: c.asset,
              severity: c.severity,
              status: status,
              freshness_ok: false,
              age_seconds: age_opt,
              freshness_sla_sec: Some(sla_sec),
              freshness_sla_raw: c.freshness_sla_raw,
              row_count: rec.row_count,
              checks_passed: 0,
              checks_failed: 1,
              violations: [v],
              blast_radius: blast,
              last_verified_at: now_txt,
              last_run_id: last_rid_opt
            )
          )
        end
    end
  end
  Ok(breached_reports)
end

test "Contracts compute blast radius, export ODCS v3 YAML, and detect freshness SLA breaches"
  m = case parse_manifest_text(
    """
    [project]
    name = "contract-demo"

    [asset.raw_orders]
    cmd = "echo ok"
    owner = "ingest-team"
    tags = ["pii"]

    [asset.stg_orders]
    sql = "sql/stg_orders.sql"
    deps = ["raw_orders"]
    owner = "core-data"
    tags = ["sox"]

    [asset.mart_revenue]
    sql = "sql/mart_revenue.sql"
    deps = ["stg_orders"]
    owner = "rev-eng"

    [metric.net_revenue]
    asset = "mart_revenue"
    label = "Net Revenue"
    measure = "sum"
    column = "amount"
    format = "currency"
    privacy_tags = ["finance"]

    [contract.stg_orders_sla]
    asset = "stg_orders"
    description = "Order contract"
    consumers = ["revops", "executive-bi"]
    severity = "block"
    freshness_sla = "1h"
    min_rows = 10
    not_null = ["order_id", "amount"]
    unique = ["order_id"]
    accepted_values = { status = ["paid", "refunded"] }
    range = { amount = "0.01..50000.0" }
    schema = { order_id = "text", amount = "float", status = "text" }
    tags = ["tier-1"]
    """,
    Env.of({})
  )
    Ok(v): v
    Error(_): stop "manifest"
  end

  dash = [
    DashboardCardRecord(
      id: "c1",
      title: "Q4 Net Revenue",
      metric_key: "net_revenue",
      dimensions: [],
      filters_json: "[]",
      chart_type: "kpi",
      limit: 20,
      created_by: "test",
      created_at: "2026-11-29T00:00:00Z"
    )
  ]
  blast = compute_blast_radius(m, "stg_orders", dash)
  assert blast.downstream_assets == ["mart_revenue"]
  assert blast.impacted_metrics == ["net_revenue"]
  assert blast.impacted_dashboards == ["Q4 Net Revenue (net_revenue)"]
  assert blast.impacted_consumers == ["executive-bi", "revops"]
  assert blast.total_impacted_objects == 3

  yaml = render_odcs_yaml(m, None, None)
  assert yaml.contains?("apiVersion: v3.0.0")
  assert yaml.contains?("kind: DataContract")
  assert yaml.contains?("mustBeGreaterOrEqualTo: 10")
  assert yaml.contains?("unit: seconds")

  # Freshness SLA sweep detects stale asset cleanly
  files = Files.in_memory({"danaflow.toml": "[project]\nname=\"contract-demo\"\n"})
  _mk = files.make_folder(".danaflow")
  clk_old = Clock.fixed(Time.parse("2026-11-29T00:00:00Z") or stop "t0")
  clk_stale = Clock.fixed(Time.parse("2026-11-29T03:00:00Z") or stop "t1")
  plan = case Dag.plan_execution(files.read_only, m, {}, [], None, false)
    Ok(p): p
    Error(_): stop "plan"
  end
  dbp = db_path(Env.of({}))
  _sync = ControlPlane.sync_manifest(files, dbp, clk_old, m, plan, {}, "boot")
  stale_res = case check_freshness_slas(files, Command.fake({}), Network.fake(Http.replies([])), clk_stale, Env.of({}), m)
    Ok(xs): xs
    Error(_): stop "sla sweep"
  end
  assert stale_res.size == 1
  rep0 = stale_res.first or stop "rep0"
  assert rep0.status == "stale"
  assert not rep0.freshness_ok

  # Repeated sweep without recovery must not double-alert
  stale_res2 = case check_freshness_slas(files, Command.fake({}), Network.fake(Http.replies([])), clk_stale, Env.of({}), m)
    Ok(xs): xs
    Error(_): stop "sla sweep 2"
  end
  assert stale_res2.empty?

  # DuckDB DECIMAL/HUGEINT type compatibility check
  assert sql_type_compatible?("int", "HUGEINT")
  assert sql_type_compatible?("float", "DECIMAL(10,2)")
  assert sql_type_compatible?("text", "VARCHAR")
  assert sql_type_compatible?("text", "TIMESTAMPTZ")
end
