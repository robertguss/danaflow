## Automated PR Data Impact & Semantic Metric Diff Engine (`danaflow ci-diff`).
## Executes modified assets + downstream dependents inside an isolated named PR Virtual
## Environment (`pr_<N>`), computes schema/row diffs + governed Metric KPI deltas + FERPA
## k-anonymity regression checks, embeds a cryptographic MoDB proof hash, and optionally
## posts/updates an idempotent GitHub PR comment via `bin/danaflow-github.py`.
module Engine.CiDiff
expose CiDiffOptions(..),
MetricDiffItem(..),
GithubCommentReceipt(..),
CiDiffReport(..),
sanitize_env_name,
match_changed_files_to_selectors,
render_markdown,
github_actions_workflow_yaml,
run_ci_diff

use Command
use Engine.Diff
use Engine.Metrics
use Engine.Proc
use Engine.Runner
use Engine.Scrub
use Http
use Json
use Manifest.Config{AssetKind, Manifest, parse_manifest_text}
use Store.ControlPlane
use Store.Schema{db_path}

struct CiDiffOptions
  base_env: Text
  head_env: Text
  selectors: List(Text)
  git_diff_ref: Option(Text)
  stale_only: Bool
  all_metrics: Bool
  fail_on_breaking: Bool
  github_pr: Option(Int)
  github_repo: Option(Text)
  github_api_base: Option(Text)
end

struct MetricDiffItem
  metric_key: Text
  label: Text
  asset_key: Text
  format: Text
  base_value: Option(Float)
  head_value: Option(Float)
  delta: Option(Float)
  delta_pct: Option(Float)
  base_group_size: Option(Int)
  head_group_size: Option(Int)
  base_suppressed_groups: Int
  head_suppressed_groups: Int
  min_group_size_enforced: Int
  ferpa_regression: Bool
  status: Text
  note: Text
end

struct GithubCommentReceipt
  action: Text
  comment_id: Int
  html_url: Text
end

struct CiDiffReport
  project_name: Text
  base_env: Text
  head_env: Text
  run_id: Option(Text)
  world_id: Option(Text)
  status: Text
  exit_code: Int
  changed_files: List(Text)
  selected_assets: List(Text)
  asset_diffs: List(Diff.AssetDiffSummary)
  metric_diffs: List(MetricDiffItem)
  breaking_changes: List(Text)
  warnings: List(Text)
  failed_steps: List(Text)
  quarantine_total: Int
  ledger_verified: Bool
  ledger_tip_hash: Text
  ledger_entries: Int
  github_comment: Option(GithubCommentReceipt)
  markdown: Text
end

fn github_helper_path(env: Env) : Text
  root = (env.get("DANAFLOW_ROOT") or ".").trim
  if root.empty? or root == "."
    "bin/danaflow-github.py"
  else
    "#{root}/bin/danaflow-github.py"
  end
end

## Normalizes arbitrary branch/PR identifiers into safe SQL schema / Virtual Env identifiers.
fn sanitize_env_name(raw: Text) : Text
  var chars_out = []
  for ch in raw.trim.chars
    if ch.ascii_letter? or ch.ascii_digit? or ch == '_'
      chars_out = chars_out.append(ch.to_text)
    else if ch == '-' or ch == '.' or ch == '/'
      chars_out = chars_out.append("_")
    end
  end
  joined = chars_out.join("")
  if joined.empty?
    "pr_stage"
  else
    first_c = joined.chars.first or 'p'
    if first_c.ascii_digit?: "pr_#{joined}" else: joined
  end
end

fn normalize_rel_path(p: Text) : Text
  t = p.trim.replace("\\", "/")
  case t.drop_prefix("./")
    Some(s): s.trim
    None: t
  end
end

## Maps changed repository file paths to asset selectors (`key+` for impacted assets + downstream)
## and reports whether project-wide config/policy/lock files changed.
fn match_changed_files_to_selectors(m: Manifest, files: List(Text)) : (List(Text), Bool)
  norm_files = files.map(normalize_rel_path).filter(fn(f) not f.empty? end).unique
  var config_changed = false
  pol_norm = case m.project.policy
    Some(p): normalize_rel_path(p)
    None: ""
  end
  lock_norm = case m.project.schema_lock
    Some(l): normalize_rel_path(l)
    None: ""
  end

  for f in norm_files
    if f == "danaflow.toml" or f.ends_with?("/danaflow.toml") or (not pol_norm.empty? and f == pol_norm) or (
      not lock_norm.empty? and f == lock_norm
    )
      config_changed = true
    end
  end

  src_paths = m.sources.map(fn(s) (s.key, normalize_rel_path(s.path or "")) end).to_map
  var selectors = []
  for a in m.assets
    asset_file = case a.kind
      DanaAsset(file: fp, allow_export: _, dialect: _): normalize_rel_path(fp)
      SqlAsset(file: fp, dialect: _, db: _): normalize_rel_path(fp)
      SourceAsset(source_key: sk, connector: _): src_paths.get(sk) or ""
      KeelAsset(tool: _, args: _) | CommandAsset(cmd: _): ""
    end
    if not asset_file.empty? and norm_files.contains?(asset_file)
      selectors = selectors.append("#{a.key}+")
    end
  end
  (selectors.unique, config_changed)
end

fn fmt_float(x: Float) : Text
  if x.nan? or x.infinite?
    return "#{x}"
  end
  case (x * 100.0).round.to_decimal
    Some(d):
      case d.to_int
        Some(n):
          if n == 0
            "0"
          else
            sign = if n < 0: "-" else: ""
            a = n.abs
            whole = a / 100
            frac = a % 100
            if frac == 0
              "#{sign}#{whole}"
            else if frac < 10
              "#{sign}#{whole}.0#{frac}"
            else if frac % 10 == 0
              "#{sign}#{whole}.#{frac / 10}"
            else
              "#{sign}#{whole}.#{frac}"
            end
          end
        None: "#{x}"
      end
    None: "#{x}"
  end
end

fn fmt_opt_float(v: Option(Float), fmt: Text) : Text
  case v
    None: "—"
    Some(x):
      s = fmt_float(x)
      if fmt == "percent": "#{s}%" else: s
  end
end

fn fmt_signed_delta(v: Option(Float), pct: Option(Float)) : Text
  case v
    None: "—"
    Some(d):
      sign = if d > 0.0: "+" else: ""
      base = "#{sign}#{fmt_float(d)}"
      case pct
        Some(p):
          psign = if p > 0.0: "+" else: ""
          "#{base} (#{psign}#{fmt_float(p)}%)"
        None: base
      end
  end
end

## Renders an idempotent, GitHub-Flavored Markdown PR impact summary with marker comment.
fn render_markdown(r: CiDiffReport) : Text
  marker = "<!-- danaflow-ci-diff:#{r.head_env} -->"
  badge = if r.status == "fail"
    "FAIL"
  else if r.status == "warn"
    "WARN"
  else
    "PASS"
  end
  short_tip = if r.ledger_tip_hash.empty?
    "uninitialized"
  else
    Text.from_chars(r.ledger_tip_hash.chars.take(12))
  end

  var lines = [
    marker,
    "### DanaFlow PR Data Impact & Metric Diff — **#{badge}**",
    "",
    "- **Project:** `#{r.project_name}`",
    "- **Environments:** `#{r.base_env}` -> `#{r.head_env}`"
  ]
  case r.run_id
    Some(rid): lines = lines.append("- **Run ID:** `#{rid}`")
    None: Unit
  end
  case r.world_id
    Some(wid): lines = lines.append("- **Stage World:** `#{wid}`")
    None: Unit
  end
  verified_lbl = if r.ledger_verified: "VERIFIED" else: "PENDING"
  lines = lines.append(
    "- **Ledger Proof:** #{verified_lbl} (`#{short_tip}`, #{r.ledger_entries} entries) · **Quarantined rows:** #{r.quarantine_total}"
  )

  if not r.changed_files.empty?
    lines = lines.append("- **Changed files:** #{r.changed_files.map(fn(f) "`#{f}`" end).join(", ")}")
  end

  if not r.failed_steps.empty?
    lines = lines.concat(["", "#### Failed Steps", ""])
    for fs in r.failed_steps
      lines = lines.append("- `#{fs}`")
    end
  end

  if not r.breaking_changes.empty?
    lines = lines.concat(["", "#### Breaking Changes & Governance Regressions", ""])
    for bc in r.breaking_changes
      lines = lines.append("- #{bc}")
    end
  end

  if not r.warnings.empty?
    lines = lines.concat(["", "#### Warnings", ""])
    for w in r.warnings
      lines = lines.append("- #{w}")
    end
  end

  if r.selected_assets.empty?
    lines = lines.concat([
      "",
      "No DanaFlow data assets were affected by this change."
    ])
  else
    lines = lines.concat([
      "",
      "#### Asset & Schema Impact (#{r.asset_diffs.size})",
      "",
      "| Asset | Base Rows | #{r.head_env} Rows | Delta | Schema Changes |",
      "| --- | ---: | ---: | ---: | --- |"
    ])
    for ad in r.asset_diffs
      br = case ad.before_rows
        Some(n): "#{n}"
        None: "—"
      end
      ar = case ad.after_rows
        Some(n): "#{n}"
        None: "—"
      end
      dr = case ad.delta_rows
        Some(d): if d > 0: "+#{d}" else: "#{d}"
        None: "—"
      end
      var chgs = []
      if not ad.added_columns.empty?
        chgs = chgs.append("+#{ad.added_columns.join(", +")}")
      end
      if not ad.removed_columns.empty?
        chgs = chgs.append("-#{ad.removed_columns.join(", -")} (BREAKING)")
      end
      if ad.fanout_warning
        chgs = chgs.append("FANOUT")
      end
      chg_txt = if chgs.empty?: (ad.notes.first or "no schema diff") else: chgs.join("; ")
      lines = lines.append("| `#{ad.asset_key}` | #{br} | #{ar} | #{dr} | #{chg_txt} |")
    end
  end

  if not r.metric_diffs.empty?
    lines = lines.concat([
      "",
      "#### Governed Semantic Metric KPI Deltas (#{r.metric_diffs.size})",
      "",
      "| Metric | Asset | #{r.base_env} | #{r.head_env} | Delta | k-Anon Suppressed |",
      "| --- | --- | ---: | ---: | ---: | --- |"
    ])
    for md in r.metric_diffs
      kanon = if md.ferpa_regression
        "REGRESSION (#{md.base_suppressed_groups} -> #{md.head_suppressed_groups}, k>=#{md.min_group_size_enforced})"
      else
        "#{md.base_suppressed_groups} -> #{md.head_suppressed_groups} (k>=#{md.min_group_size_enforced})"
      end
      lines = lines.append(
        "| `#{md.metric_key}` | `#{md.asset_key}` | #{fmt_opt_float(md.base_value, md.format)} | #{fmt_opt_float(md.head_value, md.format)} | #{fmt_signed_delta(md.delta, md.delta_pct)} | #{kanon} |"
      )
    end
  end

  lines.join("\n")
end

## Generates a zero-cost GitHub Actions workflow YAML template for PR data impact diffs.
fn github_actions_workflow_yaml(project_name: Text) : Text
  [
    "# Generated by DanaFlow (`danaflow init --ci`) for #{project_name}",
    "name: DanaFlow PR Data Impact & Metric Diff",
    "",
    "on:",
    "  pull_request:",
    "    branches: [main, master]",
    "",
    "permissions:",
    "  contents: read",
    "  pull-requests: write",
    "",
    "jobs:",
    "  danaflow-ci-diff:",
    "    runs-on: ubuntu-latest",
    "    steps:",
    "      - uses: actions/checkout@v4",
    "        with:",
    "          fetch-depth: 0",
    "",
    "      - name: Run PR Impact & Governed Metric Diff",
    "        env:",
    "          GITHUB_TOKEN: ${{ secrets.GITHUB_TOKEN }}",
    "        run: |",
    "          PR_NUM=\"${{ github.event.pull_request.number }}\"",
    "          danaflow ci-diff \\",
    "            --base prod \\",
    "            --head \"pr_${PR_NUM}\" \\",
    "            --git-diff \"origin/${{ github.base_ref }}\" \\",
    "            --fail-on-breaking \\",
    "            --markdown \\",
    "            --github-pr \"${PR_NUM}\" \\",
    "            --output danaflow-ci-diff.md",
    "          cat danaflow-ci-diff.md >> \"$GITHUB_STEP_SUMMARY\""
  ].join("\n")
end

fn extract_row_float(row: Json, key: Text) : Option(Float)
  case row
    Json.Object(m):
      case m.get(key)
        Some(Json.Number(num)): num.to_float
        Some(Json.Null) | Some(Json.Boolean(_)) | Some(Json.String(_)) | Some(Json.Array(_)) | Some(
          Json.Object(_)
        ) | None: None
      end
    Json.Null | Json.Boolean(_) | Json.Number(_) | Json.String(_) | Json.Array(_): None
  end
end

fn detect_git_changed_files(cmd: Command, net: Network, env: Env, raw_ref: Text) : List(Text)
  clean_ref = raw_ref.trim
  return [] if clean_ref.empty? or clean_ref.starts_with?("-")
  r1 = Proc.run_proc(cmd, net, env, [], "git", ["diff", "--name-only", clean_ref], 10)
  lines1 = case r1
    Ok(out) if out.status == 0: out.stdout.lines.map(fn(s) s.trim end).filter(fn(s) not s.empty? end)
    Ok(_) | Error(_): []
  end
  return lines1 if not lines1.empty?
  r2 = Proc.run_proc(cmd, net, env, [], "git", ["diff", "--name-only", "#{clean_ref}...HEAD"], 10)
  case r2
    Ok(out) if out.status == 0: out.stdout.lines.map(fn(s) s.trim end).filter(fn(s) not s.empty? end)
    Ok(_) | Error(_): []
  end
end

fn make_empty_report(
  proj_name: Text,
  base_env: Text,
  head_env: Text,
  changed_files: List(Text),
  tip_hash: Text,
  entries: Int,
  verified: Bool
) : CiDiffReport
  draft = CiDiffReport(
    project_name: proj_name,
    base_env: base_env,
    head_env: head_env,
    run_id: None,
    world_id: None,
    status: "pass",
    exit_code: 0,
    changed_files: changed_files,
    selected_assets: [],
    asset_diffs: [],
    metric_diffs: [],
    breaking_changes: [],
    warnings: [],
    failed_steps: [],
    quarantine_total: 0,
    ledger_verified: verified,
    ledger_tip_hash: tip_hash,
    ledger_entries: entries,
    github_comment: None,
    markdown: ""
  )
  CiDiffReport(
    project_name: draft.project_name,
    base_env: draft.base_env,
    head_env: draft.head_env,
    run_id: draft.run_id,
    world_id: draft.world_id,
    status: draft.status,
    exit_code: draft.exit_code,
    changed_files: draft.changed_files,
    selected_assets: draft.selected_assets,
    asset_diffs: draft.asset_diffs,
    metric_diffs: draft.metric_diffs,
    breaking_changes: draft.breaking_changes,
    warnings: draft.warnings,
    failed_steps: draft.failed_steps,
    quarantine_total: draft.quarantine_total,
    ledger_verified: draft.ledger_verified,
    ledger_tip_hash: draft.ledger_tip_hash,
    ledger_entries: draft.ledger_entries,
    github_comment: draft.github_comment,
    markdown: render_markdown(draft)
  )
end

fn post_github_pr_comment(
  files: Files,
  cmd: Command,
  net: Network,
  env: Env,
  opts: CiDiffOptions,
  marker: Text,
  md: Text,
  secrets: List(Text)
) : Result(Option(GithubCommentReceipt), Text)
  pr_num = case opts.github_pr
    Some(n) if n > 0: n
    Some(_) | None: return Ok(None)
  end
  repo_raw = case opts.github_repo
    Some(r) if not r.trim.empty?: r.trim
    Some(_) | None: (env.get("GITHUB_REPOSITORY") or "").trim
  end
  return Error("posting GitHub PR comment requires --repo <owner/repo> or GITHUB_REPOSITORY env var") if repo_raw.empty?

  _mk = files.make_folder(".danaflow/runs")
  body_path = ".danaflow/runs/ci_diff_pr_#{pr_num}.md"
  _wr = try files.write_text(body_path, md).map_error(fn(e) "failed writing PR comment body: #{e}" end)

  var args = [
    github_helper_path(env),
    "comment",
    "--repo",
    repo_raw,
    "--pr",
    "#{pr_num}",
    "--marker",
    marker,
    "--body-file",
    body_path,
    "--delete-body"
  ]
  case opts.github_api_base
    Some(u) if not u.trim.empty?: args = args.concat(["--api-base", u.trim])
    Some(_) | None: Unit
  end

  res = Proc.run_proc(cmd, net, env, [], "python3", args, 30)
  case res
    Error(ce): Error(Scrub.redact_secrets("#{ce}", secrets))
    Ok(out):
      if out.status != 0
        raw_err = if out.stderr.trim.empty?: out.stdout.trim else: out.stderr.trim
        return Error(Scrub.redact_secrets(raw_err, secrets))
      end
      case Json.parse(out.stdout.trim)
        Ok(j):
          act = j.text_at("action") or "created"
          cid = j.int_at("comment_id") or 0
          url = j.text_at("html_url") or ""
          Ok(Some(GithubCommentReceipt(action: act, comment_id: cid, html_url: url)))
        Error(je):
          Error("invalid JSON from danaflow-github.py: #{je}")
      end
  end
end

## Executes impacted assets in an isolated `head_env` Virtual Environment and diffs schema,
## row counts, governed metrics, FERPA k-anonymity suppressions, and ledger provenance against `base_env`.
fn run_ci_diff(
  files: Files,
  cmd: Command,
  net: Network,
  clock: Clock,
  rng: SecureRandom,
  env: Env,
  opts: CiDiffOptions,
  principal: Text
) : Result(CiDiffReport, Text)
  mpath = Runner.manifest_path(env)
  m = try Config.load_manifest(files.read_only, mpath, env).map_error(
    fn(e) Config.config_err_text(e) end
  )
  env_name = Runner.env_name_from_env(env)
  prof = Config.active_env_profile(m, env_name)
  secrets = Scrub.collect_env_secrets(env, m.discovered_secret_vars)

  base_raw = if opts.base_env.trim.empty?: prof.virtual_env else: opts.base_env.trim
  base_env = sanitize_env_name(base_raw)
  head_raw = if opts.head_env.trim.empty?: "pr_stage" else: opts.head_env.trim
  head_env = sanitize_env_name(head_raw)

  if head_env == base_env
    return Error("head_env '#{head_env}' cannot equal base_env '#{base_env}'")
  end

  changed_files = case opts.git_diff_ref
    Some(gref) if not gref.trim.empty?: detect_git_changed_files(cmd, net, env, gref)
    Some(_) | None: []
  end
  (git_selectors, config_changed) = match_changed_files_to_selectors(m, changed_files)

  eff_selectors = if not opts.selectors.empty?
    opts.selectors.concat(git_selectors).unique
  else
    git_selectors
  end

  dbp = db_path(env)
  # If git-diff explicitly ran, no selectors matched, and config/policy did not change -> clean no-op pass
  if opts.git_diff_ref is Some(_) and eff_selectors.empty? and not config_changed
    (ver, tip, cnt) = if files.read_only.exists?(dbp)
      case ControlPlane.verify_ledger(files.read_only, dbp)
        Ok(rep): (true, rep.audit.last_hash, rep.audit.entry_count)
        Error(_): (false, "", 0)
      end
    else
      (false, "", 0)
    end
    noop = make_empty_report(m.project.name, base_env, head_env, changed_files, tip, cnt, ver)
    gh_res = try post_github_pr_comment(files, cmd, net, env, opts, head_env, noop.markdown, secrets)
    return Ok(
      CiDiffReport(
        project_name: noop.project_name,
        base_env: noop.base_env,
        head_env: noop.head_env,
        run_id: noop.run_id,
        world_id: noop.world_id,
        status: noop.status,
        exit_code: noop.exit_code,
        changed_files: noop.changed_files,
        selected_assets: noop.selected_assets,
        asset_diffs: noop.asset_diffs,
        metric_diffs: noop.metric_diffs,
        breaking_changes: noop.breaking_changes,
        warnings: noop.warnings,
        failed_steps: noop.failed_steps,
        quarantine_total: noop.quarantine_total,
        ledger_verified: noop.ledger_verified,
        ledger_tip_hash: noop.ledger_tip_hash,
        ledger_entries: noop.ledger_entries,
        github_comment: gh_res,
        markdown: noop.markdown
      )
    )
  end

  pipe_res = Runner.run_pipeline_in_venv(
    files,
    cmd,
    net,
    clock,
    rng,
    env,
    eff_selectors,
    None,
    opts.stale_only and eff_selectors.empty?,
    None,
    true,
    "PR Diff #{base_env} -> #{head_env}",
    Some(head_env),
    "ci_diff",
    principal
  )

  live_run = case pipe_res
    Ok(v): v
    Error(msg) if msg.contains?("no assets matched"):
      (ver, tip, cnt) = if files.read_only.exists?(dbp)
        case ControlPlane.verify_ledger(files.read_only, dbp)
          Ok(rep): (true, rep.audit.last_hash, rep.audit.entry_count)
          Error(_): (false, "", 0)
        end
      else
        (false, "", 0)
      end
      noop = make_empty_report(m.project.name, base_env, head_env, changed_files, tip, cnt, ver)
      gh_res = try post_github_pr_comment(files, cmd, net, env, opts, head_env, noop.markdown, secrets)
      return Ok(
        CiDiffReport(
          project_name: noop.project_name,
          base_env: noop.base_env,
          head_env: noop.head_env,
          run_id: noop.run_id,
          world_id: noop.world_id,
          status: noop.status,
          exit_code: noop.exit_code,
          changed_files: noop.changed_files,
          selected_assets: noop.selected_assets,
          asset_diffs: noop.asset_diffs,
          metric_diffs: noop.metric_diffs,
          breaking_changes: noop.breaking_changes,
          warnings: noop.warnings,
          failed_steps: noop.failed_steps,
          quarantine_total: noop.quarantine_total,
          ledger_verified: noop.ledger_verified,
          ledger_tip_hash: noop.ledger_tip_hash,
          ledger_entries: noop.ledger_entries,
          github_comment: gh_res,
          markdown: noop.markdown
        )
      )
    Error(msg): return Error(msg)
  end

  selected_assets = live_run.run_rec.selected_assets
  selected_set = selected_assets.to_set

  var failed_steps = []
  var quarantine_total = 0
  for st in live_run.steps
    if st.status != "succeeded" and st.status != "staged"
      failed_steps = failed_steps.append("#{st.asset_key} (#{st.status})")
    end
    case Json.parse(st.meta_json)
      Ok(mj):
        qr = mj.int_at("quarantine_rows") or 0
        if qr > 0
          quarantine_total += qr
        end
      Error(_): Unit
    end
  end

  var breaking = []
  var warns = []
  for ad in live_run.diffs
    if not ad.removed_columns.empty?
      breaking = breaking.append(
        "Breaking schema removal on asset '#{ad.asset_key}': removed column(s) [#{ad.removed_columns.join(", ")}]"
      )
    end
    if ad.fanout_warning
      warns = warns.append("Potential join fanout warning on '#{ad.asset_key}'")
    end
  end
  if quarantine_total > 0
    warns = warns.append("#{quarantine_total} row(s) quarantined by schema drift guard")
  end

  var mdiffs = []
  for mt in m.metrics
    if not opts.all_metrics and not selected_set.has?(mt.asset)
      continue
    end
    base_res = Metrics.execute_metric_query(
      files.read_only,
      cmd,
      net,
      env,
      m,
      Metrics.MetricQueryRequest(
        metric_key: mt.key,
        dimensions: [],
        filters: [],
        limit: 1,
        virtual_env: Some(base_env)
      )
    )
    head_res = Metrics.execute_metric_query(
      files.read_only,
      cmd,
      net,
      env,
      m,
      Metrics.MetricQueryRequest(
        metric_key: mt.key,
        dimensions: [],
        filters: [],
        limit: 1,
        virtual_env: Some(head_env)
      )
    )
    item = case (base_res, head_res)
      (Ok(br), Ok(hr)):
        b_row = br.rows.first
        h_row = hr.rows.first
        bv = case b_row
          Some(r): extract_row_float(r, "metric_value")
          None: None
        end
        hv = case h_row
          Some(r): extract_row_float(r, "metric_value")
          None: None
        end
        bgs = case b_row
          Some(r): r.int_at("group_size")
          None: None
        end
        hgs = case h_row
          Some(r): r.int_at("group_size")
          None: None
        end
        (delta_opt, pct_opt) = case (bv, hv)
          (Some(b), Some(h)):
            d = h - b
            p = if b > 0.000001 or b < -0.000001
              Some((d / b) * 100.0)
            else
              None
            end
            (Some(d), p)
          (_, _): (None, None)
        end
        reg? = (hr.suppressed_groups > br.suppressed_groups) or (
          not br.rows.empty? and hr.rows.empty? and hr.suppressed_groups > 0
        )
        if reg?
          breaking = breaking.append(
            "FERPA k-anonymity regression on metric '#{mt.key}': suppressed groups #{br.suppressed_groups} -> #{hr.suppressed_groups} (min k=#{hr.min_group_size_enforced})"
          )
        end
        MetricDiffItem(
          metric_key: mt.key,
          label: mt.label,
          asset_key: mt.asset,
          format: mt.format,
          base_value: bv,
          head_value: hv,
          delta: delta_opt,
          delta_pct: pct_opt,
          base_group_size: bgs,
          head_group_size: hgs,
          base_suppressed_groups: br.suppressed_groups,
          head_suppressed_groups: hr.suppressed_groups,
          min_group_size_enforced: hr.min_group_size_enforced,
          ferpa_regression: reg?,
          status: if reg?: "ferpa_regression" else: "compared",
          note: if reg?: "suppressed below k-anonymity floor" else: "compared cleanly"
        )
      (Error(_), Ok(hr)):
        h_row = hr.rows.first
        hv = case h_row
          Some(r): extract_row_float(r, "metric_value")
          None: None
        end
        hgs = case h_row
          Some(r): r.int_at("group_size")
          None: None
        end
        reg? = hr.suppressed_groups > 0 and hr.rows.empty?
        if reg?
          breaking = breaking.append(
            "New metric '#{mt.key}' suppressed completely under FERPA k>=#{hr.min_group_size_enforced}"
          )
        end
        MetricDiffItem(
          metric_key: mt.key,
          label: mt.label,
          asset_key: mt.asset,
          format: mt.format,
          base_value: None,
          head_value: hv,
          delta: None,
          delta_pct: None,
          base_group_size: None,
          head_group_size: hgs,
          base_suppressed_groups: 0,
          head_suppressed_groups: hr.suppressed_groups,
          min_group_size_enforced: hr.min_group_size_enforced,
          ferpa_regression: reg?,
          status: "new_metric",
          note: "new metric candidate (no #{base_env} baseline)"
        )
      (Ok(br), Error(he)):
        MetricDiffItem(
          metric_key: mt.key,
          label: mt.label,
          asset_key: mt.asset,
          format: mt.format,
          base_value: None,
          head_value: None,
          delta: None,
          delta_pct: None,
          base_group_size: None,
          head_group_size: None,
          base_suppressed_groups: br.suppressed_groups,
          head_suppressed_groups: 0,
          min_group_size_enforced: br.min_group_size_enforced,
          ferpa_regression: false,
          status: "error",
          note: Scrub.redact_secrets(he, secrets)
        )
      (Error(be), Error(he)):
        MetricDiffItem(
          metric_key: mt.key,
          label: mt.label,
          asset_key: mt.asset,
          format: mt.format,
          base_value: None,
          head_value: None,
          delta: None,
          delta_pct: None,
          base_group_size: None,
          head_group_size: None,
          base_suppressed_groups: 0,
          head_suppressed_groups: 0,
          min_group_size_enforced: 0,
          ferpa_regression: false,
          status: "error",
          note: Scrub.redact_secrets("#{be}; #{he}", secrets)
        )
    end
    mdiffs = mdiffs.append(item)
  end

  (status, exit_code) = if not failed_steps.empty? or (opts.fail_on_breaking and not breaking.empty?)
    ("fail", 1)
  else if not breaking.empty? or not warns.empty?
    ("warn", 0)
  else
    ("pass", 0)
  end

  (ver, tip, cnt) = case ControlPlane.build_proof_receipt(files.read_only, dbp, live_run.run_rec.id)
    Ok(pj):
      (
        pj.bool_at("ledger_verified") or false,
        pj.text_at("ledger_tip_hash") or "",
        pj.int_at("ledger_entries") or 0
      )
    Error(_): (false, "", 0)
  end

  wid_opt = case live_run.world_opt
    Some(w): Some(w.world_id)
    None: None
  end

  draft = CiDiffReport(
    project_name: m.project.name,
    base_env: base_env,
    head_env: head_env,
    run_id: Some(live_run.run_rec.id),
    world_id: wid_opt,
    status: status,
    exit_code: exit_code,
    changed_files: changed_files,
    selected_assets: selected_assets,
    asset_diffs: live_run.diffs,
    metric_diffs: mdiffs,
    breaking_changes: breaking,
    warnings: warns,
    failed_steps: failed_steps,
    quarantine_total: quarantine_total,
    ledger_verified: ver,
    ledger_tip_hash: tip,
    ledger_entries: cnt,
    github_comment: None,
    markdown: ""
  )
  md = render_markdown(draft)
  gh_receipt = try post_github_pr_comment(files, cmd, net, env, opts, head_env, md, secrets)

  Ok(
    CiDiffReport(
      project_name: draft.project_name,
      base_env: draft.base_env,
      head_env: draft.head_env,
      run_id: draft.run_id,
      world_id: draft.world_id,
      status: draft.status,
      exit_code: draft.exit_code,
      changed_files: draft.changed_files,
      selected_assets: draft.selected_assets,
      asset_diffs: draft.asset_diffs,
      metric_diffs: draft.metric_diffs,
      breaking_changes: draft.breaking_changes,
      warnings: draft.warnings,
      failed_steps: draft.failed_steps,
      quarantine_total: draft.quarantine_total,
      ledger_verified: draft.ledger_verified,
      ledger_tip_hash: draft.ledger_tip_hash,
      ledger_entries: draft.ledger_entries,
      github_comment: gh_receipt,
      markdown: md
    )
  )
end

test "CiDiff matches changed files, renders Markdown with ledger proof & FERPA regression, and refuses head==base"
  m = case parse_manifest_text(
    """
    [project]
    name = "ci-demo"
    policy = "dana/dana.policy"

    [env.local]
    db = { Lake = "sqlite://warehouse.sqlite" }
    virtual_env = "prod"

    [source.raw_events]
    kind = "file"
    path = "data/events.csv"

    [asset.stg_enrollments]
    sql = "sql/stg_enrollments.sql"
    deps = ["raw_events"]
    target_table = "stg_enrollments"

    [asset.cohorts]
    dana = "dana/cohorts.dana"
    deps = ["stg_enrollments"]

    [metric.avg_gpa]
    asset = "stg_enrollments"
    label = "Average GPA"
    measure = "avg"
    column = "gpa"
    format = "decimal"
    min_group_size = 10
    """,
    Env.of({})
  )
    Ok(v): v
    Error(_): stop "manifest"
  end

  (sels, cfg_chg) = match_changed_files_to_selectors(m, ["./sql/stg_enrollments.sql", "README.md"])
  assert not cfg_chg
  assert sels == ["stg_enrollments+"]

  (sels2, cfg_chg2) = match_changed_files_to_selectors(m, ["dana/dana.policy"])
  assert cfg_chg2
  assert sels2.empty?

  # Refuses head_env == base_env before touching DB
  files = Files.in_memory({
    "danaflow.toml": "[project]\nname=\"ci-demo\"\n[env.local]\nvirtual_env=\"prod\"\n"
  })
  clk = Clock.fixed(Time.parse("2026-11-29T01:00:00Z") or stop "clock")
  same_res = run_ci_diff(
    files,
    Command.fake({}),
    Network.fake(Http.replies([])),
    clk,
    SecureRandom.seeded(11),
    Env.of({}),
    CiDiffOptions(
      base_env: "prod",
      head_env: "prod",
      selectors: [],
      git_diff_ref: None,
      stale_only: false,
      all_metrics: false,
      fail_on_breaking: true,
      github_pr: None,
      github_repo: None,
      github_api_base: None
    ),
    "test"
  )
  assert same_res is Error(_)

  # Markdown rendering includes marker, asset schema removal, metric KPI delta, and proof hash
  rep = CiDiffReport(
    project_name: "ci-demo",
    base_env: "prod",
    head_env: "pr_42",
    run_id: Some("run_000001_ab12cd"),
    world_id: Some("wld_000001"),
    status: "fail",
    exit_code: 1,
    changed_files: ["sql/stg_enrollments.sql"],
    selected_assets: ["stg_enrollments", "cohorts"],
    asset_diffs: [
      Diff.build_table_diff_summary(
        "stg_enrollments",
        Some(100),
        100,
        ["course_id", "gpa"],
        ["gpa"]
      )
    ],
    metric_diffs: [
      MetricDiffItem(
        metric_key: "avg_gpa",
        label: "Average GPA",
        asset_key: "stg_enrollments",
        format: "decimal",
        base_value: Some(3.5),
        head_value: Some(3.65),
        delta: Some(0.15),
        delta_pct: Some(4.28),
        base_group_size: Some(100),
        head_group_size: Some(100),
        base_suppressed_groups: 0,
        head_suppressed_groups: 1,
        min_group_size_enforced: 10,
        ferpa_regression: true,
        status: "ferpa_regression",
        note: "suppressed below k-anonymity floor"
      )
    ],
    breaking_changes: ["Breaking schema removal on asset 'stg_enrollments'"],
    warnings: [],
    failed_steps: [],
    quarantine_total: 0,
    ledger_verified: true,
    ledger_tip_hash: "abcdef1234567890",
    ledger_entries: 12,
    github_comment: None,
    markdown: ""
  )
  md = render_markdown(rep)
  assert md.contains?("<!-- danaflow-ci-diff:pr_42 -->")
  assert md.contains?("-course_id (BREAKING)")
  assert md.contains?("+0.15 (+4.28%)")
  assert md.contains?("REGRESSION (0 -> 1, k>=10)")
  assert md.contains?("abcdef123456")
  assert fmt_float(0.1499999) == "0.15"

  wf = github_actions_workflow_yaml("ci-demo")
  assert wf.contains?("danaflow ci-diff")
  assert wf.contains?("GITHUB_STEP_SUMMARY")
end
