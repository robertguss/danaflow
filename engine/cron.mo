## Pure-Mo standard 5-field cron parser and UTC fire-time evaluator.
module Engine.Cron
expose CronSpec(..),
parse,
matches_time?,
is_due?,
next_fire_after

use Date

struct CronSpec
  expr: Text
  minutes: List(Int)
  hours: List(Int)
  days: List(Int)
  months: List(Int)
  dows: List(Int)
end

fn expand_macro(raw: Text) : Text
  trimmed = raw.trim
  if trimmed == "@hourly"
    "0 * * * *"
  else if trimmed == "@daily" or trimmed == "@midnight"
    "0 0 * * *"
  else if trimmed == "@weekly"
    "0 0 * * 0"
  else if trimmed == "@monthly"
    "0 0 1 * *"
  else
    trimmed
  end
end

fn parse_bound_int(s: Text, low: Int, high: Int, map_seven_to_zero?: Bool) : Result(Int, Text)
  n = try s.trim.to_int.or_fail("invalid integer '#{s}' in cron expression")
  norm = if map_seven_to_zero? and n == 7: 0 else: n
  if norm < low or norm > high
    return Error("cron value #{norm} out of bounds [#{low}, #{high}]")
  end
  Ok(norm)
end

fn parse_field(field: Text, low: Int, high: Int, is_dow?: Bool) : Result(List(Int), Text)
  trimmed = field.trim
  return Error("empty cron field") if trimmed.empty?
  var values = []
  for part_raw in trimmed.split(",")
    part = part_raw.trim
    return Error("empty item in cron field '#{trimmed}'") if part.empty?
    slash_parts = part.split("/")
    if slash_parts.size > 2
      return Error("invalid step syntax '#{part}'")
    end
    step = if slash_parts.size == 2
      s_val = try (slash_parts.get(1) or "").trim.to_int.or_fail("invalid step '#{part}'")
      return Error("cron step must be >= 1 in '#{part}'") if s_val < 1
      s_val
    else
      1
    end
    base = (slash_parts.get(0) or "").trim
    if base == "*"
      var v = low
      while v <= high
        values = values.append(v)
        v += step
      end
    else if base.contains?("-")
      dash_parts = base.split("-")
      if dash_parts.size != 2
        return Error("invalid range '#{base}'")
      end
      start_v = try parse_bound_int(dash_parts.get(0) or "", low, high, is_dow?)
      end_raw = try (dash_parts.get(1) or "").trim.to_int.or_fail("invalid range end '#{base}'")
      end_v = if is_dow? and end_raw == 7: 6 else: end_raw
      if end_v < low or end_v > high or end_v < start_v
        return Error("invalid cron range '#{base}' for [#{low}, #{high}]")
      end
      var v = start_v
      while v <= end_v
        values = values.append(v)
        v += step
      end
    else
      single = try parse_bound_int(base, low, high, is_dow?)
      values = values.append(single)
    end
  end
  Ok(values.unique.sort)
end

## Parses a 5-field cron expression (`minute hour day-of-month month day-of-week`) or macro.
fn parse(expr: Text) : Result(CronSpec, Text)
  examples
    parse("0 2 * * *") is Ok(_)
    parse("*/15 9-17 * * 1-5") is Ok(_)
    parse("bad") is Error(_)
  end

  expanded = expand_macro(expr)
  parts = expanded.words
  if parts.size != 5
    return Error("cron expression '#{expr}' must have 5 fields (got #{parts.size})")
  end
  mins = try parse_field(parts.get(0) or "", 0, 59, false)
  hrs = try parse_field(parts.get(1) or "", 0, 23, false)
  days = try parse_field(parts.get(2) or "", 1, 31, false)
  mons = try parse_field(parts.get(3) or "", 1, 12, false)
  dows = try parse_field(parts.get(4) or "", 0, 6, true)
  Ok(
    CronSpec(
      expr: expr.trim,
      minutes: mins,
      hours: hrs,
      days: days,
      months: mons,
      dows: dows
    )
  )
end

fn weekday_int(w: Date.Weekday) : Int
  case w
    Date.Sunday: 0
    Date.Monday: 1
    Date.Tuesday: 2
    Date.Wednesday: 3
    Date.Thursday: 4
    Date.Friday: 5
    Date.Saturday: 6
  end
end

fn time_hh_mm(t: Time) : (Int, Int)
  # Time.to_text always emits "YYYY-MM-DDTHH:MM:SS..."
  txt = t.to_text
  time_part = txt.split("T").get(1) or "00:00:00Z"
  segs = time_part.split(":")
  hh = (segs.get(0) or "0").to_int or 0
  mm = (segs.get(1) or "0").to_int or 0
  (hh, mm)
end

fn minute_bucket(t: Time) : Text
  d = Date.from_time_utc(t)
  (hh, mm) = time_hh_mm(t)
  hh_s = if hh < 10: "0#{hh}" else: "#{hh}"
  mm_s = if mm < 10: "0#{mm}" else: "#{mm}"
  "#{d.to_iso}T#{hh_s}:#{mm_s}"
end

## True when UTC timestamp `t`'s minute matches `spec`.
fn matches_time?(spec: CronSpec, t: Time) : Bool
  d = Date.from_time_utc(t)
  (hh, mm) = time_hh_mm(t)
  dow = weekday_int(d.weekday)
  spec.months.contains?(d.month) and
    spec.days.contains?(d.day) and
    spec.dows.contains?(dow) and
    spec.hours.contains?(hh) and
    spec.minutes.contains?(mm)
end

## True when `now` matches `spec` and `spec` has not already fired in the same UTC minute.
fn is_due?(spec: CronSpec, last_fired_at: Option(Text), now: Time) : Bool
  return false if not matches_time?(spec, now)
  bucket = minute_bucket(now)
  case last_fired_at
    None: true
    Some(prev):
      prev_bucket = Text.from_chars(prev.chars.take(16))
      prev_bucket != bucket
  end
end

## Finds the next UTC timestamp >= `after + 1 minute` (truncated to minute boundary) matching `spec`.
fn next_fire_after(spec: CronSpec, after: Time) : Option(Time)
  d0 = Date.from_time_utc(after)
  (hh0, mm0) = time_hh_mm(after)
  hh_s = if hh0 < 10: "0#{hh0}" else: "#{hh0}"
  mm_s = if mm0 < 10: "0#{mm0}" else: "#{mm0}"
  base_t = Time.parse("#{d0.to_iso}T#{hh_s}:#{mm_s}:00Z") or after
  var cur = base_t + 1.minute
  # Search up to 370 days, fast-forwarding non-matching dates/hours for speed
  var steps = 0
  while steps < 60000
    steps += 1
    cd = Date.from_time_utc(cur)
    dow = weekday_int(cd.weekday)
    if not (spec.months.contains?(cd.month) and spec.days.contains?(cd.day) and spec.dows.contains?(dow))
      next_d = case cd.add_days(1)
        Some(d): d
        None: return None
      end
      cur = case Time.parse("#{next_d.to_iso}T00:00:00Z")
        Some(t): t
        None: return None
      end
      continue
    end
    (ch, cm) = time_hh_mm(cur)
    if not spec.hours.contains?(ch)
      rem_mins = 60 - cm
      cur = case cur.checked_add(rem_mins.minutes)
        Some(t): t
        None: return None
      end
      continue
    end
    if spec.minutes.contains?(cm)
      return Some(cur)
    end
    cur = case cur.checked_add(1.minute)
      Some(t): t
      None: return None
    end
  end
  None
end

test "cron parse, match, is_due, and next_fire_after behave accurately"
  spec = case parse("15 2 * * 1-5")
    Ok(s): s
    Error(_): stop "cron"
  end
  fri_due = Time.parse("2026-11-27T02:15:32Z") or stop "t1"
  fri_miss = Time.parse("2026-11-27T02:16:00Z") or stop "t2"
  sat_skip = Time.parse("2026-11-28T02:15:00Z") or stop "t3"
  assert matches_time?(spec, fri_due)
  assert not matches_time?(spec, fri_miss)
  assert not matches_time?(spec, sat_skip)
  assert is_due?(spec, None, fri_due)
  assert not is_due?(spec, Some("2026-11-27T02:15:01Z"), fri_due)
  assert is_due?(spec, Some("2026-11-26T02:15:00Z"), fri_due)

  # Next fire after Friday 02:15 skips Saturday & Sunday to Monday 2026-11-30T02:15:00Z
  nxt = next_fire_after(spec, fri_due)
  assert nxt == Time.parse("2026-11-30T02:15:00Z")

  step_spec = case parse("*/20 * * * *")
    Ok(s): s
    Error(_): stop "step"
  end
  assert step_spec.minutes == [0, 20, 40]
  assert matches_time?(step_spec, Time.parse("2026-11-28T10:40:00Z") or stop "t4")
end
