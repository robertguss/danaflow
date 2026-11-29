## Typed DanaFlow project manifest, `include` loader, `$VAR` resolver, and dbt/runkeel importers.
module Manifest.Config
expose ProjectConfig(..),
EnvProfile(..),
PartitionDef(..),
AssetKind(..),
MaterializationSpec(..),
AssetCheckSpec(..),
GuardrailSpec(..),
SensorDef(..),
AssetDef(..),
SourceDef(..),
MetricDef(..),
RangeRule(..),
ContractDef(..),
RoleCeilingOverride(..),
Manifest(..),
ConfigError(..),
config_err_text,
asset_kind_tag,
materialization_tag,
partition_keys,
expand_env_vars,
parse_duration_sec,
load_manifest,
parse_manifest_text,
active_env_profile,
resolve_db_bindings,
resolve_wrapper,
import_runkeel_toml,
import_dbt_manifest,
scan_project_toml

use Date
use Engine.Cron
use Json
use Manifest.Toml

struct ProjectConfig
  name: Text
  policy: Option(Text)
  schema_lock: Option(Text)
  default_env: Text
  include: List(Text)
  secret_env_vars: List(Text)
  dana_bin: Text
  max_parallel: Int
end

struct EnvProfile
  name: Text
  wrapper: List(Text)
  db_bindings: Map(Text, Text)
  env_vars: Map(Text, Text)
  alert_webhook: Option(Text)
  virtual_env: Text
  auth_mode: Text
end

enum PartitionDef
  StaticPartitions(values: List(Text))
  DailyPartitions(start_date: Text, end_date: Option(Text))
  MonthlyPartitions(start_month: Text, end_month: Option(Text))
end

enum AssetKind
  DanaAsset(file: Text, allow_export: List(Text), dialect: Text, args: List(Text))
  SqlAsset(file: Text, dialect: Text, db: Text)
  KeelAsset(tool: Text, args: List(Text))
  CommandAsset(cmd: Text)
  SourceAsset(source_key: Text, connector: Text)
end

enum MaterializationSpec
  External
  View
  Table
  IncrementalTime(time_column: Text, lookback_days: Int, unique_key: Option(Text))
  IncrementalKey(unique_key: Text)
  Scd2(unique_key: Text, updated_at: Text)
  Parquet(path: Option(Text), partition_by: List(Text), compression: Text)
end

struct AssetCheckSpec
  name: Text
  kind: Text
  cmd: Option(Text)
  blocking: Bool
end

struct GuardrailSpec
  min_rows: Option(Int)
  max_row_drop_pct: Option(Int)
  max_null_pct: Option(Int)
  max_duration_ms: Option(Int)
end

struct SensorDef
  name: Text
  kind: Text
  target_assets: List(Text)
  target: Text
  interval_sec: Int
  enabled: Bool
end

struct AssetDef
  key: Text
  group: Text
  description: Text
  owner: Text
  kind: AssetKind
  deps: List(Text)
  partitions: Option(Text)
  schedule: Option(Text)
  materialization: MaterializationSpec
  export_parquet: Option(Text)
  target_table: Option(Text)
  db: Option(Text)
  checks: List(AssetCheckSpec)
  guards: GuardrailSpec
  artifacts: List(Text)
  retries: Int
  retry_backoff_sec: Int
  timeout_sec: Int
  concurrency_key: Option(Text)
  tags: List(Text)
  raw_toml_sig: Text
end

struct SourceDef
  key: Text
  connector: Text
  description: Text
  owner: Text
  group: Text
  url: Option(Text)
  path: Option(Text)
  format: Text
  records_path: Option(Text)
  headers: Map(Text, Text)
  pagination: Text
  page_param: Text
  next_cursor_path: Option(Text)
  cursor_param: Option(Text)
  max_pages: Int
  source_uri: Option(Text)
  source_db: Option(Text)
  source_table: Option(Text)
  source_query: Option(Text)
  db: Option(Text)
  target_table: Text
  quarantine_table: Text
  write_mode: Text
  primary_key: Option(Text)
  cursor_field: Option(Text)
  drift_policy: Text
  schema: Map(Text, Text)
  schedule: Option(Text)
  tags: List(Text)
  retries: Int
  timeout_sec: Int
  raw_toml_sig: Text
end

struct MetricDef
  key: Text
  asset: Text
  label: Text
  description: Text
  measure: Text
  column: Option(Text)
  expr: Option(Text)
  format: Text
  dimensions: List(Text)
  time_dimension: Option(Text)
  min_group_size: Int
  privacy_tags: List(Text)
  certified: Bool
  owner: Text
end

struct RangeRule
  column: Text
  min_val: Option(Float)
  max_val: Option(Float)
  raw: Text
end

struct ContractDef
  key: Text
  asset: Text
  description: Text
  owner: Text
  consumers: List(Text)
  severity: Text
  freshness_sla_sec: Option(Int)
  freshness_sla_raw: Option(Text)
  min_rows: Option(Int)
  max_rows: Option(Int)
  not_null: List(Text)
  unique_keys: List(List(Text))
  accepted_values: Map(Text, List(Text))
  ranges: List(RangeRule)
  schema: Map(Text, Text)
  tags: List(Text)
end

struct RoleCeilingOverride
  allow_tags: List(Text)
  min_group_size: Option(Int)
  allow_export_paths: List(Text)
end

struct Manifest
  root_path: Text
  project: ProjectConfig
  envs: Map(Text, EnvProfile)
  partitions: Map(Text, PartitionDef)
  assets: List(AssetDef)
  sources: List(SourceDef)
  sensors: List(SensorDef)
  metrics: List(MetricDef)
  contracts: List(ContractDef)
  role_ceilings: Map(Text, RoleCeilingOverride)
  discovered_secret_vars: List(Text)
end

enum ConfigError
  FileReadError(path: Text, reason: Text)
  TomlSyntaxError(path: Text, error: Toml.TomlError)
  ValidationError(reason: Text)
end

fn config_err_text(err: ConfigError) : Text
  case err
    FileReadError(path: p, reason: r): "#{p}: #{r}"
    TomlSyntaxError(path: p, error: e): "#{p}:#{e.line}:#{e.col}: #{e.message}"
    ValidationError(reason: r): r
  end
end

fn asset_kind_tag(k: AssetKind) : Text
  case k
    DanaAsset(file: _, allow_export: _, dialect: _, args: _): "dana"
    SqlAsset(file: _, dialect: _, db: _): "sql"
    KeelAsset(tool: _, args: _): "keel"
    CommandAsset(cmd: _): "cmd"
    SourceAsset(source_key: _, connector: _): "source"
  end
end

fn materialization_tag(m: MaterializationSpec) : Text
  case m
    External: "external"
    View: "view"
    Table: "table"
    IncrementalTime(time_column: _, lookback_days: _, unique_key: _): "incremental_time"
    IncrementalKey(unique_key: _): "incremental_key"
    Scd2(unique_key: _, updated_at: _): "scd2"
    Parquet(path: _, partition_by: _, compression: _): "parquet"
  end
end

fn is_var_char(c: Char) : Bool
  c.ascii_letter? or c.ascii_digit? or c == '_'
end

## Expands `$VAR` and `${VAR}` references from `env` and returns `(expanded, referenced_var_names)`.
fn expand_env_vars(raw: Text, env: Env) : (Text, List(Text))
  return (raw, []) if not raw.contains?("$")
  cs = raw.chars
  n = cs.size
  var out = []
  var vars = []
  var i = 0
  while i < n
    ch = cs.get(i) or ' '
    if ch == '$' and i + 1 < n
      nxt = cs.get(i + 1) or ' '
      if nxt == '{'
        var j = i + 2
        var vname = []
        while j < n and (cs.get(j) or ' ') != '}'
          vname = vname.append(cs.get(j) or ' ')
          j += 1
        end
        if j < n and (cs.get(j) or ' ') == '}'
          inner = Text.from_chars(vname)
          parts = inner.split(":-")
          (key, fallback_opt) = if parts.size > 1
            (parts.first or "", Some(parts.drop(1).join(":-")))
          else
            (inner, None)
          end
          vars = vars.append(key)
          raw_val = env.get(key) or ""
          val = case fallback_opt
            Some(fb): if raw_val.trim.empty?: fb else: raw_val
            None: raw_val
          end
          for vc in val.chars
            out = out.append(vc)
          end
          i = j + 1
          continue
        end
      else if nxt.ascii_letter? or nxt == '_'
        var j = i + 1
        var vname = []
        while j < n and is_var_char(cs.get(j) or ' ')
          vname = vname.append(cs.get(j) or ' ')
          j += 1
        end
        key = Text.from_chars(vname)
        vars = vars.append(key)
        val = env.get(key) or ""
        for vc in val.chars
          out = out.append(vc)
        end
        i = j
        continue
      end
    end
    out = out.append(ch)
    i += 1
  end
  (Text.from_chars(out), vars.unique)
end

## Parses duration text like `"30m"`, `"90s"`, `"2h"`, `"7d"` into whole seconds.
fn parse_duration_sec(raw: Text) : Option(Int)
  examples
    parse_duration_sec("30m") == Some(1800)
    parse_duration_sec("90s") == Some(90)
    parse_duration_sec("2h") == Some(7200)
    parse_duration_sec("3d") == Some(259200)
  end

  t = raw.trim.ascii_lowercase
  return None if t.empty?
  if t.ends_with?("ms")
    raw_n = (t.drop_suffix("ms") or "").trim.to_int
    case raw_n
      Some(n): return Some(if n <= 0: 1 else: (n + 999).floor_div(1000))
      None: return None
    end
  else if t.ends_with?("s")
    return (t.drop_suffix("s") or "").trim.to_int
  else if t.ends_with?("m")
    n = try (t.drop_suffix("m") or "").trim.to_int
    return Some(n * 60)
  else if t.ends_with?("h")
    n = try (t.drop_suffix("h") or "").trim.to_int
    return Some(n * 3600)
  else if t.ends_with?("d")
    n = try (t.drop_suffix("d") or "").trim.to_int
    return Some(n * 86400)
  else
    return t.to_int
  end
end

fn parse_partition_def(name: Text, tbl: Map(Text, Json)) : Result(PartitionDef, ConfigError)
  kind = (Toml.obj_str(tbl, "kind") or "static").trim.ascii_lowercase
  if kind == "static"
    vals = Toml.obj_str_list(tbl, "values")
    return Error(ValidationError(reason: "partition '#{name}' requires non-empty values")) if vals.empty?
    Ok(StaticPartitions(values: vals))
  else if kind == "daily"
    start = try Toml.obj_str(tbl, "start_date").or_fail(
      ValidationError(reason: "daily partition '#{name}' requires start_date")
    )
    end_d = Toml.obj_str(tbl, "end_date")
    Ok(DailyPartitions(start_date: start.trim, end_date: end_d))
  else if kind == "monthly"
    start = try Toml.obj_str(tbl, "start_month").or_fail(
      ValidationError(reason: "monthly partition '#{name}' requires start_month")
    )
    end_m = Toml.obj_str(tbl, "end_month")
    Ok(MonthlyPartitions(start_month: start.trim, end_month: end_m))
  else
    Error(ValidationError(reason: "unknown partition kind '#{kind}' on '#{name}'"))
  end
end

## Generates ordered partition keys up to `today_utc` (capped safely at 180 keys).
fn partition_keys(p: PartitionDef, today_utc: Date.Date) : List(Text)
  case p
    StaticPartitions(values: vs): vs
    DailyPartitions(start_date: s, end_date: e):
      start_d = case Date.parse_iso(s)
        Some(d): d
        None: return []
      end
      end_d = case e
        Some(raw): Date.parse_iso(raw) or today_utc
        None: today_utc
      end
      var out = []
      var cur = start_d
      var steps = 0
      while cur <= end_d and steps < 180
        out = out.append(cur.to_iso)
        case cur.add_days(1)
          Some(nx): cur = nx
          None: break
        end
        steps += 1
      end
      out
    MonthlyPartitions(start_month: s, end_month: e):
      start_d = case Date.parse_iso("#{s}-01")
        Some(d): d
        None: return []
      end
      end_d = case e
        Some(raw): Date.parse_iso("#{raw}-01") or today_utc.first_of_month
        None: today_utc.first_of_month
      end
      var out = []
      var cur = start_d
      var steps = 0
      while cur <= end_d and steps < 120
        out = out.append(cur.year_month)
        case cur.add_months(1)
          Some(nx): cur = nx
          None: break
        end
        steps += 1
      end
      out
  end
end

fn parse_materialization(
  key: Text,
  tbl: Map(Text, Json),
  host_env: Env
) : Result((MaterializationSpec, List(Text)), ConfigError)
  raw = (Toml.obj_str(tbl, "materialization") or "external").trim.ascii_lowercase
  if raw == "external"
    Ok((External, []))
  else if raw == "view"
    Ok((View, []))
  else if raw == "table"
    Ok((Table, []))
  else if raw == "incremental_time"
    tcol = try Toml.obj_str(tbl, "time_column").or_fail(
      ValidationError(reason: "asset '#{key}' incremental_time requires time_column")
    )
    lb_days = case Toml.obj_int(tbl, "lookback_days")
      Some(d): d
      None:
        case Toml.obj_str(tbl, "lookback")
          Some(s):
            sec = parse_duration_sec(s) or 0
            sec.floor_div(86400)
          None: 0
        end
    end
    Ok((
      IncrementalTime(
        time_column: tcol.trim,
        lookback_days: if lb_days < 0: 0 else: lb_days,
        unique_key: Toml.obj_str(tbl, "unique_key")
      ),
      []
    ))
  else if raw == "incremental_key"
    uk = try Toml.obj_str(tbl, "unique_key").or_fail(
      ValidationError(reason: "asset '#{key}' incremental_key requires unique_key")
    )
    Ok((IncrementalKey(unique_key: uk.trim), []))
  else if raw == "scd2"
    uk = try Toml.obj_str(tbl, "unique_key").or_fail(
      ValidationError(reason: "asset '#{key}' scd2 requires unique_key")
    )
    ua = (Toml.obj_str(tbl, "updated_at") or "updated_at").trim
    Ok((Scd2(unique_key: uk.trim, updated_at: ua), []))
  else if raw == "parquet"
    var extra_vars = []
    pq_path = case opt_nonempty(Toml.obj_str(tbl, "parquet_path"))
      Some(raw_p):
        (ep, pvars) = expand_env_vars(raw_p, host_env)
        extra_vars = extra_vars.concat(pvars)
        trimmed = ep.trim
        if trimmed.empty?: None else: Some(trimmed)
      None: None
    end
    raw_parts = Toml.obj_str_list(tbl, "parquet_partition_by")
    for pcol in raw_parts
      if not valid_sql_ident?(pcol)
        return Error(
          ValidationError(
            reason: "asset '#{key}' parquet_partition_by has invalid column '#{pcol}'"
          )
        )
      end
    end
    comp = (Toml.obj_str(tbl, "parquet_compression") or "zstd").trim.ascii_lowercase
    if not ["zstd", "snappy", "gzip", "uncompressed"].contains?(comp)
      return Error(
        ValidationError(
          reason: "asset '#{key}' parquet_compression must be zstd, snappy, gzip, or uncompressed (got '#{comp}')"
        )
      )
    end
    Ok((
      Parquet(path: pq_path, partition_by: raw_parts.map(fn(c) c.trim end), compression: comp),
      extra_vars.unique
    ))
  else
    Error(ValidationError(reason: "asset '#{key}' has unknown materialization '#{raw}'"))
  end
end

fn parse_asset(key: Text, tbl: Map(Text, Json), host_env: Env) : Result((AssetDef, List(Text)), ConfigError)
  dana_path = Toml.obj_str(tbl, "dana")
  sql_path = Toml.obj_str(tbl, "sql")
  keel_tool = Toml.obj_str(tbl, "keel")
  cmd_str = Toml.obj_str(tbl, "cmd")

  kind = case dana_path
    Some(p):
      DanaAsset(
        file: p.trim,
        allow_export: Toml.obj_str_list(tbl, "allow_export"),
        dialect: (Toml.obj_str(tbl, "dialect") or "postgres").trim,
        args: Toml.obj_str_list(tbl, "args").map(fn(a) a.trim end).filter(fn(a) not a.empty? end)
      )
    None:
      case sql_path
        Some(sp):
          SqlAsset(
            file: sp.trim,
            dialect: (Toml.obj_str(tbl, "dialect") or "sqlite").trim,
            db: (Toml.obj_str(tbl, "db") or "primary").trim
          )
        None:
          case keel_tool
            Some(kt):
              KeelAsset(tool: kt.trim, args: Toml.obj_str_list(tbl, "args"))
            None:
              case cmd_str
                Some(cs): CommandAsset(cmd: cs.trim)
                None:
                  return Error(
                    ValidationError(
                      reason: "asset '#{key}' must specify one of: dana, sql, keel, or cmd"
                    )
                  )
              end
          end
      end
  end

  sched = Toml.obj_str(tbl, "schedule")
  case sched
    Some(expr):
      _parsed_cron = try Cron.parse(expr).map_error(
        fn(e) ValidationError(reason: "asset '#{key}' schedule error: #{e}") end
      )
    None: Unit
  end

  (mat, mat_vars) = try parse_materialization(key, tbl, host_env)
  (exp_pq_opt, exp_vars) = case opt_nonempty(Toml.obj_str(tbl, "export_parquet"))
    Some(ep_raw):
      (exp_v, evars) = expand_env_vars(ep_raw, host_env)
      t = exp_v.trim
      (if t.empty?: None else: Some(t), evars)
    None: (None, [])
  end

  var checks = parse_asset_checks(tbl)
  guards = parse_guardrails(tbl)
  timeout_sec = parse_timeout_sec(tbl)

  Ok((
    AssetDef(
      key: key,
      group: (Toml.obj_str(tbl, "group") or "default").trim,
      description: (Toml.obj_str(tbl, "description") or "").trim,
      owner: (Toml.obj_str(tbl, "owner") or "").trim,
      kind: kind,
      deps: Toml.obj_str_list(tbl, "deps"),
      partitions: Toml.obj_str(tbl, "partitions"),
      schedule: sched,
      materialization: mat,
      export_parquet: exp_pq_opt,
      target_table: Toml.obj_str(tbl, "target_table"),
      db: Toml.obj_str(tbl, "db"),
      checks: checks,
      guards: guards,
      artifacts: Toml.obj_str_list(tbl, "artifacts"),
      retries: Toml.obj_int(tbl, "retries") or 0,
      retry_backoff_sec: Toml.obj_int(tbl, "retry_backoff_sec") or 10,
      timeout_sec: timeout_sec,
      concurrency_key: Toml.obj_str(tbl, "concurrency_key"),
      tags: Toml.obj_str_list(tbl, "tags"),
      raw_toml_sig: Json.Object(tbl).to_text
    ),
    mat_vars.concat(exp_vars).unique
  ))
end

fn parse_asset_checks(tbl: Map(Text, Json)) : List(AssetCheckSpec)
  var checks = []
  for chk_m in Toml.obj_table_list(tbl, "checks")
    cname = (Toml.obj_str(chk_m, "name") or "check").trim
    ckind = (Toml.obj_str(chk_m, "kind") or "cmd").trim
    ccmd = Toml.obj_str(chk_m, "cmd")
    cblock = Toml.obj_bool(chk_m, "blocking") or true
    checks = checks.append(AssetCheckSpec(name: cname, kind: ckind, cmd: ccmd, blocking: cblock))
  end
  checks
end

fn parse_guardrails(tbl: Map(Text, Json)) : GuardrailSpec
  GuardrailSpec(
    min_rows: Toml.obj_int(tbl, "min_rows"),
    max_row_drop_pct: Toml.obj_int(tbl, "max_row_drop_pct"),
    max_null_pct: Toml.obj_int(tbl, "max_null_pct"),
    max_duration_ms: Toml.obj_int(tbl, "max_duration_ms")
  )
end

fn parse_timeout_sec(tbl: Map(Text, Json)) : Int
  case Toml.obj_int(tbl, "timeout_sec")
    Some(s): s
    None:
      case Toml.obj_str(tbl, "timeout")
        Some(ts): parse_duration_sec(ts) or 1800
        None: 1800
      end
  end
end

fn parse_env_profile(
  name: Text,
  tbl: Map(Text, Json),
  host_env: Env
) : (EnvProfile, List(Text))
  var secret_vars = []
  var dbs = {}
  for (dk, dv) in Toml.obj_str_map(tbl, "db").entries
    (expanded, vars) = expand_env_vars(dv, host_env)
    dbs = dbs.set(dk, expanded)
    secret_vars = secret_vars.concat(vars)
  end
  var evs = {}
  for (ek, ev) in Toml.obj_str_map(tbl, "vars").entries
    (expanded, vars) = expand_env_vars(ev, host_env)
    evs = evs.set(ek, expanded)
    secret_vars = secret_vars.concat(vars)
  end
  hook_opt = case Toml.obj_str(tbl, "alert_webhook")
    Some(h):
      (eh, hvars) = expand_env_vars(h, host_env)
      secret_vars = secret_vars.concat(hvars)
      if eh.trim.empty?: None else: Some(eh.trim)
    None: None
  end
  prof = EnvProfile(
    name: name,
    wrapper: Toml.obj_str_list(tbl, "wrapper"),
    db_bindings: dbs,
    env_vars: evs,
    alert_webhook: hook_opt,
    virtual_env: (Toml.obj_str(tbl, "virtual_env") or "prod").trim,
    auth_mode: (Toml.obj_str(tbl, "auth") or "off").trim
  )
  (prof, secret_vars.unique)
end

fn parse_sensors(doc: Map(Text, Json)) : List(SensorDef)
  var out = []
  for (sname, sval) in Toml.obj_table(doc, "sensor").entries
    case sval
      Json.Object(stbl):
        raw_t = case Toml.obj_str(stbl, "path")
          Some(p): p
          None: Toml.obj_str(stbl, "target") or ""
        end
        out = out.append(
          SensorDef(
            name: sname,
            kind: (Toml.obj_str(stbl, "kind") or "file_drop").trim,
            target_assets: Toml.obj_str_list(stbl, "targets"),
            target: raw_t.trim,
            interval_sec: Toml.obj_int(stbl, "interval_sec") or 15,
            enabled: Toml.obj_bool(stbl, "enabled") or true
          )
        )
      Json.Null | Json.Boolean(_) | Json.Number(_) | Json.String(_) | Json.Array(_): Unit
    end
  end
  out.sort_by(fn(s) s.name end)
end

fn expand_include_paths(rf: ReadFiles, base_dir: Text, patterns: List(Text)) : List(Text)
  var resolved = []
  for pat in patterns
    p = pat.trim
    if p.ends_with?("/*.toml")
      sub_rel = p.drop_suffix("/*.toml") or ""
      folder = if base_dir.empty? or base_dir == ".": sub_rel else: "#{base_dir}/#{sub_rel}"
      case rf.list(if folder.empty?: "." else: folder)
        Ok(names):
          for nm in names.sort
            if nm.ends_with?(".toml")
              full = if folder.empty?: nm else: "#{folder}/#{nm}"
              resolved = resolved.append(full)
            end
          end
        Error(_): Unit
      end
    else if not p.empty?
      full = if base_dir.empty? or base_dir == ".": p else: "#{base_dir}/#{p}"
      resolved = resolved.append(full)
    end
  end
  resolved.unique
end

fn parent_dir(path: Text) : Text
  segs = path.split("/")
  if segs.size <= 1: "." else: segs.take(segs.size - 1).join("/")
end

fn valid_sql_ident?(raw: Text) : Bool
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

fn valid_sql_relation?(raw: Text) : Bool
  s = raw.trim
  return false if s.empty?
  parts = s.split(".")
  return false if parts.size > 2
  for p in parts
    return false if not valid_sql_ident?(p)
  end
  true
end

fn opt_nonempty(raw: Option(Text)) : Option(Text)
  case raw
    Some(s) if not s.trim.empty?: Some(s.trim)
    Some(_) | None: None
  end
end

fn parse_sources(
  doc: Map(Text, Json),
  host_env: Env,
  existing_asset_keys: List(Text)
) : Result((List(SourceDef), List(AssetDef), List(Text)), ConfigError)
  var out_sources = []
  var synth_assets = []
  var secret_vars = []

  for (skey, sval) in Toml.obj_table(doc, "source").entries
    case sval
      Json.Object(tbl):
        if not valid_sql_ident?(skey)
          return Error(ValidationError(reason: "source '#{skey}' has invalid key identifier"))
        end
        if existing_asset_keys.contains?(skey)
          return Error(
            ValidationError(reason: "source '#{skey}' collides with an existing [asset.#{skey}]")
          )
        end
        conn = case Toml.obj_str(tbl, "kind")
          Some(k) if not k.trim.empty?: k.trim.ascii_lowercase
          Some(_) | None: (Toml.obj_str(tbl, "connector") or "").trim.ascii_lowercase
        end
        if not ["rest", "file", "sql", "parquet"].contains?(conn)
          return Error(
            ValidationError(reason: "source '#{skey}' kind must be 'rest', 'file', 'sql', or 'parquet' (got '#{conn}')")
          )
        end

        (url_opt, url_vars) = case opt_nonempty(Toml.obj_str(tbl, "url"))
          Some(u_raw):
            (exp_u, uv) = expand_env_vars(u_raw, host_env)
            (Some(exp_u.trim), uv)
          None: (None, [])
        end
        secret_vars = secret_vars.concat(url_vars)

        (path_opt, path_vars) = case opt_nonempty(Toml.obj_str(tbl, "path"))
          Some(p_raw):
            (exp_p, pv) = expand_env_vars(p_raw, host_env)
            (Some(exp_p.trim), pv)
          None: (None, [])
        end
        secret_vars = secret_vars.concat(path_vars)

        var hdrs = {}
        for (hk, hv) in Toml.obj_str_map(tbl, "headers").entries
          (exp_h, hvs) = expand_env_vars(hv, host_env)
          hdrs = hdrs.set(hk, exp_h)
          secret_vars = secret_vars.concat(hvs)
        end

        default_fmt = if conn == "parquet": "parquet" else: "auto"
        fmt = (Toml.obj_str(tbl, "format") or default_fmt).trim.ascii_lowercase
        if not ["auto", "json", "jsonl", "csv", "parquet"].contains?(fmt)
          return Error(ValidationError(reason: "source '#{skey}' has unsupported format '#{fmt}'"))
        end

        pag = (Toml.obj_str(tbl, "pagination") or "none").trim.ascii_lowercase
        if not ["none", "page", "offset", "cursor"].contains?(pag)
          return Error(
            ValidationError(reason: "source '#{skey}' has unsupported pagination '#{pag}'")
          )
        end

        pp_default = if pag == "offset"
          "offset"
        else if pag == "cursor"
          "cursor"
        else
          "page"
        end
        page_param = case opt_nonempty(Toml.obj_str(tbl, "page_param"))
          Some(pp): pp
          None: pp_default
        end

        raw_mp = Toml.obj_int(tbl, "max_pages") or 25
        max_pages = if raw_mp < 1
          1
        else if raw_mp > 500
          500
        else
          raw_mp
        end

        (src_uri_opt, src_uri_vars) = case opt_nonempty(Toml.obj_str(tbl, "source_uri"))
          Some(su_raw):
            (exp_su, suv) = expand_env_vars(su_raw, host_env)
            (Some(exp_su.trim), suv)
          None: (None, [])
        end
        secret_vars = secret_vars.concat(src_uri_vars)

        src_db_opt = opt_nonempty(Toml.obj_str(tbl, "source_db"))
        src_tbl_opt = opt_nonempty(Toml.obj_str(tbl, "source_table"))
        case src_tbl_opt
          Some(st):
            if not valid_sql_relation?(st)
              return Error(
                ValidationError(reason: "source '#{skey}' has invalid source_table '#{st}'")
              )
            end
          None: Unit
        end

        src_query_opt = case opt_nonempty(Toml.obj_str(tbl, "source_query"))
          Some(sq):
            cleaned_sq = case sq.drop_suffix(";")
              Some(no_s): no_s.trim
              None: sq
            end
            up_sq = cleaned_sq.ascii_uppercase
            if not (up_sq.starts_with?("SELECT") or up_sq.starts_with?("WITH"))
              return Error(
                ValidationError(reason: "source '#{skey}' source_query must start with SELECT or WITH")
              )
            end
            if cleaned_sq.contains?(";")
              return Error(
                ValidationError(reason: "source '#{skey}' source_query cannot contain multiple statements")
              )
            end
            Some(cleaned_sq)
          None: None
        end

        if conn == "rest"
          case url_opt
            Some(u) if u.starts_with?("http://") or u.starts_with?("https://"): Unit
            Some(u):
              return Error(
                ValidationError(reason: "rest source '#{skey}' url must use http:// or https:// (got '#{u}')")
              )
            None:
              return Error(ValidationError(reason: "rest source '#{skey}' requires url"))
          end
        else if conn == "file" or conn == "parquet"
          if path_opt is None and url_opt is None
            return Error(ValidationError(reason: "#{conn} source '#{skey}' requires path or url"))
          end
        else
          if src_uri_opt is None and src_db_opt is None
            return Error(
              ValidationError(reason: "sql source '#{skey}' requires source_uri or source_db")
            )
          end
          if src_tbl_opt is None and src_query_opt is None
            return Error(
              ValidationError(reason: "sql source '#{skey}' requires source_table or source_query")
            )
          end
        end

        target_tbl = (Toml.obj_str(tbl, "target_table") or skey).trim
        if not valid_sql_relation?(target_tbl)
          return Error(
            ValidationError(reason: "source '#{skey}' has invalid target_table '#{target_tbl}'")
          )
        end
        quarantine_tbl = (Toml.obj_str(tbl, "quarantine_table") or "#{target_tbl}__quarantine").trim
        if not valid_sql_relation?(quarantine_tbl)
          return Error(
            ValidationError(
              reason: "source '#{skey}' has invalid quarantine_table '#{quarantine_tbl}'"
            )
          )
        end

        wmode = (Toml.obj_str(tbl, "write_mode") or "replace").trim.ascii_lowercase
        if not ["replace", "append", "merge", "view"].contains?(wmode)
          return Error(
            ValidationError(reason: "source '#{skey}' write_mode must be replace, append, merge, or view")
          )
        end
        if wmode == "view" and not (conn == "parquet" or (conn == "file" and fmt == "parquet"))
          return Error(
            ValidationError(
              reason: "source '#{skey}' write_mode='view' is only supported for Parquet sources"
            )
          )
        end
        pk_opt = opt_nonempty(Toml.obj_str(tbl, "primary_key"))
        if wmode == "merge"
          case pk_opt
            Some(pk) if valid_sql_ident?(pk): Unit
            Some(pk):
              return Error(
                ValidationError(reason: "source '#{skey}' has invalid primary_key '#{pk}'")
              )
            None:
              return Error(
                ValidationError(reason: "source '#{skey}' with write_mode='merge' requires primary_key")
              )
          end
        end

        cf_opt = opt_nonempty(Toml.obj_str(tbl, "cursor_field"))
        case cf_opt
          Some(cf) if not valid_sql_ident?(cf):
            return Error(
              ValidationError(reason: "source '#{skey}' has invalid cursor_field '#{cf}'")
            )
          Some(_) | None: Unit
        end

        drift = (Toml.obj_str(tbl, "drift_policy") or "evolve").trim.ascii_lowercase
        if not ["strict", "evolve", "quarantine"].contains?(drift)
          return Error(
            ValidationError(
              reason: "source '#{skey}' drift_policy must be strict, evolve, or quarantine"
            )
          )
        end

        var sch_map = {}
        for (col_raw, ty_raw) in Toml.obj_str_map(tbl, "schema").entries
          col = col_raw.trim
          ty = ty_raw.trim.ascii_lowercase
          if not valid_sql_ident?(col)
            return Error(
              ValidationError(reason: "source '#{skey}' schema has invalid column '#{col}'")
            )
          end
          if not ["int", "float", "bool", "text", "json"].contains?(ty)
            return Error(
              ValidationError(
                reason: "source '#{skey}' column '#{col}' has unsupported type '#{ty}' (allowed: int, float, bool, text, json)"
              )
            )
          end
          sch_map = sch_map.set(col, ty)
        end

        sched = Toml.obj_str(tbl, "schedule")
        case sched
          Some(expr):
            _pc = try Cron.parse(expr).map_error(
              fn(e) ValidationError(reason: "source '#{skey}' schedule error: #{e}") end
            )
          None: Unit
        end

        grp = (Toml.obj_str(tbl, "group") or "ingest").trim
        desc = (Toml.obj_str(tbl, "description") or "").trim
        own = (Toml.obj_str(tbl, "owner") or "").trim
        db_opt = opt_nonempty(Toml.obj_str(tbl, "db"))
        tags = Toml.obj_str_list(tbl, "tags")
        retries = Toml.obj_int(tbl, "retries") or 0
        tsec = parse_timeout_sec(tbl)
        raw_sig = Json.Object(tbl).to_text

        sdef = SourceDef(
          key: skey,
          connector: conn,
          description: desc,
          owner: own,
          group: grp,
          url: url_opt,
          path: path_opt,
          format: fmt,
          records_path: opt_nonempty(Toml.obj_str(tbl, "records_path")),
          headers: hdrs,
          pagination: pag,
          page_param: page_param,
          next_cursor_path: opt_nonempty(Toml.obj_str(tbl, "next_cursor_path")),
          cursor_param: opt_nonempty(Toml.obj_str(tbl, "cursor_param")),
          max_pages: max_pages,
          source_uri: src_uri_opt,
          source_db: src_db_opt,
          source_table: src_tbl_opt,
          source_query: src_query_opt,
          db: db_opt,
          target_table: target_tbl,
          quarantine_table: quarantine_tbl,
          write_mode: wmode,
          primary_key: pk_opt,
          cursor_field: cf_opt,
          drift_policy: drift,
          schema: sch_map,
          schedule: sched,
          tags: tags,
          retries: retries,
          timeout_sec: tsec,
          raw_toml_sig: raw_sig
        )
        out_sources = out_sources.append(sdef)

        synth_assets = synth_assets.append(
          AssetDef(
            key: skey,
            group: grp,
            description: desc,
            owner: own,
            kind: SourceAsset(source_key: skey, connector: conn),
            deps: Toml.obj_str_list(tbl, "deps").map(fn(d) d.trim end).filter(
              fn(d) not d.empty? end
            ).unique,
            partitions: None,
            schedule: sched,
            materialization: if wmode == "view": View else: Table,
            export_parquet: None,
            target_table: Some(target_tbl),
            db: db_opt,
            checks: parse_asset_checks(tbl),
            guards: parse_guardrails(tbl),
            artifacts: Toml.obj_str_list(tbl, "artifacts"),
            retries: retries,
            retry_backoff_sec: Toml.obj_int(tbl, "retry_backoff_sec") or 10,
            timeout_sec: tsec,
            concurrency_key: Toml.obj_str(tbl, "concurrency_key"),
            tags: tags,
            raw_toml_sig: raw_sig
          )
        )
      Json.Null | Json.Boolean(_) | Json.Number(_) | Json.String(_) | Json.Array(_): Unit
    end
  end

  Ok((out_sources.sort_by(fn(s) s.key end), synth_assets, secret_vars.unique))
end

fn parse_metrics(doc: Map(Text, Json), assets: List(AssetDef)) : Result(List(MetricDef), ConfigError)
  by_asset = assets.map(fn(a) (a.key, a) end).to_map
  var out = []
  for (mkey, mval) in Toml.obj_table(doc, "metric").entries
    case mval
      Json.Object(tbl):
        asset_key = (Toml.obj_str(tbl, "asset") or "").trim
        asset_def = try (by_asset.get(asset_key)).or_fail(
          ValidationError(reason: "metric '#{mkey}' references unknown asset '#{asset_key}'")
        )
        measure = (Toml.obj_str(tbl, "measure") or "count").trim.ascii_lowercase
        if not ["count", "count_distinct", "sum", "avg", "min", "max", "expr"].contains?(measure)
          return Error(
            ValidationError(reason: "metric '#{mkey}' has unknown measure '#{measure}'")
          )
        end
        col_opt = case Toml.obj_str(tbl, "column")
          Some(c) if not c.trim.empty?: Some(c.trim)
          Some(_) | None: None
        end
        expr_opt = case Toml.obj_str(tbl, "expr")
          Some(ex) if not ex.trim.empty?: Some(ex.trim)
          Some(_) | None: None
        end
        if ["count_distinct", "sum", "avg", "min", "max"].contains?(measure) and col_opt is None
          return Error(
            ValidationError(reason: "metric '#{mkey}' measure '#{measure}' requires non-empty column")
          )
        end
        if measure == "expr" and expr_opt is None
          return Error(ValidationError(reason: "metric '#{mkey}' measure 'expr' requires expr"))
        end
        case col_opt
          Some(c):
            if not valid_sql_ident?(c)
              return Error(
                ValidationError(reason: "metric '#{mkey}' has invalid SQL identifier column '#{c}'")
              )
            end
          None: Unit
        end
        td_opt = case Toml.obj_str(tbl, "time_dimension")
          Some(td) if not td.trim.empty?:
            if not valid_sql_ident?(td)
              return Error(
                ValidationError(
                  reason: "metric '#{mkey}' has invalid SQL identifier time_dimension '#{td}'"
                )
              )
            end
            Some(td.trim)
          Some(_) | None: None
        end
        dims = Toml.obj_str_list(tbl, "dimensions").map(fn(d) d.trim end).filter(
          fn(d) not d.empty? end
        ).unique
        for d in dims
          if not valid_sql_ident?(d)
            return Error(
              ValidationError(reason: "metric '#{mkey}' has invalid SQL identifier dimension '#{d}'")
            )
          end
        end
        fmt = (Toml.obj_str(tbl, "format") or "number").trim.ascii_lowercase
        if not ["number", "percent", "currency", "decimal"].contains?(fmt)
          return Error(
            ValidationError(reason: "metric '#{mkey}' has unsupported format '#{fmt}'")
          )
        end
        min_gs_raw = Toml.obj_int(tbl, "min_group_size") or 0
        min_gs = if min_gs_raw < 0: 0 else: min_gs_raw
        lbl = case Toml.obj_str(tbl, "label")
          Some(l) if not l.trim.empty?: l.trim
          Some(_) | None: mkey
        end
        own = case Toml.obj_str(tbl, "owner")
          Some(o) if not o.trim.empty?: o.trim
          Some(_) | None: asset_def.owner
        end
        ptags = Toml.obj_str_list(tbl, "privacy_tags")
        out = out.append(
          MetricDef(
            key: mkey,
            asset: asset_key,
            label: lbl,
            description: (Toml.obj_str(tbl, "description") or "").trim,
            measure: measure,
            column: col_opt,
            expr: expr_opt,
            format: fmt,
            dimensions: dims,
            time_dimension: td_opt,
            min_group_size: min_gs,
            privacy_tags: ptags,
            certified: Toml.obj_bool(tbl, "certified") or true,
            owner: own
          )
        )
      Json.Null | Json.Boolean(_) | Json.Number(_) | Json.String(_) | Json.Array(_): Unit
    end
  end
  Ok(out.sort_by(fn(mt) mt.key end))
end

fn parse_range_bound(ckey: Text, col: Text, s_raw: Text, side: Text) : Result(Option(Float), ConfigError)
  s = s_raw.trim
  return Ok(None) if s.empty?
  case s.to_float
    Some(f) if not f.nan? and not f.infinite?: Ok(Some(f))
    Some(_) | None:
      Error(
        ValidationError(
          reason: "contract '#{ckey}' range '#{col}' has invalid #{side} bound '#{s}'"
        )
      )
  end
end

fn parse_range_rule(ckey: Text, col: Text, raw: Text) : Result(RangeRule, ConfigError)
  parts = raw.trim.split("..")
  if parts.size != 2
    return Error(
      ValidationError(
        reason: "contract '#{ckey}' range '#{col}' = '#{raw}' must use 'min..max' syntax"
      )
    )
  end
  lo_opt = try parse_range_bound(ckey, col, parts.get(0) or "", "min")
  hi_opt = try parse_range_bound(ckey, col, parts.get(1) or "", "max")
  if lo_opt is None and hi_opt is None
    return Error(
      ValidationError(reason: "contract '#{ckey}' range '#{col}' must specify at least one bound")
    )
  end
  case (lo_opt, hi_opt)
    (Some(lo), Some(hi)) if lo > hi:
      return Error(
        ValidationError(
          reason: "contract '#{ckey}' range '#{col}' has min (#{lo}) > max (#{hi})"
        )
      )
    (_, _): Unit
  end
  Ok(RangeRule(column: col, min_val: lo_opt, max_val: hi_opt, raw: raw.trim))
end

fn parse_contracts(doc: Map(Text, Json), assets: List(AssetDef)) : Result(List(ContractDef), ConfigError)
  by_asset = assets.map(fn(a) (a.key, a) end).to_map
  var out = []
  for (ckey, cval) in Toml.obj_table(doc, "contract").entries
    case cval
      Json.Object(tbl):
        asset_key = (Toml.obj_str(tbl, "asset") or "").trim
        asset_def = try (by_asset.get(asset_key)).or_fail(
          ValidationError(reason: "contract '#{ckey}' references unknown asset '#{asset_key}'")
        )
        sev = (Toml.obj_str(tbl, "severity") or "block").trim.ascii_lowercase
        if not ["block", "warn"].contains?(sev)
          return Error(
            ValidationError(reason: "contract '#{ckey}' severity must be 'block' or 'warn'")
          )
        end
        sla_raw_opt = opt_nonempty(Toml.obj_str(tbl, "freshness_sla"))
        sla_sec_opt = case sla_raw_opt
          Some(sr):
            case parse_duration_sec(sr)
              Some(sec) if sec > 0: Some(sec)
              Some(_) | None:
                return Error(
                  ValidationError(
                    reason: "contract '#{ckey}' has invalid positive duration freshness_sla '#{sr}'"
                  )
                )
            end
          None: None
        end
        min_r = Toml.obj_int(tbl, "min_rows")
        max_r = Toml.obj_int(tbl, "max_rows")
        case min_r
          Some(n) if n < 0:
            return Error(ValidationError(reason: "contract '#{ckey}' min_rows must be >= 0"))
          Some(_) | None: Unit
        end
        case max_r
          Some(n) if n < 0:
            return Error(ValidationError(reason: "contract '#{ckey}' max_rows must be >= 0"))
          Some(_) | None: Unit
        end
        case (min_r, max_r)
          (Some(lo), Some(hi)) if lo > hi:
            return Error(ValidationError(reason: "contract '#{ckey}' has min_rows > max_rows"))
          (_, _): Unit
        end

        not_null = Toml.obj_str_list(tbl, "not_null").map(fn(c) c.trim end).filter(
          fn(c) not c.empty? end
        ).unique
        for c in not_null
          if not valid_sql_ident?(c)
            return Error(
              ValidationError(reason: "contract '#{ckey}' not_null has invalid column '#{c}'")
            )
          end
        end

        var uniq_keys = []
        for raw_u in Toml.obj_str_list(tbl, "unique")
          cols = raw_u.split(",").map(fn(c) c.trim end).filter(fn(c) not c.empty? end).unique
          if cols.empty?
            return Error(ValidationError(reason: "contract '#{ckey}' unique rule cannot be empty"))
          end
          for c in cols
            if not valid_sql_ident?(c)
              return Error(
                ValidationError(reason: "contract '#{ckey}' unique has invalid column '#{c}'")
              )
            end
          end
          uniq_keys = uniq_keys.append(cols)
        end

        var acc_map = {}
        for (col_raw, vals_j) in Toml.obj_table(tbl, "accepted_values").entries
          col = col_raw.trim
          if not valid_sql_ident?(col)
            return Error(
              ValidationError(
                reason: "contract '#{ckey}' accepted_values has invalid column '#{col}'"
              )
            )
          end
          allowed = case vals_j
            Json.Array(items):
              var xs = []
              for it in items
                case it
                  Json.String(s): xs = xs.append(s)
                  Json.Number(_): xs = xs.append(it.to_text)
                  Json.Boolean(b): xs = xs.append(if b: "true" else: "false")
                  Json.Null | Json.Array(_) | Json.Object(_):
                    return Error(
                      ValidationError(
                        reason: "contract '#{ckey}' accepted_values['#{col}'] entries must be scalars"
                      )
                    )
                end
              end
              xs.unique
            Json.Null | Json.Boolean(_) | Json.Number(_) | Json.String(_) | Json.Object(_):
              return Error(
                ValidationError(
                  reason: "contract '#{ckey}' accepted_values['#{col}'] must be a list"
                )
              )
          end
          if allowed.empty?
            return Error(
              ValidationError(
                reason: "contract '#{ckey}' accepted_values['#{col}'] cannot be empty"
              )
            )
          end
          acc_map = acc_map.set(col, allowed)
        end

        var ranges = []
        for (col_raw, rng_raw) in Toml.obj_str_map(tbl, "range").entries
          col = col_raw.trim
          if not valid_sql_ident?(col)
            return Error(
              ValidationError(reason: "contract '#{ckey}' range has invalid column '#{col}'")
            )
          end
          rule = try parse_range_rule(ckey, col, rng_raw)
          ranges = ranges.append(rule)
        end
        ranges = ranges.sort_by(fn(r) r.column end)

        var sch_map = {}
        for (col_raw, ty_raw) in Toml.obj_str_map(tbl, "schema").entries
          col = col_raw.trim
          ty = ty_raw.trim.ascii_lowercase
          if not valid_sql_ident?(col)
            return Error(
              ValidationError(reason: "contract '#{ckey}' schema has invalid column '#{col}'")
            )
          end
          if not ["int", "float", "bool", "text", "json"].contains?(ty)
            return Error(
              ValidationError(
                reason: "contract '#{ckey}' column '#{col}' has unsupported schema type '#{ty}'"
              )
            )
          end
          sch_map = sch_map.set(col, ty)
        end

        own = case Toml.obj_str(tbl, "owner")
          Some(o) if not o.trim.empty?: o.trim
          Some(_) | None: asset_def.owner
        end
        consumers = Toml.obj_str_list(tbl, "consumers").map(fn(c) c.trim end).filter(
          fn(c) not c.empty? end
        ).unique
        tags = Toml.obj_str_list(tbl, "tags").map(fn(t) t.trim end).filter(fn(t) not t.empty? end).unique
        out = out.append(
          ContractDef(
            key: ckey,
            asset: asset_key,
            description: (Toml.obj_str(tbl, "description") or "").trim,
            owner: own,
            consumers: consumers,
            severity: sev,
            freshness_sla_sec: sla_sec_opt,
            freshness_sla_raw: sla_raw_opt,
            min_rows: min_r,
            max_rows: max_r,
            not_null: not_null,
            unique_keys: uniq_keys,
            accepted_values: acc_map,
            ranges: ranges,
            schema: sch_map,
            tags: tags
          )
        )
      Json.Null | Json.Boolean(_) | Json.Number(_) | Json.String(_) | Json.Array(_): Unit
    end
  end
  Ok(out.sort_by(fn(c) c.key end))
end

## Parses a single TOML string directly (primarily for unit tests and in-memory manifests).
fn parse_manifest_text(src: Text, host_env: Env) : Result(Manifest, ConfigError)
  doc = try Toml.parse(src).map_error(fn(e) TomlSyntaxError(path: "danaflow.toml", error: e) end)
  proj_tbl = Toml.obj_table(doc, "project")
  proj = ProjectConfig(
    name: (Toml.obj_str(proj_tbl, "name") or "danaflow-project").trim,
    policy: Toml.obj_str(proj_tbl, "policy"),
    schema_lock: Toml.obj_str(proj_tbl, "schema_lock"),
    default_env: (Toml.obj_str(proj_tbl, "default_env") or "local").trim,
    include: Toml.obj_str_list(proj_tbl, "include"),
    secret_env_vars: Toml.obj_str_list(proj_tbl, "secret_env_vars"),
    dana_bin: (Toml.obj_str(proj_tbl, "dana_bin") or "dana").trim,
    max_parallel: Toml.obj_int(proj_tbl, "max_parallel") or 4
  )

  var envs = {}
  var discovered = proj.secret_env_vars
  for (ek, ev) in Toml.obj_table(doc, "env").entries
    case ev
      Json.Object(etbl):
        (ep, sv) = parse_env_profile(ek, etbl, host_env)
        envs = envs.set(ek, ep)
        discovered = discovered.concat(sv)
      Json.Null | Json.Boolean(_) | Json.Number(_) | Json.String(_) | Json.Array(_): Unit
    end
  end

  var parts = {}
  for (pk, pv) in Toml.obj_table(doc, "partitions").entries
    case pv
      Json.Object(ptbl):
        pdef = try parse_partition_def(pk, ptbl)
        parts = parts.set(pk, pdef)
      Json.Null | Json.Boolean(_) | Json.Number(_) | Json.String(_) | Json.Array(_): Unit
    end
  end

  var assets = []
  for (ak, av) in Toml.obj_table(doc, "asset").entries
    case av
      Json.Object(atbl):
        (adef, avars) = try parse_asset(ak, atbl, host_env)
        discovered = discovered.concat(avars)
        case adef.partitions
          Some(pname):
            if not parts.has?(pname)
              return Error(
                ValidationError(reason: "asset '#{ak}' references undefined partition '#{pname}'")
              )
            end
          None: Unit
        end
        assets = assets.append(adef)
      Json.Null | Json.Boolean(_) | Json.Number(_) | Json.String(_) | Json.Array(_): Unit
    end
  end

  (sources, src_assets, src_secrets) = try parse_sources(
    doc,
    host_env,
    assets.map(fn(a) a.key end)
  )
  discovered = discovered.concat(src_secrets)
  sorted_assets = assets.concat(src_assets).sort_by(fn(a) a.key end)
  metrics = try parse_metrics(doc, sorted_assets)
  contracts = try parse_contracts(doc, sorted_assets)
  rbac_tbl = Toml.obj_table(doc, "rbac")
  rbac_roles_tbl = Toml.obj_table(rbac_tbl, "role")
  var role_ceilings = {}
  for (rk, rv) in rbac_roles_tbl.entries
    clean_rk = rk.trim.ascii_lowercase
    if not ["viewer", "analyst", "operator", "admin"].contains?(clean_rk)
      return Error(
        ValidationError(
          reason: "invalid [rbac.role.#{rk}] (must be viewer, analyst, operator, or admin)"
        )
      )
    end
    case rv
      Json.Object(rtbl):
        min_k = Toml.obj_int(rtbl, "min_group_size")
        case min_k
          Some(n) if n < 1:
            return Error(
              ValidationError(reason: "rbac.role.#{clean_rk}.min_group_size must be >= 1")
            )
          Some(_) | None: Unit
        end
        ov = RoleCeilingOverride(
          allow_tags: Toml.obj_str_list(rtbl, "allow_tags").map(fn(t) t.trim.ascii_lowercase end).filter(
            fn(t) not t.empty? end
          ).unique,
          min_group_size: min_k,
          allow_export_paths: Toml.obj_str_list(rtbl, "allow_export_paths").map(fn(p) p.trim end).filter(
            fn(p) not p.empty? end
          ).unique
        )
        role_ceilings = role_ceilings.set(clean_rk, ov)
      Json.Null | Json.Boolean(_) | Json.Number(_) | Json.String(_) | Json.Array(_): Unit
    end
  end
  Ok(
    Manifest(
      root_path: "danaflow.toml",
      project: proj,
      envs: envs,
      partitions: parts,
      assets: sorted_assets,
      sources: sources,
      sensors: parse_sensors(doc),
      metrics: metrics,
      contracts: contracts,
      role_ceilings: role_ceilings,
      discovered_secret_vars: discovered.unique
    )
  )
end

## Loads `toml_path` plus all `project.include` asset fragments via confined `ReadFiles`.
fn load_manifest(rf: ReadFiles, toml_path: Text, host_env: Env) : Result(Manifest, ConfigError)
  raw = try rf.read_text(toml_path).map_error(
    fn(e) FileReadError(path: toml_path, reason: "#{e}") end
  )
  base_doc = try Toml.parse(raw).map_error(fn(e) TomlSyntaxError(path: toml_path, error: e) end)
  proj_tbl = Toml.obj_table(base_doc, "project")
  includes = Toml.obj_str_list(proj_tbl, "include")
  inc_files = expand_include_paths(rf, parent_dir(toml_path), includes)

  var combined_src = raw
  for inc in inc_files
    frag = try rf.read_text(inc).map_error(fn(e) FileReadError(path: inc, reason: "#{e}") end)
    # Validate each include file individually for exact error file:line
    _check = try Toml.parse(frag).map_error(fn(e) TomlSyntaxError(path: inc, error: e) end)
    combined_src = "#{combined_src}\n\n#{frag}"
  end
  m = try parse_manifest_text(combined_src, host_env)
  Ok(
    Manifest(
      root_path: toml_path,
      project: m.project,
      envs: m.envs,
      partitions: m.partitions,
      assets: m.assets,
      sources: m.sources,
      sensors: m.sensors,
      metrics: m.metrics,
      contracts: m.contracts,
      role_ceilings: m.role_ceilings,
      discovered_secret_vars: m.discovered_secret_vars
    )
  )
end

## Returns the selected `EnvProfile`, falling back cleanly to a minimal default profile.
fn active_env_profile(m: Manifest, env_name: Text) : EnvProfile
  key = if env_name.trim.empty?: m.project.default_env else: env_name.trim
  case m.envs.get(key)
    Some(p): p
    None:
      EnvProfile(
        name: key,
        wrapper: [],
        db_bindings: {},
        env_vars: {},
        alert_webhook: None,
        virtual_env: "prod",
        auth_mode: "off"
      )
  end
end

## Returns CLI `--db Name=URI` bindings for the selected environment profile.
fn resolve_db_bindings(m: Manifest, env_name: Text) : Map(Text, Text)
  active_env_profile(m, env_name).db_bindings
end

## Returns command wrapper arguments (e.g. `["fnox", "exec", "--"]`) for `env_name`.
fn resolve_wrapper(m: Manifest, env_name: Text) : List(Text)
  active_env_profile(m, env_name).wrapper
end

fn sanitize_key(raw: Text) : Text
  var out = []
  for ch in raw.trim.ascii_lowercase.chars
    if ch.ascii_letter? or ch.ascii_digit? or ch == '_'
      out = out.append(ch.to_text)
    else if ch == '-' or ch == '.' or ch == ' '
      out = out.append("_")
    end
  end
  res = out.join("")
  if res.empty?: "asset" else: res
end

## Converts an existing `runkeel.toml` manifest into a starter `danaflow.toml`.
fn import_runkeel_toml(src: Text) : Result(Text, ConfigError)
  doc = try Toml.parse(src).map_error(fn(e) TomlSyntaxError(path: "runkeel.toml", error: e) end)
  var lines = [
    "[project]",
    "name = \"imported-runkeel-project\"",
    "default_env = \"local\"",
    "max_parallel = 4",
    ""
  ]
  step_map = Toml.obj_table(doc, "step")
  steps_map = if step_map.empty?: Toml.obj_table(doc, "tasks") else: step_map
  for (sk, sv) in steps_map.entries
    case sv
      Json.Object(tbl):
        key = sanitize_key(sk)
        cmd_raw = case Toml.obj_str(tbl, "cmd")
          Some(c): c
          None: Toml.obj_str(tbl, "command") or "echo #{sk}"
        end
        cmd = cmd_raw.trim
        deps = Toml.obj_str_list(tbl, "deps").concat(Toml.obj_str_list(tbl, "depends_on"))
          .map(sanitize_key)
          .unique
        deps_lit = deps.map(fn(d) "\"#{d}\"" end).join(", ")
        lines = lines.append("[asset.#{key}]")
        lines = lines.append("group = \"imported\"")
        lines = lines.append("cmd = #{Json.String(cmd).to_text}")
        if not deps.empty?
          lines = lines.append("deps = [#{deps_lit}]")
        end
        lines = lines.append("")
      Json.Null | Json.Boolean(_) | Json.Number(_) | Json.String(_) | Json.Array(_): Unit
    end
  end
  Ok(lines.join("\n"))
end

## Converts a dbt `manifest.json` string into a starter `danaflow.toml`.
fn import_dbt_manifest(manifest_json: Text) : Result(Text, ConfigError)
  parsed = try Json.parse(manifest_json).map_error(
    fn(e) ValidationError(reason: "invalid dbt manifest.json: #{e}") end
  )
  nodes_map = case parsed.get("nodes") or Json.Null
    Json.Object(m): m
    Json.Null | Json.Boolean(_) | Json.Number(_) | Json.String(_) | Json.Array(_):
      return Error(ValidationError(reason: "dbt manifest.json missing 'nodes' object"))
  end
  var lines = [
    "[project]",
    "name = \"imported-dbt-project\"",
    "default_env = \"local\"",
    "max_parallel = 4",
    ""
  ]
  for (_nid, nval) in nodes_map.entries
    rtype = nval.text_at("resource_type") or ""
    if rtype == "model" or rtype == "snapshot"
      name = sanitize_key(nval.text_at("name") or "model")
      orig_path = nval.text_at("original_file_path") or "models/#{name}.sql"
      mat_raw = nval.text_at("config.materialized") or "view"
      mat = if mat_raw == "table" or mat_raw == "view": mat_raw else: "table"
      var dep_keys = []
      for dnode in nval.list_at("depends_on.nodes") or []
        case dnode
          Json.String(ds):
            last_seg = ds.split(".").last or ""
            if not last_seg.empty?
              dep_keys = dep_keys.append(sanitize_key(last_seg))
            end
          Json.Null | Json.Boolean(_) | Json.Number(_) | Json.Array(_) | Json.Object(_): Unit
        end
      end
      deps_lit = dep_keys.unique.map(fn(d) "\"#{d}\"" end).join(", ")
      lines = lines.append("[asset.#{name}]")
      lines = lines.append("group = #{Json.String(rtype).to_text}")
      lines = lines.append("sql = #{Json.String(orig_path).to_text}")
      lines = lines.append("materialization = #{Json.String(mat).to_text}")
      if not dep_keys.empty?
        lines = lines.append("deps = [#{deps_lit}]")
      end
      lines = lines.append("checks = [{ name = \"sqlkeel_check\", kind = \"sqlkeel\", blocking = true }]")
      lines = lines.append("")
    end
  end
  Ok(lines.join("\n"))
end

## Scans confined `.dana` and `.sql` files in `rf` to scaffold a starter `danaflow.toml`.
fn scan_project_toml(rf: ReadFiles, project_name: Text) : Text
  pname = if project_name.trim.empty?: "danaflow-app" else: project_name.trim
  var lines = [
    "[project]",
    "name = #{Json.String(pname).to_text}",
    "default_env = \"local\"",
    "max_parallel = 4"
  ]
  if rf.exists?("dana/dana.policy")
    lines = lines.append("policy = \"dana/dana.policy\"")
  end
  lines = lines.concat(["", "[env.local]", "virtual_env = \"prod\"", "auth = \"off\"", ""])
  case rf.walk(".")
    Ok(entries):
      for ent in entries
        if ent.kind == File
          if ent.name.ends_with?(".dana")
            base = (ent.name.split("/").last or ent.name).drop_suffix(".dana") or "dana_asset"
            key = sanitize_key(base)
            lines = lines.concat([
              "[asset.#{key}]",
              "group = \"dana\"",
              "dana = #{Json.String(ent.name).to_text}",
              "checks = [{ name = \"dana_tests\", kind = \"dana_test\", blocking = true }]",
              ""
            ])
          else if ent.name.ends_with?(".sql")
            base = (ent.name.split("/").last or ent.name).drop_suffix(".sql") or "sql_asset"
            key = sanitize_key(base)
            lines = lines.concat([
              "[asset.#{key}]",
              "group = \"sql\"",
              "sql = #{Json.String(ent.name).to_text}",
              "materialization = \"view\"",
              "checks = [{ name = \"sqlkeel_check\", kind = \"sqlkeel\", blocking = true }]",
              ""
            ])
          end
        end
      end
    Error(_): Unit
  end
  lines.join("\n")
end

test "load_manifest handles includes, env expansion, runkeel/dbt import, and scan"
  files = Files.in_memory({
    "danaflow.toml": """
      [project]
      name = "wts-lake"
      include = ["assets/*.toml"]
      secret_env_vars = ["DATABASE_URL"]

      [env.local]
      wrapper = ["fnox", "exec", "--"]
      db = { WtsLake = "$DATABASE_URL" }
      alert_webhook = "${SLACK_WEBHOOK}"
      """,
    "assets/retention.toml": """
      [partitions.term]
      kind = "static"
      values = ["2025FA", "2026SP", "2026FA"]

      [asset.retention_panel]
      group = "ml"
      dana = "dana/retention_ml_panel.dana"
      partitions = "term"
      schedule = "0 3 * * *"
      min_rows = 50
      """
  })
  host_env = Env.of({
    "DATABASE_URL": "postgresql://ro:pass123@localhost:5432/wts",
    "SLACK_WEBHOOK": "https://hooks.slack.com/services/T/B/X"
  })
  m = case load_manifest(files.read_only, "danaflow.toml", host_env)
    Ok(v): v
    Error(_): stop "manifest"
  end
  assert m.project.name == "wts-lake"
  assert m.assets.size == 1
  assert resolve_wrapper(m, "local") == ["fnox", "exec", "--"]
  assert resolve_db_bindings(m, "local").get("WtsLake") ==
    Some("postgresql://ro:pass123@localhost:5432/wts")
  assert m.discovered_secret_vars.contains?("SLACK_WEBHOOK")

  rk = """
    [step.fetch]
    cmd = "fetchkeel fetch"

    [step.load]
    cmd = "loadkeel load"
    deps = ["fetch"]
    """
  conv = case import_runkeel_toml(rk)
    Ok(v): v
    Error(_): stop "runkeel"
  end
  assert conv.contains?("[asset.fetch]")
  assert conv.contains?("deps = [\"fetch\"]")

  dbt = "{\"nodes\":{\"model.pkg.stg_users\":{\"resource_type\":\"model\",\"name\":\"stg_users\",\"original_file_path\":\"models/stg_users.sql\",\"config\":{\"materialized\":\"table\"},\"depends_on\":{\"nodes\":[\"source.pkg.raw_users\"]}}}}"
  dconv = case import_dbt_manifest(dbt)
    Ok(v): v
    Error(_): stop "dbt"
  end
  assert dconv.contains?("[asset.stg_users]")
  assert dconv.contains?("materialization = \"table\"")

  # Metric validation & rejection tests
  m_with_metrics = case parse_manifest_text(
    """
    [project]
    name = "metrics-test"

    [asset.stg_enroll]
    sql = "sql/stg_enroll.sql"
    owner = "ir-team"

    [metric.avg_gpa]
    asset = "stg_enroll"
    label = "Average GPA"
    measure = "avg"
    column = "gpa"
    format = "decimal"
    dimensions = ["term", "department"]
    time_dimension = "term"
    min_group_size = 10
    privacy_tags = ["ferpa"]
    """,
    Env.of({})
  )
    Ok(v): v
    Error(_): stop "metric manifest"
  end
  assert m_with_metrics.metrics.size == 1
  mt = m_with_metrics.metrics.first or stop "mt"
  assert mt.key == "avg_gpa"
  assert mt.min_group_size == 10
  assert mt.owner == "ir-team"

  bad_asset = parse_manifest_text(
    """
    [project]
    name = "bad"
    [asset.a]
    cmd = "true"
    [metric.m]
    asset = "missing"
    measure = "count"
    """,
    Env.of({})
  )
  assert bad_asset is Error(_)

  bad_dim = parse_manifest_text(
    """
    [project]
    name = "bad2"
    [asset.a]
    cmd = "true"
    [metric.m]
    asset = "a"
    measure = "count"
    dimensions = ["term; DROP TABLE a"]
    """,
    Env.of({})
  )
  assert bad_dim is Error(_)

  # Declarative [source.*] parsing, secret discovery, DAG synthesis, and rejections
  m_with_sources = case parse_manifest_text(
    """
    [project]
    name = "sources-test"

    [source.api_events]
    kind = "rest"
    url = "https://api.example.test/events"
    headers = { Authorization = "Bearer ${API_KEY}" }
    pagination = "cursor"
    next_cursor_path = "meta.next"
    write_mode = "merge"
    primary_key = "id"
    cursor_field = "updated_at"
    drift_policy = "quarantine"
    schema = { id = "text", updated_at = "text", amount = "float" }

    [source.raw_csv]
    kind = "file"
    path = "data/items.csv"
    drift_policy = "strict"

    [source.pg_replica]
    kind = "sql"
    source_uri = "sqlite://src.db"
    source_table = "public.orders"
    write_mode = "append"
    drift_policy = "evolve"

    [asset.clean_events]
    sql = "sql/clean_events.sql"
    deps = ["api_events"]

    [metric.event_total]
    asset = "api_events"
    measure = "count"
    """,
    Env.of({"API_KEY": "super-secret-token"})
  )
    Ok(v): v
    Error(_): stop "sources manifest"
  end
  assert m_with_sources.sources.size == 3
  assert m_with_sources.assets.size == 4
  assert m_with_sources.metrics.size == 1
  assert m_with_sources.discovered_secret_vars.contains?("API_KEY")
  s_api = m_with_sources.sources.find(fn(s) s.key == "api_events" end) or stop "api_events"
  assert (s_api.headers.get("Authorization") or "") == "Bearer super-secret-token"
  assert s_api.quarantine_table == "api_events__quarantine"

  assert parse_manifest_text(
    "[source.bad_kind]\nkind = \"kafka\"\nurl = \"https://example.com\"\n",
    Env.of({})
  ) is Error(_)

  assert parse_manifest_text(
    "[source.bad_merge]\nkind = \"file\"\npath = \"x.csv\"\nwrite_mode = \"merge\"\n",
    Env.of({})
  ) is Error(_)

  assert parse_manifest_text(
    "[source.bad_drift]\nkind = \"file\"\npath = \"x.csv\"\ndrift_policy = \"ignore\"\n",
    Env.of({})
  ) is Error(_)

  assert parse_manifest_text(
    "[asset.dup]\ncmd = \"true\"\n[source.dup]\nkind = \"file\"\npath = \"x.csv\"\n",
    Env.of({})
  ) is Error(_)

  # Declarative [contract.*] parsing, SLA duration, composite uniqueness, range rules, and rejections
  m_with_contracts = case parse_manifest_text(
    """
    [project]
    name = "contracts-test"

    [asset.stg_orders]
    sql = "sql/stg_orders.sql"
    owner = "commerce-eng"

    [contract.stg_orders_sla]
    asset = "stg_orders"
    consumers = ["revops", "finance-bi"]
    severity = "block"
    freshness_sla = "6h"
    min_rows = 10
    max_rows = 100000
    not_null = ["order_id", "amount"]
    unique = ["order_id", "tenant_id,external_id"]
    accepted_values = { status = ["paid", "refunded"] }
    range = { amount = "0.01..99999.0" }
    schema = { order_id = "text", amount = "float", status = "text" }
    tags = ["sox"]
    """,
    Env.of({})
  )
    Ok(v): v
    Error(_): stop "contracts manifest"
  end
  assert m_with_contracts.contracts.size == 1
  c_ord = m_with_contracts.contracts.first or stop "contract"
  assert c_ord.owner == "commerce-eng"
  assert c_ord.freshness_sla_sec == Some(21600)
  assert c_ord.unique_keys == [["order_id"], ["tenant_id", "external_id"]]
  assert (c_ord.accepted_values.get("status") or []) == ["paid", "refunded"]
  assert c_ord.ranges.size == 1
  r0 = c_ord.ranges.first or stop "range"
  assert r0.column == "amount"
  assert r0.min_val == Some(0.01)
  assert r0.max_val == Some(99999.0)

  assert parse_manifest_text(
    "[contract.missing_asset]\nasset = \"nope\"\n",
    Env.of({})
  ) is Error(_)
  assert parse_manifest_text(
    "[asset.a]\ncmd = \"true\"\n[contract.bad_sev]\nasset = \"a\"\nseverity = \"ignore\"\n",
    Env.of({})
  ) is Error(_)
  assert parse_manifest_text(
    "[asset.a]\ncmd = \"true\"\n[contract.bad_range]\nasset = \"a\"\nrange = { gpa = \"4.0..0.0\" }\n",
    Env.of({})
  ) is Error(_)
  assert parse_manifest_text(
    "[asset.a]\ncmd = \"true\"\n[contract.bad_ident]\nasset = \"a\"\nnot_null = [\"col; DROP TABLE a\"]\n",
    Env.of({})
  ) is Error(_)

  # DuckDB & Parquet materialization, export_parquet, and zero-copy [source.*] Parquet view
  m_duck = case parse_manifest_text(
    """
    [project]
    name = "lakehouse-test"

    [env.local]
    db = { Lake = "duckdb://.danaflow/lake.duckdb" }

    [source.ext_events]
    kind = "parquet"
    path = "s3://$LAKE_BUCKET/events/*.parquet"
    write_mode = "view"
    db = "Lake"

    [asset.mart_kpis]
    sql = "sql/mart_kpis.sql"
    dialect = "duckdb"
    db = "Lake"
    materialization = "parquet"
    parquet_path = ".danaflow/lake/mart_kpis"
    parquet_partition_by = ["term", "department"]
    parquet_compression = "zstd"
    export_parquet = "exports/mart_kpis.parquet"
    deps = ["ext_events"]
    """,
    Env.of({"LAKE_BUCKET": "acme-lake"})
  )
    Ok(v): v
    Error(_ce): stop "duckdb manifest failed"
  end
  assert m_duck.sources.size == 1
  s_ext = m_duck.sources.first or stop "ext_events"
  assert s_ext.connector == "parquet"
  assert s_ext.format == "parquet"
  assert s_ext.write_mode == "view"
  assert s_ext.path == Some("s3://acme-lake/events/*.parquet")
  assert m_duck.discovered_secret_vars.contains?("LAKE_BUCKET")
  a_mk = m_duck.assets.find(fn(a) a.key == "mart_kpis" end) or stop "mart_kpis"
  assert materialization_tag(a_mk.materialization) == "parquet"
  assert a_mk.export_parquet == Some("exports/mart_kpis.parquet")
  case a_mk.materialization
    Parquet(path: pq_p, partition_by: pq_parts, compression: pq_c):
      assert pq_p == Some(".danaflow/lake/mart_kpis")
      assert pq_parts == ["term", "department"]
      assert pq_c == "zstd"
    External | View | Table | IncrementalTime(time_column: _, lookback_days: _, unique_key: _) | IncrementalKey(
      unique_key: _
    ) | Scd2(unique_key: _, updated_at: _):
      stop "expected Parquet materialization"
  end
  assert parse_manifest_text(
    "[asset.a]\nsql = \"a.sql\"\nmaterialization = \"parquet\"\nparquet_compression = \"lz4\"\n",
    Env.of({})
  ) is Error(_)
  assert parse_manifest_text(
    "[source.s]\nkind = \"rest\"\nurl = \"https://example.com\"\nwrite_mode = \"view\"\n",
    Env.of({})
  ) is Error(_)

  m_src_deps = case parse_manifest_text(
    """
    [project]
    name = "source-deps-test"

    [asset.produce_parquet]
    cmd = "echo ok"

    [source.parquet_view]
    kind = "parquet"
    path = ".danaflow/out.parquet"
    write_mode = "view"
    deps = ["produce_parquet"]
    """,
    Env.of({})
  )
    Ok(v): v
    Error(_ce): stop "source deps test failed"
  end
  a_pv = m_src_deps.assets.find(fn(a) a.key == "parquet_view" end) or stop "parquet_view"
  assert a_pv.deps == ["produce_parquet"]

  # Role privacy ceilings ([rbac.role.<name>])
  m_rbac = case parse_manifest_text(
    """
    [project]
    name = "rbac-test"

    [rbac.role.analyst]
    allow_tags = ["public", "internal", "aggregate"]
    min_group_size = 15
    allow_export_paths = ["exports/analyst/**"]

    [asset.a]
    cmd = "echo ok"
    """,
    Env.of({})
  )
    Ok(v): v
    Error(_ce): stop "rbac manifest failed"
  end
  ov_a = m_rbac.role_ceilings.get("analyst") or stop "analyst ceiling missing"
  assert ov_a.allow_tags == ["public", "internal", "aggregate"]
  assert ov_a.min_group_size == Some(15)
  assert ov_a.allow_export_paths == ["exports/analyst/**"]
  assert parse_manifest_text(
    "[rbac.role.superuser]\nallow_tags = [\"*\"]\n",
    Env.of({})
  ) is Error(_)

  # Shell default fallback `${VAR:-default}` & `DanaAsset.args`
  fb_toml = """
  [project]
  name = "fallback-test"

  [env.local]
  db = { Lake = "${DATABASE_URL:-postgresql://127.0.0.1:5432/wts_data_lake_v2}", Analytics = "duckdb://.danaflow/a.duckdb" }

  [asset.daily_dana]
  dana = "dana/daily.dana"
  args = ["$TODAY", "$TODAY_MINUS_30D"]
  """
  m_fb_unset = case parse_manifest_text(fb_toml, Env.of({}))
    Ok(v): v
    Error(_ce): stop "fallback unset failed"
  end
  assert resolve_db_bindings(m_fb_unset, "local").get("Lake") == Some("postgresql://127.0.0.1:5432/wts_data_lake_v2")
  assert m_fb_unset.discovered_secret_vars.contains?("DATABASE_URL")
  da = m_fb_unset.assets.find(fn(a) a.key == "daily_dana" end) or stop "daily_dana"
  case da.kind
    DanaAsset(file: _, allow_export: _, dialect: _, args: dargs):
      assert dargs == ["$TODAY", "$TODAY_MINUS_30D"]
    SqlAsset(file: _, dialect: _, db: _) | KeelAsset(tool: _, args: _) | CommandAsset(cmd: _) | SourceAsset(
      source_key: _,
      connector: _
    ): stop "expected DanaAsset"
  end
  m_fb_set = case parse_manifest_text(fb_toml, Env.of({"DATABASE_URL": "postgresql://custom:5432/db"}))
    Ok(v): v
    Error(_ce): stop "fallback set failed"
  end
  assert resolve_db_bindings(m_fb_set, "local").get("Lake") == Some("postgresql://custom:5432/db")
end
