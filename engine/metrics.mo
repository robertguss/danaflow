## Compiles and executes declarative `[metric.*]` queries against Virtual Data Environments
## (`prod`, `pr_*`) on SQLite, DuckDB, or PostgreSQL with strict allowlisted dimensions/filters
## and mandatory FERPA/k-anonymity (`HAVING COUNT(*) >= k`) enforcement.
module Engine.Metrics
expose MetricFilter(..),
MetricQueryRequest(..),
MetricQueryResult(..),
is_safe_ident?,
policy_min_group_size,
effective_min_group_size,
effective_min_group_size_with_floor,
sqlite_path_from_uri,
resolve_asset_db,
run_sql_json_rows,
compile_metric_query,
execute_metric_query,
execute_metric_query_with_floor

use Command
use Engine.Executor
use Engine.Proc
use Engine.Venv
use Http
use Json
use Manifest.Config{
  AssetDef,
  AssetKind,
  Manifest,
  MetricDef,
  active_env_profile,
  parse_manifest_text,
  resolve_db_bindings,
  resolve_wrapper
}

struct MetricFilter
  column: Text
  op: Text
  value: Text
end

struct MetricQueryRequest
  metric_key: Text
  dimensions: List(Text)
  filters: List(MetricFilter)
  limit: Int
  virtual_env: Option(Text)
end

struct MetricQueryResult
  metric_key: Text
  label: Text
  asset_key: Text
  format: Text
  relation: Text
  dialect: Text
  dimensions: List(Text)
  min_group_size_enforced: Int
  suppressed_groups: Int
  privacy_tags: List(Text)
  certified: Bool
  compiled_sql: Text
  rows: List(Json)
end

## Validates strict SQL identifier syntax `[A-Za-z_][A-Za-z0-9_]*`.
fn is_safe_ident?(raw: Text) : Bool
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

fn is_numeric_literal?(raw: Text) : Bool
  s = raw.trim
  return false if s.empty?
  var dots = 0
  var digits = 0
  var idx = 0
  for ch in s.chars
    if ch == '-' and idx == 0
      Unit
    else if ch == '.'
      dots += 1
      return false if dots > 1
    else if ch.ascii_digit?
      digits += 1
    else
      return false
    end
    idx += 1
  end
  digits > 0
end

fn format_sql_scalar(raw: Text) : Text
  t = raw.trim
  if is_numeric_literal?(t)
    t
  else
    escaped = t.replace("'", "''")
    "'#{escaped}'"
  end
end

fn format_sql_filter(f: MetricFilter) : Result(Text, Text)
  col = f.column.trim
  op = f.op.trim.ascii_lowercase
  return Error("invalid filter column '#{col}'") if not is_safe_ident?(col)
  if ["=", "!=", ">", ">=", "<", "<="].contains?(op)
    Ok("#{col} #{op} #{format_sql_scalar(f.value)}")
  else if op == "in"
    items = f.value.split(",").map(fn(x) x.trim end).filter(fn(x) not x.empty? end)
    return Error("IN filter on '#{col}' requires at least one value") if items.empty?
    lits = items.map(format_sql_scalar).join(", ")
    Ok("#{col} IN (#{lits})")
  else
    Error("unsupported filter operator '#{f.op}' (allowed: =, !=, >, >=, <, <=, in)")
  end
end

## Reads `min_group_size <N>` from `project.policy` if configured.
fn policy_min_group_size(rf: ReadFiles, m: Manifest) : Int
  case m.project.policy
    None: 0
    Some(pp):
      case rf.read_text(pp)
        Error(_): 0
        Ok(src):
          var k = 0
          for raw_l in src.lines
            line = raw_l.trim
            if line.starts_with?("min_group_size")
              case (line.split(" ").last or "").trim.to_int
                Some(n) if n > k: k = n
                Some(_) | None: Unit
              end
            end
          end
          k
      end
  end
end

## Computes mandatory minimum cell size `k`, inheriting `dana.policy` when governed or Dana-backed.
fn effective_min_group_size(rf: ReadFiles, m: Manifest, metric: MetricDef, asset: AssetDef) : Int
  base_k = if metric.min_group_size > 0: metric.min_group_size else: 0
  governed? = (not metric.privacy_tags.empty?) or (not asset.tags.empty?) or case asset.kind
    DanaAsset(file: _, allow_export: _, dialect: _, args: _): true
    SqlAsset(file: _, dialect: _, db: _) | KeelAsset(tool: _, args: _) | CommandAsset(cmd: _) | SourceAsset(
      source_key: _,
      connector: _
    ): false
  end
  if governed?
    pol_k = policy_min_group_size(rf, m)
    if pol_k > base_k: pol_k else: base_k
  else
    base_k
  end
end

## Computes effective `k` combining metric/policy rules and an optional RBAC role ceiling floor.
fn effective_min_group_size_with_floor(
  rf: ReadFiles,
  m: Manifest,
  metric: MetricDef,
  asset: AssetDef,
  role_floor: Int
) : Int
  base = effective_min_group_size(rf, m, metric, asset)
  if role_floor > base: role_floor else: base
end

fn agg_expression(metric: MetricDef) : Result(Text, Text)
  col = metric.column or ""
  if metric.measure == "count"
    Ok("COUNT(*)")
  else if metric.measure == "count_distinct"
    return Error("metric '#{metric.key}' count_distinct requires column") if not is_safe_ident?(col)
    Ok("COUNT(DISTINCT #{col})")
  else if metric.measure == "sum"
    return Error("metric '#{metric.key}' sum requires column") if not is_safe_ident?(col)
    Ok("SUM(#{col})")
  else if metric.measure == "avg"
    return Error("metric '#{metric.key}' avg requires column") if not is_safe_ident?(col)
    Ok("AVG(#{col})")
  else if metric.measure == "min"
    return Error("metric '#{metric.key}' min requires column") if not is_safe_ident?(col)
    Ok("MIN(#{col})")
  else if metric.measure == "max"
    return Error("metric '#{metric.key}' max requires column") if not is_safe_ident?(col)
    Ok("MAX(#{col})")
  else if metric.measure == "expr"
    raw = (metric.expr or "").trim
    return Error("metric '#{metric.key}' expr is empty") if raw.empty?
    Ok(raw)
  else
    Error("unsupported metric measure '#{metric.measure}'")
  end
end

## Compiles a strict allowlisted & k-anonymity governed query and optional suppression count SQL.
fn compile_metric_query(
  _m: Manifest,
  metric: MetricDef,
  asset: AssetDef,
  req: MetricQueryRequest,
  target_venv: Text,
  dialect: Text,
  eff_k: Int
) : Result((Text, Text, Option(Text)), Text)
  var dims = []
  for raw_d in req.dimensions
    d = raw_d.trim
    continue if d.empty?
    if not is_safe_ident?(d)
      return Error("invalid dimension identifier '#{d}'")
    end
    if not metric.dimensions.contains?(d)
      return Error(
        "dimension '#{d}' is not declared in metric '#{metric.key}' allowed dimensions [#{metric.dimensions.join(", ")}]"
      )
    end
    if not dims.contains?(d)
      dims = dims.append(d)
    end
  end

  var where_clauses = []
  for f in req.filters
    col = f.column.trim
    allowed_time = case metric.time_dimension
      Some(td): col == td
      None: false
    end
    if not (metric.dimensions.contains?(col) or allowed_time)
      return Error("filter column '#{col}' is not allowed on metric '#{metric.key}'")
    end
    clause = try format_sql_filter(f)
    where_clauses = where_clauses.append(clause)
  end

  agg_sql = try agg_expression(metric)
  tbl = asset.target_table or asset.key
  relation = Venv.env_view_name(target_venv, tbl, dialect)
  where_sql = if where_clauses.empty?: "" else: " WHERE #{where_clauses.join(" AND ")}"
  lim = if req.limit <= 0
    100
  else if req.limit > 500
    500
  else
    req.limit
  end
  having_sql = if eff_k > 0: " HAVING COUNT(*) >= #{eff_k}" else: ""

  data_sql = if dims.empty?
    "SELECT #{agg_sql} AS metric_value, COUNT(*) AS group_size FROM #{relation}#{where_sql}#{having_sql};"
  else
    dim_csv = dims.join(", ")
    "SELECT #{dim_csv}, #{agg_sql} AS metric_value, COUNT(*) AS group_size FROM #{relation}#{where_sql} GROUP BY #{dim_csv}#{having_sql} ORDER BY metric_value DESC LIMIT #{lim};"
  end

  sup_sql_opt = if eff_k > 0
    if dims.empty?
      Some(
        "SELECT CASE WHEN COUNT(*) > 0 AND COUNT(*) < #{eff_k} THEN 1 ELSE 0 END AS suppressed_groups FROM #{relation}#{where_sql};"
      )
    else
      dim_csv = dims.join(", ")
      Some(
        "SELECT COUNT(*) AS suppressed_groups FROM (SELECT 1 FROM #{relation}#{where_sql} GROUP BY #{dim_csv} HAVING COUNT(*) < #{eff_k}) AS _df_sup;"
      )
    end
  else
    None
  end

  Ok((relation, data_sql, sup_sql_opt))
end

fn sqlite_path_from_uri(uri: Text) : Option(Text)
  Venv.sqlite_path_from_uri(uri)
end

fn resolve_asset_db(m: Manifest, asset: AssetDef, env_name: Text) : (Text, Text)
  dbs = resolve_db_bindings(m, env_name)
  pref = case asset.db
    Some(d): Some(d)
    None:
      case asset.kind
        SqlAsset(file: _, dialect: _, db: d2): Some(d2)
        DanaAsset(file: _, allow_export: _, dialect: _, args: _) | KeelAsset(tool: _, args: _) | CommandAsset(
          cmd: _
        ) | SourceAsset(source_key: _, connector: _): None
      end
  end
  uri = case pref
    Some(dn):
      case dbs.get(dn)
        Some(u): u
        None:
          case dbs.entries.first
            Some((_, u2)): u2
            None: "sqlite://.danaflow/warehouse.sqlite"
          end
      end
    None:
      case dbs.entries.first
        Some((_, u2)): u2
        None: "sqlite://.danaflow/warehouse.sqlite"
      end
  end
  uri_dial = Venv.dialect_from_uri(uri)
  dialect = if uri_dial == "duckdb"
    "duckdb"
  else if uri_dial == "postgres"
    "postgres"
  else
    case asset.kind
      SqlAsset(file: _, dialect: sqd, db: _): sqd
      DanaAsset(file: _, allow_export: _, dialect: _, args: _) | KeelAsset(tool: _, args: _) | CommandAsset(
        cmd: _
      ) | SourceAsset(source_key: _, connector: _): "sqlite"
    end
  end
  (uri, dialect)
end

fn run_sql_json_rows(
  cmd: Command,
  net: Network,
  env: Env,
  wrapper: List(Text),
  uri: Text,
  sql_txt: Text
) : Result(List(Json), Text)
  dial = Venv.dialect_from_uri(uri)
  res = if dial == "sqlite"
    sq_path = Venv.sqlite_path_from_uri(uri) or ".danaflow/warehouse.sqlite"
    Proc.run_proc(cmd, net, env, wrapper, "sqlite3", ["-json", sq_path, sql_txt], 20)
  else if dial == "duckdb"
    Proc.run_proc(
      cmd,
      net,
      env,
      wrapper,
      "python3",
      [Executor.duckdb_helper_path(env), "query-json", "--uri", uri, "--sql", sql_txt],
      25
    )
  else
    Proc.run_proc(
      cmd,
      net,
      env,
      wrapper,
      "python3",
      [Executor.pg_helper_path(env), "query-json", "--uri", uri, "--sql", sql_txt],
      20
    )
  end
  case res
    Error(ce): Error("failed executing metric query: #{ce}")
    Ok(out):
      if out.status != 0
        msg = if out.stderr.trim.empty?: out.stdout.trim else: out.stderr.trim
        return Error("metric query failed (exit #{out.status}): #{msg}")
      end
      raw = out.stdout.trim
      return Ok([]) if raw.empty?
      case Json.parse(raw)
        Ok(Json.Array(items)): Ok(items)
        Ok(_): Error("expected JSON array from metric SQL query")
        Error(je): Error("invalid JSON returned by metric query: #{je}")
      end
  end
end

## Compiles and executes a governed metric query against SQLite or PostgreSQL Virtual Environments.
## Compiles & runs a governed semantic metric query enforcing at least `role_floor` k-anonymity.
fn execute_metric_query_with_floor(
  rf: ReadFiles,
  cmd: Command,
  net: Network,
  env: Env,
  m: Manifest,
  req: MetricQueryRequest,
  role_floor: Int
) : Result(MetricQueryResult, Text)
  metric = try (m.metrics.find(fn(mt) mt.key == req.metric_key.trim end)).or_fail(
    "unknown metric '#{req.metric_key}'"
  )
  asset = try (m.assets.find(fn(a) a.key == metric.asset end)).or_fail(
    "metric '#{metric.key}' references missing asset '#{metric.asset}'"
  )
  env_name = case env.get("DANAFLOW_ENV")
    Some(v) if not v.trim.empty?: v.trim
    Some(_) | None: m.project.default_env
  end
  prof = active_env_profile(m, env_name)
  wrapper = resolve_wrapper(m, env_name)
  target_venv = case req.virtual_env
    Some(ve) if not ve.trim.empty?: ve.trim
    Some(_) | None: prof.virtual_env
  end
  (uri, dialect) = resolve_asset_db(m, asset, env_name)
  eff_k = effective_min_group_size_with_floor(rf, m, metric, asset, role_floor)
  (relation, data_sql, sup_sql_opt) = try compile_metric_query(
    m,
    metric,
    asset,
    req,
    target_venv,
    dialect,
    eff_k
  )

  rows = try run_sql_json_rows(cmd, net, env, wrapper, uri, data_sql)
  suppressed = case sup_sql_opt
    None: 0
    Some(ssql):
      case run_sql_json_rows(cmd, net, env, wrapper, uri, ssql)
        Ok(srows):
          case srows.first
            Some(first_row): first_row.int_at("suppressed_groups") or 0
            None: 0
          end
        Error(_): 0
      end
  end

  Ok(
    MetricQueryResult(
      metric_key: metric.key,
      label: metric.label,
      asset_key: asset.key,
      format: metric.format,
      relation: relation,
      dialect: dialect,
      dimensions: req.dimensions.map(fn(d) d.trim end).filter(fn(d) not d.empty? end).unique,
      min_group_size_enforced: eff_k,
      suppressed_groups: suppressed,
      privacy_tags: metric.privacy_tags.concat(asset.tags).unique.sort,
      certified: metric.certified,
      compiled_sql: data_sql,
      rows: rows
    )
  )
end

fn execute_metric_query(
  rf: ReadFiles,
  cmd: Command,
  net: Network,
  env: Env,
  m: Manifest,
  req: MetricQueryRequest
) : Result(MetricQueryResult, Text)
  execute_metric_query_with_floor(rf, cmd, net, env, m, req, 0)
end

test "Metrics compiler enforces allowlists, policy k-anonymity, SQL escaping, and suppresses small cells"
  files = Files.in_memory({"dana/dana.policy": "version 1\nmin_group_size 12\n"})
  m = case parse_manifest_text(
    """
    [project]
    name = "sem-test"
    policy = "dana/dana.policy"

    [env.local]
    db = { Lake = "postgresql://u:p@127.0.0.1:5432/lake" }
    virtual_env = "prod"

    [asset.stg_enroll]
    sql = "sql/stg_enroll.sql"
    dialect = "postgres"
    target_table = "stg_enroll"

    [metric.avg_gpa]
    asset = "stg_enroll"
    label = "Average GPA"
    measure = "avg"
    column = "gpa"
    format = "decimal"
    dimensions = ["term", "department"]
    time_dimension = "term"
    min_group_size = 5
    privacy_tags = ["ferpa"]
    """,
    Env.of({})
  )
    Ok(v): v
    Error(_): stop "manifest"
  end

  mt = m.metrics.first or stop "mt"
  ast = m.assets.first or stop "ast"
  eff_k = effective_min_group_size(files.read_only, m, mt, ast)
  # Policy min_group_size 12 overrides metric's 5 because privacy_tags is non-empty!
  assert eff_k == 12

  comp = compile_metric_query(
    m,
    mt,
    ast,
    MetricQueryRequest(
      metric_key: "avg_gpa",
      dimensions: ["department"],
      filters: [MetricFilter(column: "term", op: "=", value: "2026'FA")],
      limit: 50,
      virtual_env: None
    ),
    "prod",
    "postgres",
    eff_k
  )
  (rel, sql, sup_opt) = case comp
    Ok(v): v
    Error(_): stop "compile failed"
  end
  assert rel == "prod.stg_enroll"
  assert sql.contains?("SELECT department, AVG(gpa) AS metric_value, COUNT(*) AS group_size FROM prod.stg_enroll WHERE term = '2026''FA' GROUP BY department HAVING COUNT(*) >= 12")
  assert (sup_opt or "").contains?("HAVING COUNT(*) < 12")

  # Rejects undeclared dimension / SQL injection attempt
  bad_dim = compile_metric_query(
    m,
    mt,
    ast,
    MetricQueryRequest(
      metric_key: "avg_gpa",
      dimensions: ["student_ssn"],
      filters: [],
      limit: 10,
      virtual_env: None
    ),
    "prod",
    "postgres",
    eff_k
  )
  assert bad_dim is Error(_)

  bad_op = compile_metric_query(
    m,
    mt,
    ast,
    MetricQueryRequest(
      metric_key: "avg_gpa",
      dimensions: ["department"],
      filters: [MetricFilter(column: "term", op: "LIKE; DROP", value: "%")],
      limit: 10,
      virtual_env: None
    ),
    "prod",
    "postgres",
    eff_k
  )
  assert bad_op is Error(_)

  # Test execution against mocked sqlite/pg
  cmd = Command.fake(
    Command.replies([
      (
        Command.spec(
          "python3",
          [
            "bin/danaflow-pg.py",
            "query-json",
            "--uri",
            "postgresql://u:p@127.0.0.1:5432/lake",
            "--sql",
            sql
          ]
        ),
        Command.ok_output("[{\"department\":\"CS\",\"metric_value\":3.45,\"group_size\":18}]")
      ),
      (
        Command.spec(
          "python3",
          [
            "bin/danaflow-pg.py",
            "query-json",
            "--uri",
            "postgresql://u:p@127.0.0.1:5432/lake",
            "--sql",
            sup_opt or ""
          ]
        ),
        Command.ok_output("[{\"suppressed_groups\":2}]")
      )
    ])
  )
  res = case execute_metric_query(
    files.read_only,
    cmd,
    Network.fake(Http.replies([])),
    Env.of({}),
    m,
    MetricQueryRequest(
      metric_key: "avg_gpa",
      dimensions: ["department"],
      filters: [MetricFilter(column: "term", op: "=", value: "2026'FA")],
      limit: 50,
      virtual_env: None
    )
  )
    Ok(v): v
    Error(_): stop "exec failed"
  end
  assert res.rows.size == 1
  assert res.suppressed_groups == 2
  assert res.min_group_size_enforced == 12

  # Test DuckDB Parquet view metric routing via danaflow-duckdb.py
  m_duck = case parse_manifest_text(
    """
    [project]
    name = "lake"

    [env.local]
    db = { Lake = "duckdb://.danaflow/lake.duckdb" }

    [asset.mart_kpis]
    sql = "sql/mart_kpis.sql"
    dialect = "duckdb"
    db = "Lake"
    materialization = "parquet"

    [metric.avg_score]
    asset = "mart_kpis"
    label = "Average Score"
    measure = "avg"
    column = "score"
    dimensions = ["department", "term"]
    privacy_tags = ["ferpa"]
    min_group_size = 5
    """,
    Env.of({})
  )
    Ok(v): v
    Error(_): stop "m_duck"
  end
  expected_duck_sql = "SELECT department, AVG(score) AS metric_value, COUNT(*) AS group_size FROM prod.mart_kpis GROUP BY department HAVING COUNT(*) >= 5 ORDER BY metric_value DESC LIMIT 100;"
  expected_duck_sup = "SELECT COUNT(*) AS suppressed_groups FROM (SELECT 1 FROM prod.mart_kpis GROUP BY department HAVING COUNT(*) < 5) AS _df_sup;"
  cmd_duck = Command.fake(
    Command.replies([
      (
        Command.spec(
          "python3",
          [
            "bin/danaflow-duckdb.py",
            "query-json",
            "--uri",
            "duckdb://.danaflow/lake.duckdb",
            "--sql",
            expected_duck_sql
          ]
        ),
        Command.ok_output("[{\"department\":\"CS\",\"metric_value\":92.5,\"group_size\":8}]")
      ),
      (
        Command.spec(
          "python3",
          [
            "bin/danaflow-duckdb.py",
            "query-json",
            "--uri",
            "duckdb://.danaflow/lake.duckdb",
            "--sql",
            expected_duck_sup
          ]
        ),
        Command.ok_output("[{\"suppressed_groups\":1}]")
      )
    ])
  )
  duck_res = case execute_metric_query(
    files.read_only,
    cmd_duck,
    Network.fake(Http.replies([])),
    Env.of({}),
    m_duck,
    MetricQueryRequest(
      metric_key: "avg_score",
      dimensions: ["department"],
      filters: [],
      limit: 100,
      virtual_env: None
    )
  )
    Ok(v): v
    Error(_): stop "duck exec failed"
  end
  assert duck_res.dialect == "duckdb"
  assert duck_res.relation == "prod.mart_kpis"
  assert duck_res.suppressed_groups == 1
end
