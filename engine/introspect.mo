## Polyglot asset introspection (`dana check`/`explain` + `sqlkeel check`/`lineage`)
## unifying column-level lineage with `[pii]` / `[ferpa]` sensitivity provenance.
module Engine.Introspect
expose ColumnMeta(..),
ColumnEdge(..),
AssetIntrospection(..),
ColumnLineageGraph(..),
BlastRadius(..),
parse_dana_schemas,
parse_dana_explain,
parse_sqlkeel_lineage,
introspect_asset,
build_lineage_graph,
graph_from_cached_columns,
column_blast_radius

use Command
use Engine.Proc
use Http
use Json
use Manifest.Config{AssetDef, AssetKind, Manifest}

struct ColumnMeta
  name: Text
  ty: Text
  tags: List(Text)
  schema_name: Text
end

struct ColumnEdge
  from_asset: Text
  from_column: Text
  to_asset: Text
  to_column: Text
  tags: List(Text)
  via: Text
end

struct AssetIntrospection
  asset_key: Text
  policy_ok: Bool
  diagnostics: List(Text)
  columns: List(ColumnMeta)
  privacy_tags: List(Text)
  k_anonymity_cleared: Bool
  pushdown_summary: Text
  explain_text: Text
  column_edges: List(ColumnEdge)
end

struct ColumnLineageGraph
  edges: List(ColumnEdge)
  assets_columns: Map(Text, List(ColumnMeta))
end

struct BlastRadius
  asset: Text
  column: Text
  upstream: List(ColumnEdge)
  downstream: List(ColumnEdge)
  tags: List(Text)
end

fn split_bracket_tags(raw: Text) : List(Text)
  return [] if not (raw.contains?("[") and raw.contains?("]"))
  after_open = raw.split("[").get(1) or ""
  inside = after_open.split("]").get(0) or ""
  inside.split(",").map(fn(s) s.trim end).filter(fn(s) not s.empty? end)
end

## Parses declared `schema ... end` blocks directly from `.dana` source text.
fn parse_dana_schemas(src: Text) : List(ColumnMeta)
  var cols = []
  var cur_schema = ""
  for raw_line in src.lines
    line = raw_line.trim
    if line.starts_with?("schema ")
      cur_schema = (line.drop_prefix("schema ") or "").trim.words.first or "Row"
    else if line == "end"
      cur_schema = ""
    else if not cur_schema.empty? and line.contains?(":") and not line.starts_with?("#")
      parts = line.split(":")
      cname = (parts.get(0) or "").trim
      rest = (parts.get(1) or "").trim
      tags = split_bracket_tags(rest)
      ty_word = (rest.split("[").get(0) or "").trim.words.first or "Text"
      if not cname.empty?
        cols = cols.append(
          ColumnMeta(name: cname, ty: ty_word, tags: tags, schema_name: cur_schema)
        )
      end
    end
  end
  cols
end

## Parses `dana explain` output for sensitivity tags, k-anonymity clearance, and pushdown boundaries.
fn parse_dana_explain(explain_out: Text) : (List(Text), Bool, Text)
  var tags = []
  var k_cleared = false
  var boundaries = []
  var has_sql_pushdown = false
  for raw_line in explain_out.lines
    line = raw_line.trim
    if line.contains?("suppress_small_groups") or line.contains?("OUTPUT: PUBLIC")
      k_cleared = true
    end
    if line.starts_with?("[PUSHDOWN BOUNDARY:") or line.contains?("SQL PUSHDOWN")
      boundaries = boundaries.append(line)
    end
    if line.starts_with?("SELECT ") or line.starts_with?("WITH ")
      has_sql_pushdown = true
    end
    if line.contains?("tags=[")
      for part in line.split("tags=[").drop(1)
        inside = part.split("]").get(0) or ""
        for t in inside.split(",")
          clean_t = t.trim
          if not clean_t.empty?
            tags = tags.append(clean_t)
          end
        end
      end
    end
    if line.contains?("OUTPUT: SENSITIVE")
      for t in split_bracket_tags(line)
        tags = tags.append(t)
      end
    end
  end
  summary = if has_sql_pushdown
    "SQL pushdown active"
  else if not boundaries.empty?
    boundaries.first or "local VM"
  else
    "vectorized columnar VM"
  end
  (tags.unique.sort, k_cleared, summary)
end

fn parse_dana_check_diags(stdout: Text, stderr: Text, exit_code: Int) : (Bool, List(Text))
  trimmed = stdout.trim
  var diags = []
  if trimmed.starts_with?("[")
    case Json.parse(trimmed)
      Ok(Json.Array(items)):
        for it in items
          raw_m = case it.text_at("message")
            Some(m): m
            None: it.text_at("title") or it.to_text
          end
          code = it.text_at("code") or ""
          diags = diags.append(if code.empty?: raw_m else: "#{code}: #{raw_m}")
        end
      Ok(Json.Null) | Ok(Json.Boolean(_)) | Ok(Json.Number(_)) | Ok(Json.String(_)) | Ok(Json.Object(_)) | Error(
        _
      ): Unit
    end
  else if exit_code != 0
    for l in stderr.lines
      if not l.trim.empty?
        diags = diags.append(l.trim)
      end
    end
    if diags.empty? and not trimmed.empty?
      diags = [trimmed]
    end
  end
  (exit_code == 0 and diags.empty?, diags)
end

## Parses `sqlkeel lineage --format json` output into `ColumnMeta` and `ColumnEdge` lists.
fn parse_sqlkeel_lineage(
  asset_key: Text,
  deps: List(Text),
  lin_json: Text,
  upstream_tags: Map(Text, Map(Text, List(Text)))
) : (List(ColumnMeta), List(ColumnEdge))
  parsed = case Json.parse(lin_json)
    Ok(j): j
    Error(_): return ([], [])
  end
  var cols = []
  var edges = []
  models = parsed.list_at("models") or []
  for m in models
    mcols = m.list_at("columns") or []
    for c in mcols
      cname = c.text_at("name") or ""
      continue if cname.empty?
      srcs = c.list_at("sources") or []
      var ctags = []
      for s in srcs
        src_tbl = s.text_at("table") or ""
        src_col = s.text_at("column") or ""
        # Match source table either directly or as a dep suffix
        matched_dep = deps.find(fn(d) d == src_tbl or src_tbl.ends_with?(".#{d}") or d.ends_with?("_#{src_tbl}") end) or src_tbl
        stags = ((upstream_tags.get(matched_dep) or {}).get(src_col)) or []
        ctags = ctags.concat(stags)
        if not src_col.empty? and not matched_dep.empty?
          edges = edges.append(
            ColumnEdge(
              from_asset: matched_dep,
              from_column: src_col,
              to_asset: asset_key,
              to_column: cname,
              tags: stags,
              via: "sqlkeel"
            )
          )
        end
      end
      cols = cols.append(
        ColumnMeta(name: cname, ty: "Sql", tags: ctags.unique.sort, schema_name: asset_key)
      )
    end
  end
  (cols, edges)
end

fn strip_sql_token(raw: Text) : Text
  var s = raw.trim
  if s.ends_with?(";")
    s = s.drop_suffix(";") or s
  end
  if s.ends_with?(",")
    s = s.drop_suffix(",") or s
  end
  if s.starts_with?("(")
    s = s.drop_prefix("(") or s
  end
  if s.ends_with?(")")
    s = s.drop_suffix(")") or s
  end
  s.trim
end

## Fallback SQL projection & source-table extractor used when `sqlkeel` is unavailable
## inside a confined command sandbox. Parses `SELECT ... FROM ... JOIN ...` clauses.
fn parse_sql_columns_fallback(
  asset_key: Text,
  deps: List(Text),
  sql_src: Text,
  upstream_tags: Map(Text, Map(Text, List(Text)))
) : (List(ColumnMeta), List(ColumnEdge))
  # Build table alias map from FROM / JOIN clauses
  var aliases = {}
  var prev_kw = ""
  var prev_tbl = ""
  for tok_raw in sql_src.words
    tok = strip_sql_token(tok_raw)
    tl = tok.ascii_lowercase
    if prev_kw == "from" or prev_kw == "join"
      prev_tbl = tok
      aliases = aliases.set(tok, tok)
      prev_kw = ""
    else if not prev_tbl.empty? and tl != "on" and tl != "where" and tl != "join" and tl != "left" and tl != "right" and tl != "inner" and tl != "cross" and tl != "as"
      aliases = aliases.set(tok, prev_tbl)
      prev_tbl = ""
    else if tl == "from" or tl == "join"
      prev_kw = tl
      prev_tbl = ""
    else if tl != "as"
      prev_tbl = ""
    end
  end

  upper = sql_src.ascii_uppercase
  return ([], []) if not (upper.contains?("SELECT") and upper.contains?("FROM"))
  sel_prefix = (upper.split("SELECT").first or "").chars.size + 6
  from_end = (upper.split("FROM").first or "").chars.size
  return ([], []) if from_end <= sel_prefix

  proj = Text.from_chars(sql_src.chars.drop(sel_prefix).take(from_end - sel_prefix))
  var cols = []
  var edges = []
  for item_raw in proj.split(",")
    item = item_raw.trim
    continue if item.empty?
    words_list = item.words
    last_w = (words_list.last or "").trim
    cname = if last_w.contains?(".")
      (last_w.split(".").last or last_w).trim
    else
      last_w
    end
    continue if cname.empty? or cname == "*"

    # Find dotted source token (`e.gpa` or `s.cohort_year`) inside the expression
    var src_col = cname
    var src_tbl = deps.first or ""
    for w in words_list
      clean_w = strip_sql_token(w)
      if clean_w.contains?(".")
        parts = clean_w.split(".")
        al = strip_sql_token(parts.get(0) or "")
        col_part = strip_sql_token(parts.get(1) or "")
        if not col_part.empty?
          src_col = col_part
        end
        case aliases.get(al)
          Some(resolved_tbl):
            matched_dep = deps.find(fn(d) d == resolved_tbl or resolved_tbl.ends_with?(".#{d}") end) or resolved_tbl
            src_tbl = matched_dep
          None: Unit
        end
      end
    end

    stags = ((upstream_tags.get(src_tbl) or {}).get(src_col)) or []
    if not src_tbl.empty?
      edges = edges.append(
        ColumnEdge(
          from_asset: src_tbl,
          from_column: src_col,
          to_asset: asset_key,
          to_column: cname,
          tags: stags,
          via: "sql_fallback"
        )
      )
    end
    cols = cols.append(
      ColumnMeta(name: cname, ty: "Sql", tags: stags.unique.sort, schema_name: asset_key)
    )
  end
  (cols, edges)
end

fn parse_sqlkeel_check(stdout: Text, exit_code: Int) : (Bool, List(Text))
  var diags = []
  case Json.parse(stdout)
    Ok(j):
      issues_arr = case j.list_at("issues")
        Some(xs): xs
        None: j.list_at("errors") or []
      end
      for issue in issues_arr
        sev = issue.text_at("severity") or "error"
        msg = issue.text_at("message") or issue.to_text
        if sev == "error" or exit_code != 0
          diags = diags.append("[#{sev}] #{msg}")
        end
      end
    Error(_):
      if exit_code != 0 and not stdout.trim.empty?
        diags = [stdout.trim]
      end
  end
  (exit_code == 0 and diags.empty?, diags)
end

## Introspects one asset (`dana check`/`explain` or `sqlkeel check`/`lineage`) and synthesizes column edges.
fn introspect_asset(
  rf: ReadFiles,
  cmd: Command,
  net: Network,
  env: Env,
  m: Manifest,
  asset: AssetDef,
  upstream_cols: Map(Text, Map(Text, List(Text)))
) : AssetIntrospection
  case asset.kind
    DanaAsset(file: path, allow_export: _, dialect: dialect, args: _):
      src_txt = case rf.read_text(path)
        Ok(t): t
        Error(_): ""
      end
      schema_cols = parse_dana_schemas(src_txt)
      var chk_args = ["check", "--json"]
      case m.project.policy
        Some(pol): chk_args = chk_args.concat(["--policy", pol])
        None: Unit
      end
      chk_args = chk_args.append(path)
      (policy_ok, diags) = case Proc.run_proc(cmd, net, env, [], m.project.dana_bin, chk_args, 20)
        Ok(out): parse_dana_check_diags(out.stdout, out.stderr, out.status)
        Error(e): (false, ["dana check failed to run: #{e}"])
      end

      eff_exp_dialect = if dialect.trim.ascii_lowercase == "duckdb"
        "postgres"
      else
        dialect
      end
      var exp_args = ["explain", "--dialect", eff_exp_dialect]
      case m.project.policy
        Some(pol): exp_args = exp_args.concat(["--policy", pol])
        None: Unit
      end
      exp_args = exp_args.append(path)
      explain_txt = case Proc.run_proc(cmd, net, env, [], m.project.dana_bin, exp_args, 20)
        Ok(out):
          if out.status == 0: out.stdout else: "#{out.stdout}\n#{out.stderr}".trim
        Error(_): ""
      end
      (exp_tags, k_cleared, summary) = parse_dana_explain(explain_txt)
      col_tags = schema_cols.flat_map(fn(c) c.tags end)
      all_tags = col_tags.concat(exp_tags).unique.sort

      # Build same-name & upstream propagated column edges for matching column names
      var edges = []
      for col in schema_cols
        for dep in asset.deps
          dep_map = upstream_cols.get(dep) or {}
          case dep_map.get(col.name)
            Some(utags):
              edges = edges.append(
                ColumnEdge(
                  from_asset: dep,
                  from_column: col.name,
                  to_asset: asset.key,
                  to_column: col.name,
                  tags: col.tags.concat(utags).unique.sort,
                  via: "dana_schema"
                )
              )
            None: Unit
          end
        end
      end

      AssetIntrospection(
        asset_key: asset.key,
        policy_ok: policy_ok,
        diagnostics: diags,
        columns: schema_cols,
        privacy_tags: all_tags,
        k_anonymity_cleared: k_cleared,
        pushdown_summary: summary,
        explain_text: explain_txt,
        column_edges: edges
      )
    SqlAsset(file: path, dialect: dialect, db: _):
      (chk_ok, chk_diags) = case Proc.run_proc(
        cmd,
        net,
        env,
        [],
        "sqlkeel",
        ["check", "--format", "json", "--dialect", dialect, path],
        15
      )
        Ok(out): parse_sqlkeel_check(out.stdout, out.status)
        Error(_): (true, [])
      end
      lin_out = case Proc.run_proc(
        cmd,
        net,
        env,
        [],
        "sqlkeel",
        ["lineage", "--format", "json", "--dialect", dialect, path],
        15
      )
        Ok(out): if out.status == 0: out.stdout else: "{}"
        Error(_): "{}"
      end
      (raw_cols, raw_edges) = parse_sqlkeel_lineage(asset.key, asset.deps, lin_out, upstream_cols)
      (cols, edges) = if raw_cols.empty?
        sql_txt = case rf.read_text(path)
          Ok(t): t
          Error(_): ""
        end
        parse_sql_columns_fallback(asset.key, asset.deps, sql_txt, upstream_cols)
      else
        (raw_cols, raw_edges)
      end
      all_tags = cols.flat_map(fn(c) c.tags end).unique.sort
      AssetIntrospection(
        asset_key: asset.key,
        policy_ok: chk_ok,
        diagnostics: chk_diags,
        columns: cols,
        privacy_tags: all_tags,
        k_anonymity_cleared: all_tags.empty?,
        pushdown_summary: "SQL (#{dialect})",
        explain_text: lin_out,
        column_edges: edges
      )
    KeelAsset(tool: tool, args: _):
      AssetIntrospection(
        asset_key: asset.key,
        policy_ok: true,
        diagnostics: [],
        columns: [],
        privacy_tags: asset.tags,
        k_anonymity_cleared: true,
        pushdown_summary: "Keel CLI (#{tool})",
        explain_text: "",
        column_edges: []
      )
    CommandAsset(cmd: _):
      AssetIntrospection(
        asset_key: asset.key,
        policy_ok: true,
        diagnostics: [],
        columns: [],
        privacy_tags: asset.tags,
        k_anonymity_cleared: true,
        pushdown_summary: "External command",
        explain_text: "",
        column_edges: []
      )
    SourceAsset(source_key: sk, connector: conn):
      src_opt = m.sources.find(fn(s) s.key == sk end)
      (cols, summary) = case src_opt
        Some(s):
          cm = s.schema.entries.sort_by(fn(p) p.0 end).map(
            fn(p) ColumnMeta(name: p.0, ty: p.1, tags: asset.tags, schema_name: s.target_table) end
          )
          (cm, "Source (#{conn}, #{s.drift_policy})")
        None: ([], "Source (#{conn})")
      end
      AssetIntrospection(
        asset_key: asset.key,
        policy_ok: true,
        diagnostics: [],
        columns: cols,
        privacy_tags: asset.tags,
        k_anonymity_cleared: asset.tags.empty?,
        pushdown_summary: summary,
        explain_text: "",
        column_edges: []
      )
  end
end

## Runs introspection across `topo_order` to produce both per-asset reports and a unified `ColumnLineageGraph`.
fn build_lineage_graph(
  rf: ReadFiles,
  cmd: Command,
  net: Network,
  env: Env,
  m: Manifest,
  topo_order: List(Text)
) : (Map(Text, AssetIntrospection), ColumnLineageGraph)
  by_key = m.assets.map(fn(a) (a.key, a) end).to_map
  var reports = {}
  var all_edges = []
  var assets_cols = {}
  var tag_lookup = {}

  for k in topo_order
    case by_key.get(k)
      None: Unit
      Some(asset):
        rep = introspect_asset(rf, cmd, net, env, m, asset, tag_lookup)
        reports = reports.set(k, rep)
        assets_cols = assets_cols.set(k, rep.columns)
        all_edges = all_edges.concat(rep.column_edges)
        var col_map = {}
        for c in rep.columns
          col_map = col_map.set(c.name, c.tags)
        end
        tag_lookup = tag_lookup.set(k, col_map)
    end
  end
  (reports, ColumnLineageGraph(edges: all_edges, assets_columns: assets_cols))
end

## Reconstructs a `ColumnLineageGraph` directly from cached `AssetRecord` tuples
## `(key, deps, columns_json)` without parsing `.dana` files or spawning subprocesses.
fn graph_from_cached_columns(entries: List((Text, List(Text), Text))) : ColumnLineageGraph
  var assets_cols = {}
  var tag_lookup = {}

  for (akey, _deps, cols_json) in entries
    cols = case Json.decode[List(ColumnMeta)](cols_json.bytes)
      Ok(cs): cs
      Error(_): []
    end
    assets_cols = assets_cols.set(akey, cols)
    var cmap = {}
    for c in cols
      cmap = cmap.set(c.name, c.tags)
    end
    tag_lookup = tag_lookup.set(akey, cmap)
  end

  var all_edges = []
  for (akey, deps, _cols_json) in entries
    cols = assets_cols.get(akey) or []
    for col in cols
      for dep in deps
        dep_map = tag_lookup.get(dep) or {}
        case dep_map.get(col.name)
          Some(utags):
            all_edges = all_edges.append(
              ColumnEdge(
                from_asset: dep,
                from_column: col.name,
                to_asset: akey,
                to_column: col.name,
                tags: col.tags.concat(utags).unique.sort,
                via: "cached_schema"
              )
            )
          None: Unit
        end
      end
    end
  end

  ColumnLineageGraph(edges: all_edges, assets_columns: assets_cols)
end

## Computes upstream & downstream column blast radius for `(asset, column)`.
fn column_blast_radius(graph: ColumnLineageGraph, asset: Text, column: Text) : BlastRadius
  var up_edges = []
  var up_q = [(asset, column)]
  var seen_up = Set.empty
  while not up_q.empty?
    (cur_a, cur_c) = up_q.first or ("", "")
    up_q = up_q.drop(1)
    nid = "#{cur_a}.#{cur_c}"
    if not seen_up.has?(nid)
      seen_up = seen_up.add(nid)
      for e in graph.edges
        if e.to_asset == cur_a and e.to_column == cur_c
          up_edges = up_edges.append(e)
          up_q = up_q.append((e.from_asset, e.from_column))
        end
      end
    end
  end

  var down_edges = []
  var down_q = [(asset, column)]
  var seen_down = Set.empty
  while not down_q.empty?
    (cur_a, cur_c) = down_q.first or ("", "")
    down_q = down_q.drop(1)
    nid = "#{cur_a}.#{cur_c}"
    if not seen_down.has?(nid)
      seen_down = seen_down.add(nid)
      for e in graph.edges
        if e.from_asset == cur_a and e.from_column == cur_c
          down_edges = down_edges.append(e)
          down_q = down_q.append((e.to_asset, e.to_column))
        end
      end
    end
  end

  var tags = []
  for col in graph.assets_columns.get(asset) or []
    if col.name == column
      tags = tags.concat(col.tags)
    end
  end
  for e in up_edges.concat(down_edges)
    tags = tags.concat(e.tags)
  end
  BlastRadius(
    asset: asset,
    column: column,
    upstream: up_edges,
    downstream: down_edges,
    tags: tags.unique.sort
  )
end

test "introspects Dana schema + explain tags and SQLKeel column lineage into a queryable graph"
  dana_src = """
    schema CohortRow
      student_id: Text [pii]
      gpa: Float [ferpa]
      term: Text
    end
    """
  cols = parse_dana_schemas(dana_src)
  assert cols.size == 3
  assert (cols.get(0) or stop "c0").tags == ["pii"]
  assert (cols.get(1) or stop "c1").tags == ["ferpa"]

  (etags, k_ok, sum) = parse_dana_explain(
    "[PUSHDOWN BOUNDARY: SQLite table]\nSELECT student_id FROM students\nCOARSEN Derive(band <- gpa, allow=3): tags=[ferpa], bucketed=true (eligible for clearance under suppress_small_groups)"
  )
  assert etags == ["ferpa"]
  assert k_ok
  assert sum == "SQL pushdown active"

  lin_json = "{\"models\":[{\"model\":\"stg_enroll\",\"columns\":[{\"name\":\"gpa\",\"sources\":[{\"table\":\"raw_cohort\",\"column\":\"gpa\"}]},{\"name\":\"term\",\"sources\":[{\"table\":\"raw_cohort\",\"column\":\"term\"}]}]}]}"
  m = case Config.parse_manifest_text(
    """
    [project]
    name = "lin"
    policy = "dana.policy"

    [asset.raw_cohort]
    dana = "raw.dana"

    [asset.stg_enroll]
    sql = "stg.sql"
    deps = ["raw_cohort"]
    """,
    Env.of({})
  )
    Ok(v): v
    Error(_): stop "m"
  end

  files = Files.in_memory({
    "dana.policy": "version 1\nmin_group_size 10\n",
    "raw.dana": dana_src,
    "stg.sql": "SELECT gpa, term FROM raw_cohort;"
  })
  cmd = Command.fake(
    Command.replies([
      (Command.spec("dana", ["check", "--json", "--policy", "dana.policy", "raw.dana"]), Command.ok_output("[]")),
      (Command.spec("dana", ["explain", "--dialect", "postgres", "--policy", "dana.policy", "raw.dana"]), Command.ok_output("OUTPUT: SENSITIVE [pii, ferpa]")),
      (Command.spec("sqlkeel", ["check", "--format", "json", "--dialect", "sqlite", "stg.sql"]), Command.ok_output("{\"issues\":[]}")),
      (Command.spec("sqlkeel", ["lineage", "--format", "json", "--dialect", "sqlite", "stg.sql"]), Command.ok_output(lin_json))
    ])
  )
  (reps, graph) = build_lineage_graph(
    files.read_only,
    cmd,
    Network.fake(Http.replies([])),
    Env.of({}),
    m,
    ["raw_cohort", "stg_enroll"]
  )
  assert (reps.get("raw_cohort") or stop "raw").policy_ok
  br = column_blast_radius(graph, "raw_cohort", "gpa")
  assert br.downstream.size == 1
  assert br.tags == ["ferpa"]
end
