## Topological DAG planner, execution wave builder, selectors, Mermaid renderer, and
## SHA-256 content-addressed staleness / virtual-environment fingerprinting.
module Engine.Dag
expose StalenessStatus(..),
AssetPlanNode(..),
ExecutionPlan(..),
DagError(..),
staleness_text,
dag_err_text,
plan_execution,
to_mermaid,
select_asset_keys,
build_fingerprints

use Crypto
use Manifest.Config{AssetDef, AssetKind, Manifest}

enum StalenessStatus
  Fresh
  CodeChanged
  UpstreamNewer
  CheckFailed
  NeverMaterialized
end

struct AssetPlanNode
  key: Text
  wave: Int
  deps: List(Text)
  code_hash: Text
  plan_fingerprint: Text
  fp8: Text
  staleness: StalenessStatus
  reason: Text
end

struct ExecutionPlan
  waves: List(List(Text))
  topo_order: List(Text)
  selected: List(Text)
  nodes: Map(Text, AssetPlanNode)
end

enum DagError
  MissingDependency(asset: Text, dep: Text)
  UnknownAssetSelector(selector: Text)
  CycleDetected(cycle: List(Text))
end

fn staleness_text(s: StalenessStatus) : Text
  case s
    Fresh: "fresh"
    CodeChanged: "code_changed"
    UpstreamNewer: "upstream_newer"
    CheckFailed: "check_failed"
    NeverMaterialized: "never_materialized"
  end
end

fn dag_err_text(e: DagError) : Text
  case e
    MissingDependency(asset: a, dep: d): "asset '#{a}' depends on unknown asset '#{d}'"
    UnknownAssetSelector(selector: s): "unknown asset in selector '#{s}'"
    CycleDetected(cycle: c): "dependency cycle detected involving: #{c.join(", ")}"
  end
end

fn sha256_hex(txt: Text) : Text
  Crypto.sha256(txt.bytes).to_hex
end

fn first_n_chars(s: Text, n: Int) : Text
  Text.from_chars(s.chars.take(n))
end

fn asset_source_file(kind: AssetKind) : Option(Text)
  case kind
    DanaAsset(file: f, allow_export: _, dialect: _, args: _): Some(f)
    SqlAsset(file: f, dialect: _, db: _): Some(f)
    KeelAsset(tool: _, args: _): None
    CommandAsset(cmd: _): None
    SourceAsset(source_key: _, connector: _): None
  end
end

## Validates DAG acyclicity, runs deterministic Kahn topological waves, and builds fingerprints.
fn topo_waves(assets: List(AssetDef)) : Result((List(List(Text)), List(Text)), DagError)
  by_key = assets.map(fn(a) (a.key, a) end).to_map
  var in_deg = {}
  var children = {}

  for a in assets
    in_deg = in_deg.set(a.key, a.deps.unique.size)
    if not children.has?(a.key)
      children = children.set(a.key, [])
    end
    for d in a.deps.unique
      if not by_key.has?(d)
        return Error(MissingDependency(asset: a.key, dep: d))
      end
      prev_c = children.get(d) or []
      children = children.set(d, prev_c.append(a.key))
    end
  end

  var ready = in_deg.entries.filter(fn(p) p.1 == 0 end).map(fn(p) p.0 end).sort
  var waves = []
  var topo = []

  while not ready.empty?
    waves = waves.append(ready)
    topo = topo.concat(ready)
    var next_ready = []
    for k in ready
      for ch in children.get(k) or []
        rem = (in_deg.get(ch) or 0) - 1
        in_deg = in_deg.set(ch, rem)
        if rem == 0
          next_ready = next_ready.append(ch)
        end
      end
    end
    ready = next_ready.unique.sort
  end

  if topo.size != assets.size
    stuck = in_deg.entries.filter(fn(p) p.1 > 0 end).map(fn(p) p.0 end).sort
    return Error(CycleDetected(cycle: stuck))
  end
  Ok((waves, topo))
end

fn read_opt_text(rf: ReadFiles, path: Text) : Text
  case rf.read_text(path)
    Ok(t): t
    Error(_): ""
  end
end

## Computes content-addressed code_hash, plan_fingerprint (`__fp8`), and staleness against stored state.
## `last_state` maps `asset_key -> (code_hash, plan_fingerprint, checks_passed?)`.
fn build_fingerprints(
  rf: ReadFiles,
  m: Manifest,
  topo_order: List(Text),
  waves: List(List(Text)),
  last_state: Map(Text, (Text, Text, Bool))
) : Map(Text, AssetPlanNode)
  by_key = m.assets.map(fn(a) (a.key, a) end).to_map
  policy_bytes = case m.project.policy
    Some(p): read_opt_text(rf, p)
    None: ""
  end
  lock_bytes = case m.project.schema_lock
    Some(l): read_opt_text(rf, l)
    None: ""
  end

  var wave_of = {}
  for (wi, wkeys) in waves.enumerate
    for wk in wkeys
      wave_of = wave_of.set(wk, wi)
    end
  end

  var nodes = {}
  for key in topo_order
    case by_key.get(key)
      None: Unit
      Some(a):
        src_txt = case asset_source_file(a.kind)
          Some(path): read_opt_text(rf, path)
          None: ""
        end
        code_input = [
          a.raw_toml_sig,
          src_txt,
          policy_bytes,
          lock_bytes
        ].join("\n---\n")
        code_hash = sha256_hex(code_input)

        var up_fps = []
        var any_up_changed = false
        for dep in a.deps.unique.sort
          case nodes.get(dep)
            Some(dn):
              up_fps = up_fps.append("#{dep}:#{dn.plan_fingerprint}")
              case last_state.get(dep)
                Some((_, prev_up_fp, _)):
                  if prev_up_fp != dn.plan_fingerprint
                    any_up_changed = true
                  end
                None: any_up_changed = true
              end
            None: Unit
          end
        end

        plan_fp = sha256_hex("#{code_hash}|#{up_fps.join(",")}")
        fp8 = first_n_chars(plan_fp, 8)

        (staleness, reason) = case last_state.get(key)
          None: (NeverMaterialized, "no prior materialization")
          Some((prev_ch, prev_fp, checks_ok)):
            if not checks_ok
              (CheckFailed, "blocking check failed on last run")
            else if prev_ch != code_hash
              (CodeChanged, "source/policy/config changed")
            else if any_up_changed or prev_fp != plan_fp
              (UpstreamNewer, "upstream dependency changed")
            else
              (Fresh, "up to date")
            end
        end

        nodes = nodes.set(
          key,
          AssetPlanNode(
            key: key,
            wave: wave_of.get(key) or 0,
            deps: a.deps,
            code_hash: code_hash,
            plan_fingerprint: plan_fp,
            fp8: fp8,
            staleness: staleness,
            reason: reason
          )
        )
    end
  end
  nodes
end

fn collect_ancestors(by_key: Map(Text, AssetDef), target: Text) : Set(Text)
  var visited = Set.empty
  var queue = [target]
  while not queue.empty?
    cur = queue.first or ""
    queue = queue.drop(1)
    if not visited.has?(cur)
      visited = visited.add(cur)
      case by_key.get(cur)
        Some(a): queue = queue.concat(a.deps)
        None: Unit
      end
    end
  end
  visited
end

fn collect_descendants(children: Map(Text, List(Text)), target: Text) : Set(Text)
  var visited = Set.empty
  var queue = [target]
  while not queue.empty?
    cur = queue.first or ""
    queue = queue.drop(1)
    if not visited.has?(cur)
      visited = visited.add(cur)
      queue = queue.concat(children.get(cur) or [])
    end
  end
  visited
end

## Expands selectors (`asset`, `+asset`, `asset+`, `+asset+`), `--from`, and `--stale`.
fn select_asset_keys(
  m: Manifest,
  topo_order: List(Text),
  nodes: Map(Text, AssetPlanNode),
  selectors: List(Text),
  from_asset: Option(Text),
  stale_only?: Bool
) : Result(List(Text), DagError)
  by_key = m.assets.map(fn(a) (a.key, a) end).to_map
  var children = {}
  for a in m.assets
    for d in a.deps.unique
      children = children.set(d, (children.get(d) or []).append(a.key))
    end
  end

  var picked = Set.empty
  if selectors.empty? and from_asset is None and not stale_only?
    for k in topo_order
      picked = picked.add(k)
    end
    return Ok(topo_order)
  end

  for raw in selectors
    s = raw.trim
    continue if s.empty?
    inc_up = s.starts_with?("+")
    inc_down = s.ends_with?("+")
    trimmed_up = s.drop_prefix("+") or s
    core = trimmed_up.drop_suffix("+") or trimmed_up
    if not by_key.has?(core)
      return Error(UnknownAssetSelector(selector: raw))
    end
    picked = picked.add(core)
    if inc_up
      picked = picked.union(collect_ancestors(by_key, core))
    end
    if inc_down
      picked = picked.union(collect_descendants(children, core))
    end
  end

  case from_asset
    Some(fa):
      clean = fa.trim
      if not clean.empty?
        if not by_key.has?(clean)
          return Error(UnknownAssetSelector(selector: clean))
        end
        picked = picked.union(collect_descendants(children, clean))
      end
    None: Unit
  end

  if stale_only?
    for k in topo_order
      case nodes.get(k)
        Some(n):
          if not (n.staleness is Fresh)
            picked = picked.union(collect_descendants(children, k))
          end
        None: Unit
      end
    end
  end

  Ok(topo_order.filter(fn(k) picked.has?(k) end))
end

## Full execution planning combining topological waves, fingerprinting, staleness, and selection.
fn plan_execution(
  rf: ReadFiles,
  m: Manifest,
  last_state: Map(Text, (Text, Text, Bool)),
  selectors: List(Text),
  from_asset: Option(Text),
  stale_only?: Bool
) : Result(ExecutionPlan, DagError)
  (waves, topo) = try topo_waves(m.assets)
  nodes = build_fingerprints(rf, m, topo, waves, last_state)
  selected = try select_asset_keys(m, topo, nodes, selectors, from_asset, stale_only?)
  selected_set = selected.to_set
  filtered_waves = waves.map(fn(w) w.filter(fn(k) selected_set.has?(k) end) end)
    .filter(fn(w) not w.empty? end)
  Ok(ExecutionPlan(waves: filtered_waves, topo_order: topo, selected: selected, nodes: nodes))
end

## Renders a Mermaid `flowchart LR` representation of the planned asset graph.
fn to_mermaid(m: Manifest, plan: ExecutionPlan) : Text
  var lines = ["flowchart LR"]
  by_group = m.assets.group_by(fn(a) a.group end)
  for (grp, grp_assets) in by_group.entries
    safe_g = grp.replace("-", "_").replace(" ", "_")
    lines = lines.append("  subgraph #{safe_g}[\"#{grp}\"]")
    for a in grp_assets
      fp = case plan.nodes.get(a.key)
        Some(n): n.fp8
        None: "pending"
      end
      tag = Config.asset_kind_tag(a.kind)
      lines = lines.append("    #{a.key}[\"#{a.key}\\n[#{tag} | #{fp}]\"]")
    end
    lines = lines.append("  end")
  end
  for a in m.assets
    for d in a.deps.unique
      lines = lines.append("  #{d} --> #{a.key}")
    end
  end
  lines.join("\n")
end

fn must_manifest(src: Text, env: Env) : Manifest
  case Config.parse_manifest_text(src, env)
    Ok(m): m
    Error(_): stop "manifest"
  end
end

fn must_plan(rf: ReadFiles, m: Manifest, prev: Map(Text, (Text, Text, Bool)), stale: Bool) : ExecutionPlan
  case plan_execution(rf, m, prev, [], None, stale)
    Ok(p): p
    Error(_): stop "plan"
  end
end

test "DAG computes deterministic waves, catches cycles, and tracks content-addressed staleness"
  files = Files.in_memory({
    "sql/stg.sql": "SELECT id, term FROM raw;",
    "dana/mart.dana": "module Mart\nfn main() : Int\n  0\nend\n"
  })
  m = must_manifest(
    """
    [project]
    name = "demo"

    [asset.raw_ingest]
    cmd = "echo raw"

    [asset.stg]
    sql = "sql/stg.sql"
    deps = ["raw_ingest"]

    [asset.mart]
    dana = "dana/mart.dana"
    deps = ["stg"]
    """,
    Env.of({})
  )

  p0 = must_plan(files.read_only, m, {}, false)
  assert p0.waves == [["raw_ingest"], ["stg"], ["mart"]]
  n_raw = p0.nodes.get("raw_ingest") or stop "raw"
  n_stg = p0.nodes.get("stg") or stop "stg"
  n_mart = p0.nodes.get("mart") or stop "mart"
  assert n_stg.staleness == NeverMaterialized

  prev = {
    "raw_ingest": (n_raw.code_hash, n_raw.plan_fingerprint, true),
    "stg": (n_stg.code_hash, n_stg.plan_fingerprint, true),
    "mart": (n_mart.code_hash, n_mart.plan_fingerprint, true)
  }
  p1 = must_plan(files.read_only, m, prev, true)
  assert p1.selected == []

  # Mutating stg SQL marks stg CodeChanged and downstream mart UpstreamNewer
  case files.write_text("sql/stg.sql", "SELECT id, term, gpa FROM raw;")
    Ok(_): Unit
    Error(_): stop "write"
  end
  p2 = must_plan(files.read_only, m, prev, true)
  assert p2.selected == ["stg", "mart"]
  assert (p2.nodes.get("stg") or stop "s").staleness == CodeChanged
  assert (p2.nodes.get("mart") or stop "m").staleness == UpstreamNewer

  mmd = to_mermaid(m, p2)
  assert mmd.contains?("stg --> mart")

  # Cycle detection
  m_cyc = must_manifest(
    """
    [asset.a]
    cmd = "echo a"
    deps = ["b"]

    [asset.b]
    cmd = "echo b"
    deps = ["a"]
    """,
    Env.of({})
  )
  assert plan_execution(files.read_only, m_cyc, {}, [], None, false) is Error(CycleDetected(cycle: _))
end
