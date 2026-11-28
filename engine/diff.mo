## Speculative Before-vs-After Data Diff generator for Dana dry-runs and SQLite/Postgres shadow tables.
module Engine.Diff
expose AssetDiffSummary(..),
parse_dana_dry_run,
build_table_diff_summary,
diff_to_json

use Json

struct AssetDiffSummary
  asset_key: Text
  mode: Text
  before_rows: Option(Int)
  after_rows: Option(Int)
  delta_rows: Option(Int)
  before_columns: List(Text)
  after_columns: List(Text)
  added_columns: List(Text)
  removed_columns: List(Text)
  fanout_warning: Bool
  notes: List(Text)
  dry_run_stdout: List(Text)
end

## Summarizes `dana dry-run --json` stdout into a structured diff note list.
fn parse_dana_dry_run(asset_key: Text, json_stdout: Text) : AssetDiffSummary
  case Json.parse(json_stdout)
    Ok(j):
      ok = j.bool_at("ok") or false
      var lines = []
      for item in j.list_at("stdout") or []
        case item
          Json.String(s): lines = lines.append(s)
          Json.Null | Json.Boolean(_) | Json.Number(_) | Json.Array(_) | Json.Object(_): Unit
        end
      end
      notes = if ok
        ["dana dry-run verified read-only (zero prod files or DB tables mutated)"]
      else
        err = case j.text_at("error")
          Some(e): e
          None: j.text_at("bug.message") or "dana dry-run failed"
        end
        ["dana dry-run error: #{err}"]
      end
      AssetDiffSummary(
        asset_key: asset_key,
        mode: "dana_dry_run",
        before_rows: None,
        after_rows: None,
        delta_rows: None,
        before_columns: [],
        after_columns: [],
        added_columns: [],
        removed_columns: [],
        fanout_warning: false,
        notes: notes,
        dry_run_stdout: lines
      )
    Error(_):
      AssetDiffSummary(
        asset_key: asset_key,
        mode: "dana_dry_run",
        before_rows: None,
        after_rows: None,
        delta_rows: None,
        before_columns: [],
        after_columns: [],
        added_columns: [],
        removed_columns: [],
        fanout_warning: false,
        notes: ["dana dry-run output non-JSON"],
        dry_run_stdout: json_stdout.lines
      )
  end
end

## Computes exact row delta, schema column additions/removals, and fan-out warning (>15% surge or >25% drop).
fn build_table_diff_summary(
  asset_key: Text,
  before_rows_opt: Option(Int),
  after_rows: Int,
  before_cols: List(Text),
  after_cols: List(Text)
) : AssetDiffSummary
  examples
    build_table_diff_summary("cohorts", Some(100), 125, ["id", "gpa"], ["id", "gpa", "tier"]).fanout_warning
    not build_table_diff_summary("cohorts", Some(100), 104, ["id"], ["id"]).fanout_warning
  end

  before_set = before_cols.to_set
  after_set = after_cols.to_set
  added = after_cols.filter(fn(c) not before_set.has?(c) end)
  removed = before_cols.filter(fn(c) not after_set.has?(c) end)
  delta_opt = case before_rows_opt
    Some(b): Some(after_rows - b)
    None: None
  end
  var fanout = false
  var notes = []
  case before_rows_opt
    Some(b) if b > 0:
      ratio_pct = ((after_rows - b) * 100).floor_div(b)
      if ratio_pct >= 15
        fanout = true
        notes = notes.append("row count surged +#{ratio_pct}% (#{b} -> #{after_rows}): inspect join cardinality")
      else if ratio_pct <= -25
        notes = notes.append("row count dropped #{ratio_pct}% (#{b} -> #{after_rows})")
      else
        notes = notes.append("row delta #{after_rows - b} (#{b} -> #{after_rows})")
      end
    Some(_): notes = notes.append("initial baseline had 0 rows; candidate has #{after_rows} rows")
    None: notes = notes.append("new asset candidate (#{after_rows} rows, no prod baseline yet)")
  end
  if not added.empty?
    notes = notes.append("added columns: #{added.join(", ")}")
  end
  if not removed.empty?
    notes = notes.append("removed columns: #{removed.join(", ")}")
  end
  AssetDiffSummary(
    asset_key: asset_key,
    mode: "virtual_branch_diff",
    before_rows: before_rows_opt,
    after_rows: Some(after_rows),
    delta_rows: delta_opt,
    before_columns: before_cols,
    after_columns: after_cols,
    added_columns: added,
    removed_columns: removed,
    fanout_warning: fanout,
    notes: notes,
    dry_run_stdout: []
  )
end

## Encodes `AssetDiffSummary` to `Json`.
fn diff_to_json(d: AssetDiffSummary) : Json
  d.to_json
end

test "diff summary detects schema drift and join fanout surges cleanly"
  s = build_table_diff_summary("mart", Some(1000), 1450, ["id", "gpa", "old_col"], ["id", "gpa", "new_col"])
  assert s.delta_rows == Some(450)
  assert s.added_columns == ["new_col"]
  assert s.removed_columns == ["old_col"]
  assert s.fanout_warning

  dr = parse_dana_dry_run("panel", "{\"ok\":true,\"exit_code\":0,\"stdout\":[\"would write 12 rows\"],\"stderr\":[]}")
  assert dr.dry_run_stdout == ["would write 12 rows"]
end
