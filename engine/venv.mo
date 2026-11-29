## SQLMesh-style Virtual Data Environments (`df_phys.*__<fp8>` physical tables +
## atomic view swaps & 1-click rollbacks) and declarative SQL/Parquet materializations
## (`view`, `table`, `incremental_time`, `incremental_key`, `scd2`, `parquet`) for
## SQLite, DuckDB, and Postgres.
module Engine.Venv
expose EnvBinding(..),
dialect_from_uri,
sqlite_path_from_uri,
duckdb_path_from_uri,
is_duckdb_uri?,
uses_schema_namespace?,
physical_table_name,
env_view_name,
parquet_read_expr,
strip_sql_query,
build_materialization_sql,
build_promote_sql,
build_sqlite_runner_sql,
build_duckdb_runner_sql,
build_pg_runner_sql

use Manifest.Config{MaterializationSpec}

struct EnvBinding
  asset_key: Text
  target_table: Text
  physical_table: Text
  fingerprint: Text
  materialization: Text
end

## Detects engine dialect (`sqlite`, `duckdb`, or `postgres`) from a connection URI.
fn dialect_from_uri(uri: Text) : Text
  clean = uri.trim.ascii_lowercase
  if clean.starts_with?("duckdb://") or
    clean.starts_with?("duckdb:") or
    clean.starts_with?("md:") or
    clean.starts_with?("motherduck:") or
    clean == ":memory:" or
    clean.ends_with?(".duckdb") or
    clean.ends_with?(".ddb")
    "duckdb"
  else if clean.starts_with?("postgres://") or clean.starts_with?("postgresql://") or clean.contains?("postgres")
    "postgres"
  else
    "sqlite"
  end
end

fn is_duckdb_uri?(uri: Text) : Bool
  dialect_from_uri(uri) == "duckdb"
end

fn uses_schema_namespace?(dialect: Text) : Bool
  d = dialect.trim.ascii_lowercase
  d == "postgres" or d == "duckdb"
end

fn sqlite_path_from_uri(uri: Text) : Option(Text)
  clean = uri.trim
  if clean.starts_with?("sqlite:///")
    clean.drop_prefix("sqlite:///")
  else if clean.starts_with?("sqlite://")
    clean.drop_prefix("sqlite://")
  else if clean.starts_with?("sqlite:")
    clean.drop_prefix("sqlite:")
  else if clean.ends_with?(".sqlite") or clean.ends_with?(".db") or clean.ends_with?(".sqlite3")
    Some(clean)
  else
    None
  end
end

fn duckdb_path_from_uri(uri: Text) : Option(Text)
  return None if not is_duckdb_uri?(uri)
  clean = uri.trim
  if clean.starts_with?("duckdb:///")
    clean.drop_prefix("duckdb:///")
  else if clean.starts_with?("duckdb://")
    clean.drop_prefix("duckdb://")
  else if clean.starts_with?("duckdb:")
    clean.drop_prefix("duckdb:")
  else
    Some(clean)
  end
end

fn normalize_r2_prefix(raw: Text) : Text
  trimmed = raw.trim
  if trimmed.ascii_lowercase.starts_with?("r2://")
    rest = Text.from_chars(trimmed.chars.drop(5))
    "s3://#{rest}"
  else
    trimmed
  end
end

fn stage_isolated_parquet_path(explicit_path: Text, clean_env: Text) : Text
  clean = explicit_path.trim
  return clean if clean_env == "prod"
  low = clean.ascii_lowercase
  if low.ends_with?(".parquet")
    stem = clean.drop_suffix(".parquet") or (clean.drop_suffix(".PARQUET") or clean)
    "#{stem}__#{clean_env}.parquet"
  else if low.ends_with?(".pq")
    stem = clean.drop_suffix(".pq") or (clean.drop_suffix(".PQ") or clean)
    "#{stem}__#{clean_env}.pq"
  else
    base = clean.drop_suffix("/") or clean
    "#{base}__#{clean_env}"
  end
end

## Builds DuckDB `read_parquet(..., hive_partitioning = true)` expression for files, dirs, globs, or S3/R2 URIs.
fn parquet_read_expr(raw_path: Text, partition_by: List(Text)) : Text
  norm = normalize_r2_prefix(raw_path)
  low = norm.ascii_lowercase
  resolved = if not partition_by.empty? or (
    not low.ends_with?(".parquet") and not low.ends_with?(".pq") and not norm.contains?("*")
  )
    base = norm.drop_suffix("/") or norm
    "#{base}/**/*.parquet"
  else
    norm
  end
  esc = resolved.replace("'", "''")
  "read_parquet('#{esc}', hive_partitioning = true)"
end

fn bare_table_name(target_table: Text) : Text
  raw = target_table.trim
  if raw.contains?(".")
    (raw.split(".").last or raw).trim
  else
    raw
  end
end

fn sanitize_ident(raw: Text) : Text
  var out = []
  for ch in raw.trim.chars
    if ch.ascii_letter? or ch.ascii_digit? or ch == '_'
      out = out.append(ch.to_text)
    else if ch == '-' or ch == '.'
      out = out.append("_")
    end
  end
  res = out.join("")
  if res.empty?: "unnamed" else: res
end

## Returns the fingerprinted physical table name: `df_phys.<tbl>__<fp8>` (Postgres/DuckDB)
## or `df_phys_<tbl>__<fp8>` (SQLite).
fn physical_table_name(target_table: Text, fp8: Text, dialect: Text) : Text
  bare = sanitize_ident(bare_table_name(target_table))
  short_fp = Text.from_chars(fp8.trim.chars.take(8))
  if uses_schema_namespace?(dialect)
    "df_phys.#{bare}__#{short_fp}"
  else
    "df_phys_#{bare}__#{short_fp}"
  end
end

## Returns the virtual environment view name: `<env>.<tbl>` (Postgres/DuckDB) or
## `<tbl>` for `prod` / `<env>__<tbl>` for non-prod in SQLite.
fn env_view_name(env_name: Text, target_table: Text, dialect: Text) : Text
  bare = sanitize_ident(bare_table_name(target_table))
  env_c = sanitize_ident(if env_name.trim.empty?: "prod" else: env_name.trim)
  if uses_schema_namespace?(dialect)
    "#{env_c}.#{bare}"
  else if env_c == "prod"
    bare
  else
    "#{env_c}__#{bare}"
  end
end

## Strips trailing semicolons and optional leading `CREATE [OR REPLACE] VIEW/TABLE ... AS`
## so pure `SELECT` files or legacy DDL files work uniformly inside Virtual Environments.
fn strip_sql_query(raw_sql: Text) : Text
  trimmed = raw_sql.trim
  no_semi = case trimmed.drop_suffix(";")
    Some(s): s.trim
    None: trimmed
  end
  upper = no_semi.ascii_uppercase
  if (upper.starts_with?("CREATE VIEW ") or upper.starts_with?("CREATE OR REPLACE VIEW ") or upper.starts_with?("CREATE TABLE ")) and
    upper.contains?(" AS ")
    # Find first " AS " or "\nAS " case-insensitively
    lines = no_semi.lines
    var body = []
    var past_as = false
    for ln in lines
      if past_as
        body = body.append(ln)
      else
        lu = ln.ascii_uppercase
        if lu.contains?(" AS")
          idx = ln.split("AS ").drop(1)
          if not idx.empty?
            body = body.append(idx.join("AS "))
          end
          past_as = true
        end
      end
    end
    joined = body.join("\n").trim
    if joined.empty?: no_semi else: joined
  else
    no_semi
  end
end

## Builds ordered SQL statements implementing `mat` into `df_phys` (or Parquet) and atomically pointing `env_name`.
fn build_materialization_sql(
  target_table: Text,
  fp8: Text,
  env_name: Text,
  dialect: Text,
  mat: MaterializationSpec,
  raw_select_sql: Text,
  now_iso: Text
) : (Text, List(Text))
  select_sql = strip_sql_query(raw_select_sql)
  clean_dial = dialect.trim.ascii_lowercase
  is_pg = clean_dial == "postgres"
  is_duck = clean_dial == "duckdb"
  uses_sch = is_pg or is_duck
  phys = physical_table_name(target_table, fp8, dialect)
  vname = env_view_name(env_name, target_table, dialect)
  clean_env = sanitize_ident(if env_name.trim.empty?: "prod" else: env_name.trim)

  var stmts = []
  if uses_sch
    stmts = stmts.append("CREATE SCHEMA IF NOT EXISTS df_phys;")
    stmts = stmts.append("CREATE SCHEMA IF NOT EXISTS #{clean_env};")
  end

  case mat
    External | View:
      if uses_sch
        stmts = stmts.append("DROP VIEW IF EXISTS #{vname} CASCADE;")
        stmts = stmts.append("CREATE VIEW #{vname} AS #{select_sql};")
      else
        stmts = stmts.append("DROP VIEW IF EXISTS #{vname};")
        stmts = stmts.append("CREATE VIEW #{vname} AS #{select_sql};")
      end
      return (vname, stmts)
    Table:
      if uses_sch
        stmts = stmts.append("DROP TABLE IF EXISTS #{phys} CASCADE;")
        stmts = stmts.append("CREATE TABLE #{phys} AS #{select_sql};")
        stmts = stmts.append("DROP VIEW IF EXISTS #{vname} CASCADE;")
        stmts = stmts.append("CREATE VIEW #{vname} AS SELECT * FROM #{phys};")
      else
        stmts = stmts.append("DROP TABLE IF EXISTS #{phys};")
        stmts = stmts.append("CREATE TABLE #{phys} AS #{select_sql};")
        stmts = stmts.append("DROP VIEW IF EXISTS #{vname};")
        stmts = stmts.append("CREATE VIEW #{vname} AS SELECT * FROM #{phys};")
      end
      return (phys, stmts)
    IncrementalTime(time_column: tcol, lookback_days: lb_days, unique_key: uk_opt):
      # Ensure physical table exists, delete lookback window cleanly, and insert recomputed rows
      if is_pg
        stmts = stmts.append(
          "CREATE TABLE IF NOT EXISTS #{phys} AS SELECT * FROM (#{select_sql}) AS _df_init LIMIT 0;"
        )
        stmts = stmts.append(
          "DELETE FROM #{phys} WHERE #{tcol} >= (SELECT COALESCE(MAX(#{tcol}), '1970-01-01'::timestamp) - INTERVAL '#{lb_days} days' FROM #{phys});"
        )
        stmts = stmts.append(
          "INSERT INTO #{phys} SELECT * FROM (#{select_sql}) src WHERE src.#{tcol} >= (SELECT COALESCE(MAX(#{tcol}), '1970-01-01'::timestamp) - INTERVAL '#{lb_days} days' FROM #{phys});"
        )
        stmts = stmts.append("DROP VIEW IF EXISTS #{vname} CASCADE;")
        stmts = stmts.append("CREATE VIEW #{vname} AS SELECT * FROM #{phys};")
      else if is_duck
        stmts = stmts.append(
          "CREATE TABLE IF NOT EXISTS #{phys} AS SELECT * FROM (#{select_sql}) AS _df_init LIMIT 0;"
        )
        stmts = stmts.append(
          "DELETE FROM #{phys} WHERE CAST(#{tcol} AS TIMESTAMP) >= (SELECT COALESCE(MAX(CAST(#{tcol} AS TIMESTAMP)), TIMESTAMP '1970-01-01') - INTERVAL '#{lb_days} days' FROM #{phys});"
        )
        stmts = stmts.append(
          "INSERT INTO #{phys} SELECT * FROM (#{select_sql}) AS src WHERE CAST(src.#{tcol} AS TIMESTAMP) >= (SELECT COALESCE(MAX(CAST(#{tcol} AS TIMESTAMP)), TIMESTAMP '1970-01-01') - INTERVAL '#{lb_days} days' FROM #{phys});"
        )
        stmts = stmts.append("DROP VIEW IF EXISTS #{vname} CASCADE;")
        stmts = stmts.append("CREATE VIEW #{vname} AS SELECT * FROM #{phys};")
      else
        stmts = stmts.append("CREATE TABLE IF NOT EXISTS #{phys} AS #{select_sql} LIMIT 0;")
        stmts = stmts.append(
          "DELETE FROM #{phys} WHERE #{tcol} >= COALESCE((SELECT datetime(MAX(#{tcol}), '-#{lb_days} days') FROM #{phys}), '1970-01-01');"
        )
        stmts = stmts.append(
          "INSERT INTO #{phys} SELECT * FROM (#{select_sql}) AS src WHERE src.#{tcol} >= COALESCE((SELECT datetime(MAX(#{tcol}), '-#{lb_days} days') FROM #{phys}), '1970-01-01');"
        )
        stmts = stmts.append("DROP VIEW IF EXISTS #{vname};")
        stmts = stmts.append("CREATE VIEW #{vname} AS SELECT * FROM #{phys};")
      end
      case uk_opt
        Some(_): Unit
        None: Unit
      end
      return (phys, stmts)
    IncrementalKey(unique_key: uk):
      short_fp = Text.from_chars(fp8.trim.chars.take(8))
      bare_tbl = sanitize_ident(bare_table_name(target_table))
      tmp = if uses_sch: "df_stage_#{bare_tbl}_#{short_fp}" else: "#{phys}__stage"
      if uses_sch
        stmts = stmts.append(
          "CREATE TABLE IF NOT EXISTS #{phys} AS SELECT * FROM (#{select_sql}) AS _df_init LIMIT 0;"
        )
        stmts = stmts.append("DROP TABLE IF EXISTS #{tmp};")
        stmts = stmts.append("CREATE TEMP TABLE #{tmp} AS #{select_sql};")
        stmts = stmts.append("DELETE FROM #{phys} USING #{tmp} WHERE #{phys}.#{uk} = #{tmp}.#{uk};")
        stmts = stmts.append("INSERT INTO #{phys} SELECT * FROM #{tmp};")
        stmts = stmts.append("DROP TABLE IF EXISTS #{tmp};")
        stmts = stmts.append("DROP VIEW IF EXISTS #{vname} CASCADE;")
        stmts = stmts.append("CREATE VIEW #{vname} AS SELECT * FROM #{phys};")
      else
        stmts = stmts.append("CREATE TABLE IF NOT EXISTS #{phys} AS #{select_sql} LIMIT 0;")
        stmts = stmts.append("DROP TABLE IF EXISTS #{tmp};")
        stmts = stmts.append("CREATE TABLE #{tmp} AS #{select_sql};")
        stmts = stmts.append("DELETE FROM #{phys} WHERE #{uk} IN (SELECT #{uk} FROM #{tmp});")
        stmts = stmts.append("INSERT INTO #{phys} SELECT * FROM #{tmp};")
        stmts = stmts.append("DROP TABLE IF EXISTS #{tmp};")
        stmts = stmts.append("DROP VIEW IF EXISTS #{vname};")
        stmts = stmts.append("CREATE VIEW #{vname} AS SELECT * FROM #{phys};")
      end
      return (phys, stmts)
    Scd2(unique_key: uk, updated_at: _):
      short_fp = Text.from_chars(fp8.trim.chars.take(8))
      bare_tbl = sanitize_ident(bare_table_name(target_table))
      tmp = if uses_sch: "df_scd_stage_#{bare_tbl}_#{short_fp}" else: "#{phys}__scd_stage"
      ts_lit = "'#{now_iso.replace("'", "''")}'"
      if uses_sch
        stmts = stmts.append(
          "CREATE TABLE IF NOT EXISTS #{phys} AS SELECT s.*, CAST(#{ts_lit} AS VARCHAR) AS df_valid_from, CAST(NULL AS VARCHAR) AS df_valid_to, TRUE AS df_is_current FROM (#{select_sql}) s LIMIT 0;"
        )
        stmts = stmts.append("DROP TABLE IF EXISTS #{tmp};")
        stmts = stmts.append("CREATE TEMP TABLE #{tmp} AS #{select_sql};")
        stmts = stmts.append(
          "UPDATE #{phys} SET df_valid_to = #{ts_lit}, df_is_current = FALSE WHERE df_is_current = TRUE AND #{uk} IN (SELECT #{uk} FROM #{tmp});"
        )
        stmts = stmts.append(
          "INSERT INTO #{phys} SELECT t.*, #{ts_lit}, NULL, TRUE FROM #{tmp} t;"
        )
        stmts = stmts.append("DROP TABLE IF EXISTS #{tmp};")
        stmts = stmts.append("DROP VIEW IF EXISTS #{vname} CASCADE;")
        stmts = stmts.append("CREATE VIEW #{vname} AS SELECT * FROM #{phys} WHERE df_is_current = TRUE;")
      else
        stmts = stmts.append(
          "CREATE TABLE IF NOT EXISTS #{phys} AS SELECT s.*, #{ts_lit} AS df_valid_from, CAST(NULL AS TEXT) AS df_valid_to, 1 AS df_is_current FROM (#{select_sql}) s LIMIT 0;"
        )
        stmts = stmts.append("DROP TABLE IF EXISTS #{tmp};")
        stmts = stmts.append("CREATE TABLE #{tmp} AS #{select_sql};")
        stmts = stmts.append(
          "UPDATE #{phys} SET df_valid_to = #{ts_lit}, df_is_current = 0 WHERE df_is_current = 1 AND #{uk} IN (SELECT #{uk} FROM #{tmp});"
        )
        stmts = stmts.append(
          "INSERT INTO #{phys} SELECT t.*, #{ts_lit}, NULL, 1 FROM #{tmp} t;"
        )
        stmts = stmts.append("DROP TABLE IF EXISTS #{tmp};")
        stmts = stmts.append("DROP VIEW IF EXISTS #{vname};")
        stmts = stmts.append("CREATE VIEW #{vname} AS SELECT * FROM #{phys} WHERE df_is_current = 1;")
      end
      return (phys, stmts)
    Parquet(path: p_opt, partition_by: part_by, compression: comp):
      short_fp = Text.from_chars(fp8.trim.chars.take(8))
      bare = sanitize_ident(bare_table_name(target_table))
      eff_path = case p_opt
        Some(ep) if not ep.trim.empty?: stage_isolated_parquet_path(ep, clean_env)
        Some(_) | None:
          if part_by.empty?
            ".danaflow/parquet/#{clean_env}/#{bare}__#{short_fp}.parquet"
          else
            ".danaflow/parquet/#{clean_env}/#{bare}__#{short_fp}"
          end
      end
      norm_copy_p = normalize_r2_prefix(eff_path)
      esc_copy_p = norm_copy_p.replace("'", "''")
      comp_u = (if comp.trim.empty?: "zstd" else: comp.trim).ascii_uppercase
      copy_opts = if part_by.empty?
        "FORMAT PARQUET, COMPRESSION '#{comp_u}'"
      else
        part_cols = part_by.map(sanitize_ident).join(", ")
        "FORMAT PARQUET, COMPRESSION '#{comp_u}', PARTITION_BY (#{part_cols}), OVERWRITE_OR_IGNORE 1"
      end
      read_expr = parquet_read_expr(eff_path, part_by)
      stmts = stmts.append("COPY (#{select_sql}) TO '#{esc_copy_p}' (#{copy_opts});")
      stmts = stmts.append("DROP VIEW IF EXISTS #{vname} CASCADE;")
      stmts = stmts.append("CREATE VIEW #{vname} AS SELECT * FROM #{read_expr};")
      return (read_expr, stmts)
  end
end

## Builds one atomic transaction swapping every view binding in `target_env`.
fn build_promote_sql(target_env: Text, bindings: List(EnvBinding), dialect: Text) : List(Text)
  clean_dial = dialect.trim.ascii_lowercase
  is_duck = clean_dial == "duckdb"
  uses_sch = uses_schema_namespace?(clean_dial)
  clean_env = sanitize_ident(if target_env.trim.empty?: "prod" else: target_env.trim)
  begin_stmt = if is_duck
    "BEGIN TRANSACTION;"
  else if uses_sch
    "BEGIN;"
  else
    "BEGIN IMMEDIATE;"
  end
  var stmts = [begin_stmt]
  if uses_sch
    stmts = stmts.append("CREATE SCHEMA IF NOT EXISTS #{clean_env};")
  end
  for b in bindings
    vname = env_view_name(target_env, b.target_table, dialect)
    if uses_sch
      stmts = stmts.append("DROP VIEW IF EXISTS #{vname} CASCADE;")
      stmts = stmts.append("CREATE VIEW #{vname} AS SELECT * FROM #{b.physical_table};")
    else
      stmts = stmts.append("DROP VIEW IF EXISTS #{vname};")
      stmts = stmts.append("CREATE VIEW #{vname} AS SELECT * FROM #{b.physical_table};")
    end
  end
  stmts.append("COMMIT;")
end

## Combines SQL statements into an atomic SQLite CLI batch string ending with row-count query.
fn build_sqlite_runner_sql(stmts: List(Text), count_target: Text) : Text
  var all = ["BEGIN IMMEDIATE;"]
  for s in stmts
    if not (s == "BEGIN IMMEDIATE;" or s == "COMMIT;")
      all = all.append(s)
    end
  end
  all = all.append("COMMIT;")
  all = all.append("SELECT COUNT(*) FROM #{count_target};")
  all.join("\n")
end

## Combines SQL statements into an atomic DuckDB batch string setting active search_path and ending with row-count.
fn build_duckdb_runner_sql(stmts: List(Text), count_target: Text, active_env: Text) : Text
  clean_env = sanitize_ident(if active_env.trim.empty?: "prod" else: active_env.trim)
  sp = if clean_env == "prod": "prod,main" else: "#{clean_env},prod,main"
  var all = [
    "CREATE SCHEMA IF NOT EXISTS df_phys;",
    "CREATE SCHEMA IF NOT EXISTS prod;",
    "CREATE SCHEMA IF NOT EXISTS #{clean_env};",
    "SET search_path = '#{sp}';",
    "BEGIN TRANSACTION;"
  ]
  for s in stmts
    if not (
      s == "BEGIN TRANSACTION;" or
      s == "BEGIN;" or
      s == "COMMIT;" or
      s == "CREATE SCHEMA IF NOT EXISTS df_phys;" or
      s == "CREATE SCHEMA IF NOT EXISTS #{clean_env};"
    )
      all = all.append(s)
    end
  end
  all = all.append("COMMIT;")
  all = all.append("SELECT COUNT(*) FROM #{count_target};")
  all.join("\n")
end

## Combines SQL statements into an atomic Postgres batch string ending with row-count query.
fn build_pg_runner_sql(stmts: List(Text), count_target: Text) : Text
  var all = ["BEGIN;"]
  for s in stmts
    if not (s == "BEGIN;" or s == "COMMIT;")
      all = all.append(s)
    end
  end
  all = all.append("COMMIT;")
  all = all.append("SELECT COUNT(*) FROM #{count_target};")
  all.join("\n")
end

test "Virtual Env generates fingerprinted physical tables, SCD2 history, DuckDB Parquet views, atomic promote, and rollback"
  assert dialect_from_uri("sqlite://.danaflow/academy.sqlite") == "sqlite"
  assert dialect_from_uri("duckdb://.danaflow/lake.duckdb") == "duckdb"
  assert dialect_from_uri("postgresql://localhost/wts") == "postgres"
  assert physical_table_name("retention_cohorts", "a93f1c2299", "sqlite") == "df_phys_retention_cohorts__a93f1c22"
  assert physical_table_name("marts.retention_cohorts", "a93f1c2299", "postgres") == "df_phys.retention_cohorts__a93f1c22"
  assert physical_table_name("stg_events", "a93f1c2299", "duckdb") == "df_phys.stg_events__a93f1c22"
  assert env_view_name("prod", "retention_cohorts", "sqlite") == "retention_cohorts"
  assert env_view_name("pr_42", "retention_cohorts", "sqlite") == "pr_42__retention_cohorts"
  assert env_view_name("pr_7", "mart_kpis", "duckdb") == "pr_7.mart_kpis"

  (phys, stmts) = build_materialization_sql(
    "retention_cohorts",
    "deadbeef1234",
    "pr_42",
    "sqlite",
    Table,
    "SELECT id, risk FROM stg;",
    "2026-11-28T20:00:00Z"
  )
  assert phys == "df_phys_retention_cohorts__deadbeef"
  joined = stmts.join("\n")
  assert joined.contains?("CREATE TABLE df_phys_retention_cohorts__deadbeef")
  assert joined.contains?("CREATE VIEW pr_42__retention_cohorts AS SELECT * FROM df_phys_retention_cohorts__deadbeef")

  prom = build_promote_sql(
    "prod",
    [EnvBinding(asset_key: "ret", target_table: "retention_cohorts", physical_table: phys, fingerprint: "deadbeef1234", materialization: "table")],
    "postgres"
  ).join("\n")
  assert prom.contains?("BEGIN;")
  assert prom.contains?("DROP VIEW IF EXISTS prod.retention_cohorts CASCADE;")
  assert prom.contains?("CREATE VIEW prod.retention_cohorts AS SELECT * FROM df_phys_retention_cohorts__deadbeef;")
  assert prom.contains?("COMMIT;")

  (_inc_p, inc_stmts) = build_materialization_sql(
    "scores",
    "cafebabe1234",
    "prod",
    "postgres",
    IncrementalKey(unique_key: "student_id"),
    "SELECT student_id, score FROM raw_scores",
    "2026-11-28T20:00:00Z"
  )
  inc_joined = inc_stmts.join("\n")
  assert inc_joined.contains?("CREATE TEMP TABLE df_stage_scores_cafebabe AS")
  assert not inc_joined.contains?("CREATE TEMP TABLE df_phys.")
  assert inc_joined.contains?("DROP VIEW IF EXISTS prod.scores CASCADE;")

  (_scd_p, scd_stmts) = build_materialization_sql(
    "dim_students",
    "11223344aabb",
    "prod",
    "postgres",
    Scd2(unique_key: "student_id", updated_at: "updated_at"),
    "SELECT student_id, gpa FROM raw_students",
    "2026-11-28T20:00:00Z"
  )
  scd_joined = scd_stmts.join("\n")
  assert scd_joined.contains?("CREATE TEMP TABLE df_scd_stage_dim_students_11223344 AS")
  assert not scd_joined.contains?("CREATE TEMP TABLE df_phys.")

  # DuckDB Hive-partitioned Parquet materialization (prod vs isolated pr_7) + search_path runner
  (pq_prod_expr, pq_prod_stmts) = build_materialization_sql(
    "mart_kpis",
    "778899aabbcc",
    "prod",
    "duckdb",
    Parquet(path: Some(".danaflow/lake/mart_kpis"), partition_by: ["term"], compression: "zstd"),
    "SELECT term, dept, AVG(score) AS avg_score FROM stg_events GROUP BY term, dept;",
    "2026-11-29T12:00:00Z"
  )
  assert pq_prod_expr == "read_parquet('.danaflow/lake/mart_kpis/**/*.parquet', hive_partitioning = true)"
  pq_prod_sql = pq_prod_stmts.join("\n")
  assert pq_prod_sql.contains?("COPY (SELECT term, dept, AVG(score) AS avg_score FROM stg_events GROUP BY term, dept) TO '.danaflow/lake/mart_kpis' (FORMAT PARQUET, COMPRESSION 'ZSTD', PARTITION_BY (term), OVERWRITE_OR_IGNORE 1);")
  assert pq_prod_sql.contains?("CREATE VIEW prod.mart_kpis AS SELECT * FROM read_parquet('.danaflow/lake/mart_kpis/**/*.parquet', hive_partitioning = true);")

  (pq_pr_expr, pq_pr_stmts) = build_materialization_sql(
    "mart_kpis",
    "778899aabbcc",
    "pr_7",
    "duckdb",
    Parquet(path: Some(".danaflow/lake/mart_kpis"), partition_by: ["term"], compression: "zstd"),
    "SELECT term, dept, AVG(score) AS avg_score FROM stg_events GROUP BY term, dept;",
    "2026-11-29T12:00:00Z"
  )
  assert pq_pr_expr == "read_parquet('.danaflow/lake/mart_kpis__pr_7/**/*.parquet', hive_partitioning = true)"
  duck_batch = build_duckdb_runner_sql(pq_pr_stmts, "pr_7.mart_kpis", "pr_7")
  assert duck_batch.contains?("SET search_path = 'pr_7,prod,main';")
  assert duck_batch.contains?("SELECT COUNT(*) FROM pr_7.mart_kpis;")

  duck_prom = build_promote_sql(
    "prod",
    [EnvBinding(asset_key: "mart_kpis", target_table: "mart_kpis", physical_table: pq_pr_expr, fingerprint: "778899aabbcc", materialization: "parquet")],
    "duckdb"
  ).join("\n")
  assert duck_prom.contains?("BEGIN TRANSACTION;")
  assert duck_prom.contains?("CREATE VIEW prod.mart_kpis AS SELECT * FROM read_parquet('.danaflow/lake/mart_kpis__pr_7/**/*.parquet', hive_partitioning = true);")
end
