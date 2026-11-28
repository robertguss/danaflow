## Silent-failure guardrail evaluator (`min_rows`, `max_row_drop_pct`, `max_null_pct`,
## `max_duration_ms`) and 14-run rolling-median anomaly detector ("Zero-SaaS Monte Carlo").
module Engine.Anomaly
expose AnomalyVerdict(..),
evaluate_observation,
rolling_median

use Manifest.Config{GuardrailSpec}

struct AnomalyVerdict
  passed: Bool
  blocking_alerts: List(Text)
  advisory_alerts: List(Text)
  baseline_median_rows: Option(Int)
end

## Computes integer median of a non-empty list.
fn rolling_median(nums: List(Int)) : Option(Int)
  examples
    rolling_median([]) == None
    rolling_median([100, 110, 105]) == Some(105)
    rolling_median([10, 20, 30, 40]) == Some(25)
  end

  return None if nums.empty?
  sorted = nums.sort
  n = sorted.size
  mid = n.floor_div(2)
  if n.floor_mod(2) == 1
    sorted.get(mid)
  else
    a = sorted.get(mid - 1) or 0
    b = sorted.get(mid) or 0
    Some((a + b).floor_div(2))
  end
end

## Evaluates declared `GuardrailSpec` hard checks and rolling 14-run baseline anomaly alerts.
fn evaluate_observation(
  guards: GuardrailSpec,
  row_count: Option(Int),
  null_rate_pct: Option(Int),
  duration_ms: Int,
  history_rows: List(Int),
  history_durations_ms: List(Int)
) : AnomalyVerdict
  var blocking = []
  var advisory = []
  med_rows = rolling_median(history_rows.take(14))

  case (guards.min_rows, row_count)
    (Some(min_r), Some(rc)):
      if rc < min_r
        blocking = blocking.append("row count #{rc} below min_rows=#{min_r}")
      end
    (Some(_), None) | (None, Some(_)) | (None, None): Unit
  end

  case (guards.max_row_drop_pct, row_count, history_rows.first)
    (Some(max_drop), Some(rc), Some(prev_rc)):
      if prev_rc > 0
        drop_pct = ((prev_rc - rc) * 100).floor_div(prev_rc)
        if drop_pct > max_drop
          blocking = blocking.append("row count dropped #{drop_pct}% (#{prev_rc} -> #{rc}), exceeding max_row_drop_pct=#{max_drop}%")
        end
      end
    (Some(_), Some(_), None) | (Some(_), None, Some(_)) | (Some(_), None, None) | (None, Some(_), Some(_)) | (None, Some(_), None) | (None, None, Some(_)) | (None, None, None):
      Unit
  end

  case (guards.max_null_pct, null_rate_pct)
    (Some(max_n), Some(actual_n)):
      if actual_n > max_n
        blocking = blocking.append("null rate #{actual_n}% exceeds max_null_pct=#{max_n}%")
      end
    (Some(_), None) | (None, Some(_)) | (None, None): Unit
  end

  case guards.max_duration_ms
    Some(max_d):
      if duration_ms > max_d
        blocking = blocking.append("duration #{duration_ms}ms exceeded max_duration_ms=#{max_d}ms")
      end
    None: Unit
  end

  # Rolling-baseline advisory detection (when >= 3 historical runs exist)
  if history_rows.size >= 3
    case (med_rows, row_count)
      (Some(mr), Some(rc)):
        if mr >= 10
          drop_vs_med = ((mr - rc) * 100).floor_div(mr)
          if drop_vs_med >= 40
            advisory = advisory.append("volume anomaly: #{rc} rows is -#{drop_vs_med}% vs 14-run median #{mr}")
          else if rc > mr * 2
            advisory = advisory.append("volume surge: #{rc} rows is >2x 14-run median #{mr}")
          end
        end
      (Some(_), None) | (None, Some(_)) | (None, None): Unit
    end
  end

  if history_durations_ms.size >= 3
    case rolling_median(history_durations_ms.take(14))
      Some(md):
        if md >= 100 and duration_ms > md * 3
          advisory = advisory.append("latency spike: #{duration_ms}ms vs 14-run median #{md}ms")
        end
      None: Unit
    end
  end

  AnomalyVerdict(
    passed: blocking.empty?,
    blocking_alerts: blocking,
    advisory_alerts: advisory,
    baseline_median_rows: med_rows
  )
end

test "guards block silent zero/drop failures and rolling median detects volume/latency anomalies"
  g = GuardrailSpec(min_rows: Some(100), max_row_drop_pct: Some(25), max_null_pct: Some(5), max_duration_ms: None)
  ok_v = evaluate_observation(g, Some(500), Some(1), 250, [490, 505, 495], [220, 240, 230])
  assert ok_v.passed
  assert ok_v.advisory_alerts.empty?

  silent_drop = evaluate_observation(g, Some(50), Some(1), 250, [500, 495, 510], [220, 240, 230])
  assert not silent_drop.passed
  assert silent_drop.blocking_alerts.size == 2

  soft_g = GuardrailSpec(min_rows: None, max_row_drop_pct: None, max_null_pct: None, max_duration_ms: None)
  anom = evaluate_observation(soft_g, Some(200), None, 950, [500, 510, 490], [200, 210, 190])
  assert anom.passed
  assert anom.advisory_alerts.size == 2
end
