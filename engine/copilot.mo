## Governed AI Data Analyst (`Ask DanaFlow` NL->Metric) & Autonomous Incident Triage Copilot.
## Works 100% deterministically out of the box with optional secret-scrubbed OpenAI-compatible LLM
## intent planning; enforces FERPA/policy `HAVING COUNT(*) >= k` on every query and never exposes raw PII.
module Engine.Copilot
expose ParsedMetricIntent(..),
RecommendedAction(..),
CopilotAskReport(..),
IncidentEvidence(..),
IncidentDossier(..),
llm_configured?,
parse_question_deterministic,
ask_metrics,
triage_incident

use Command
use Engine.Contracts
use Engine.Metrics
use Engine.Scrub
use Http
use Json
use Manifest.Config{Manifest, MetricDef, active_env_profile, parse_manifest_text}
use Store.ControlPlane
use Store.Schema{ContractStatusRecord, db_path}

struct ParsedMetricIntent
  metric_key: Text
  dimensions: List(Text)
  filters: List(Metrics.MetricFilter)
  limit: Int
  virtual_env: Option(Text)
  chart_type: Text
  confidence: Text
  planner_mode: Text
  explanation: Text
end

struct RecommendedAction
  id: Text
  kind: Text
  title: Text
  description: Text
  risk: Text
  method: Text
  endpoint: Text
  payload_json: Text
  cli_command: Text
end

struct CopilotAskReport
  question: Text
  answer: Text
  planner_mode: Text
  confidence: Text
  intent: ParsedMetricIntent
  query_result: Metrics.MetricQueryResult
  privacy_notice: Text
  suggested_actions: List(RecommendedAction)
  ledger_verified: Bool
  ledger_tip_hash: Text
  message_id: Option(Text)
end

struct IncidentEvidence
  kind: Text
  source: Text
  severity: Text
  summary: Text
end

struct IncidentDossier
  target_kind: Text
  target_key: Text
  severity: Text
  health_status: Text
  root_cause: Text
  summary: Text
  failed_run_id: Option(Text)
  failed_steps: List(Text)
  breached_contracts: List(Text)
  quarantined_sources: List(Text)
  drift_psi_signals: List(Text)
  evidence: List(IncidentEvidence)
  blast_radius: Option(Contracts.BlastRadiusSummary)
  prior_green_snapshot: Option(Int)
  active_env: Text
  recommended_actions: List(RecommendedAction)
  ledger_verified: Bool
  ledger_tip_hash: Text
  generated_at: Text
  message_id: Option(Text)
end

fn llm_configured?(env: Env) : Bool
  url = (env.get("DANAFLOW_LLM_URL") or "").trim
  key = (env.get("DANAFLOW_LLM_API_KEY") or "").trim
  not url.empty? and not key.empty?
end

fn tokenize_lower(text: Text) : List(Text)
  var words = []
  var cur = []
  for ch in text.ascii_lowercase.chars
    if ch.ascii_letter? or ch.ascii_digit? or ch == '_'
      cur = cur.append(ch)
    else
      if not cur.empty?
        words = words.append(Text.from_chars(cur))
        cur = []
      end
    end
  end
  if not cur.empty?
    words = words.append(Text.from_chars(cur))
  end
  words
end

fn dim_aliases(dim: Text) : List(Text)
  d = dim.trim.ascii_lowercase
  var out = [d, "#{d}s", "#{d}es"]
  if d.ends_with?("_year")
    stem = (d.drop_suffix("_year") or d).trim
    out = out.concat([stem, "#{stem}s", "#{stem}_years"])
  end
  if d.contains?("_")
    out = out.append(d.replace("_", ""))
  end
  out.unique
end

fn allowed_dims_for(mt: MetricDef) : List(Text)
  case mt.time_dimension
    Some(td): mt.dimensions.append(td).unique
    None: mt.dimensions
  end
end

fn is_term_code?(raw: Text) : Bool
  u = raw.trim.ascii_uppercase
  return false if u.chars.size != 6
  yr = Text.from_chars(u.chars.take(4))
  sfx = Text.from_chars(u.chars.drop(4))
  (yr.starts_with?("20") or yr.starts_with?("19")) and (yr.to_int is Some(_)) and [
    "SP",
    "FA",
    "SU",
    "WI",
    "Q1",
    "Q2",
    "Q3",
    "Q4"
  ].contains?(sfx)
end

fn term_token_from_word(raw: Text) : Option(Text)
  u = raw.trim.ascii_uppercase
  if is_term_code?(u): Some(u) else: None
end

fn score_metric_for_question(
  mt: MetricDef,
  q_lower: Text,
  words: List(Text),
  wset: Set(Text)
) : Int
  var score = 0
  k_low = mt.key.ascii_lowercase
  if q_lower.contains?(k_low)
    score += 45
  end
  for kp in k_low.split("_")
    if kp.chars.size >= 2 and wset.has?(kp)
      score += 14
    end
  end

  lbl_words = tokenize_lower(mt.label).filter(fn(w) w.chars.size >= 3 end).unique
  var lbl_hits = 0
  for lw in lbl_words
    if wset.has?(lw)
      lbl_hits += 1
      score += 10
    end
  end
  if not lbl_words.empty? and lbl_hits == lbl_words.size
    score += 15
  end

  for dw in tokenize_lower(mt.description).unique
    if dw.chars.size >= 4 and wset.has?(dw)
      score += 3
    end
  end

  case mt.column
    Some(col):
      if wset.has?(col.ascii_lowercase)
        score += 9
      end
    None: Unit
  end

  # Measure and format cues
  avg_cue? = wset.has?("avg") or wset.has?("average") or wset.has?("mean")
  cnt_cue? = wset.has?("count") or wset.has?("total") or (wset.has?("how") and wset.has?("many")) or wset.has?(
    "number"
  )
  sum_cue? = wset.has?("sum") or wset.has?("total")
  rate_cue? = wset.has?("rate") or wset.has?("percent") or wset.has?("percentage") or wset.has?("ratio")

  if mt.measure == "avg" and avg_cue?
    score += 12
  else if (mt.measure == "count" or mt.measure == "count_distinct") and cnt_cue?
    score += 10
  else if mt.measure == "sum" and sum_cue?
    score += 10
  end
  if mt.format == "percent" and rate_cue?
    score += 12
  end

  # Dimension alignment tie-breaker
  for d in allowed_dims_for(mt)
    for al in dim_aliases(d)
      if words.contains?(al)
        score += 3
        break
      end
    end
  end
  score
end

fn extract_dimensions(mt: MetricDef, words: List(Text), q_lower: Text) : List(Text)
  allowed = allowed_dims_for(mt)
  var dims = []
  var in_group_clause = false
  var idx = 0
  while idx < words.size
    w = words.get(idx) or ""
    nxt = words.get(idx + 1) or ""
    if ["by", "per", "across"].contains?(w)
      in_group_clause = true
    else if (w == "for" and nxt == "each") or (w == "grouped" and nxt == "by")
      in_group_clause = true
    else if ["where", "with", "during", "only", "limit", "top"].contains?(w)
      in_group_clause = false
    else if in_group_clause
      for d in allowed
        aliases = dim_aliases(d)
        two_word = if not nxt.empty?: "#{w}_#{nxt}" else: ""
        if aliases.contains?(w) or (not two_word.empty? and aliases.contains?(two_word))
          if not dims.contains?(d)
            dims = dims.append(d)
          end
        end
      end
    end
    idx += 1
  end

  # Fallback: explicit phrase anywhere like "across department" or "cohort_year"
  if dims.empty?
    for d in allowed
      d_low = d.ascii_lowercase
      if q_lower.contains?("by #{d_low}") or q_lower.contains?("per #{d_low}") or q_lower.contains?(
        "across #{d_low}"
      )
        dims = dims.append(d)
      end
    end
  end
  dims.unique
end

fn extract_filters(mt: MetricDef, raw_question: Text, words: List(Text)) : List(Metrics.MetricFilter)
  allowed = allowed_dims_for(mt)
  allowed_set = allowed.to_set
  var filters = []
  var seen_cols = Set.empty

  # 1. Explicit `col=val` or `col==val` tokens (validated against allowlist)
  for tok in raw_question.split(" ")
    clean_tok = tok.trim
    if clean_tok.contains?("=")
      eq_parts = if clean_tok.contains?("==")
        clean_tok.split("==")
      else
        clean_tok.split("=")
      end
      if eq_parts.size == 2
        col = (eq_parts.get(0) or "").trim
        raw_val = (eq_parts.get(1) or "").trim.replace("\"", "").replace("'", "").replace(",", "")
        if allowed_set.has?(col) and not raw_val.empty?
          filters = filters.append(Metrics.MetricFilter(column: col, op: "=", value: raw_val))
          seen_cols = seen_cols.add(col)
        end
      end
    end
  end

  # 2. Natural-language term filter (e.g. "2026SP", "for 2026FA")
  if allowed_set.has?("term") and not seen_cols.has?("term")
    for w in words
      case term_token_from_word(w)
        Some(tc):
          filters = filters.append(Metrics.MetricFilter(column: "term", op: "=", value: tc))
          seen_cols = seen_cols.add("term")
          break
        None: Unit
      end
    end
  end

  # 3. Natural-language status filter when metric permits `status`
  if allowed_set.has?("status") and not seen_cols.has?("status")
    for st_val in ["completed", "withdrawn", "enrolled", "paid", "refunded", "active"]
      if words.contains?(st_val) and (
        words.contains?("status") or words.contains?("where") or words.contains?("only") or words.contains?(
          "for"
        )
      )
        filters = filters.append(Metrics.MetricFilter(column: "status", op: "=", value: st_val))
        seen_cols = seen_cols.add("status")
        break
      end
    end
  end

  # 4. Natural-language cohort year when metric permits `cohort_year`
  if allowed_set.has?("cohort_year") and not seen_cols.has?("cohort_year")
    var idx = 0
    while idx + 1 < words.size
      w = words.get(idx) or ""
      nxt = words.get(idx + 1) or ""
      if (w == "cohort" or w == "cohort_year") and nxt.chars.size == 4
        case nxt.to_int
          Some(yr) if yr >= 1990 and yr <= 2100:
            filters = filters.append(Metrics.MetricFilter(column: "cohort_year", op: "=", value: "#{yr}"))
            seen_cols = seen_cols.add("cohort_year")
            break
          Some(_) | None: Unit
        end
      end
      idx += 1
    end
  end

  filters
end

fn extract_limit(words: List(Text)) : Int
  var idx = 0
  while idx + 1 < words.size
    w = words.get(idx) or ""
    nxt = words.get(idx + 1) or ""
    if w == "top" or w == "limit"
      case nxt.to_int
        Some(n) if n > 0:
          return if n > 500: 500 else: n
        Some(_) | None: Unit
      end
    end
    idx += 1
  end
  50
end

fn pick_chart_type(mt: MetricDef, dims: List(Text)) : Text
  if dims.empty?
    "kpi"
  else if dims.size == 1 and mt.time_dimension == dims.first
    "line"
  else
    "bar"
  end
end

## Deterministically translates a natural-language question into a strictly governed `[metric.*]`
## query intent without external network calls or raw table row inspection.
fn parse_question_deterministic(
  m: Manifest,
  question: Text,
  venv_opt: Option(Text)
) : Result(ParsedMetricIntent, Text)
  clean_q = question.trim
  return Error("question cannot be empty") if clean_q.empty?
  if m.metrics.empty?
    return Error("no [metric.*] definitions declared in danaflow.toml")
  end

  q_lower = clean_q.ascii_lowercase
  words = tokenize_lower(clean_q)
  wset = words.to_set

  var best_mt_opt = None
  var best_score = 0
  for mt in m.metrics
    sc = score_metric_for_question(mt, q_lower, words, wset)
    if sc > best_score
      best_score = sc
      best_mt_opt = Some(mt)
    end
  end

  chosen = case best_mt_opt
    Some(mt) if best_score > 0: mt
    Some(_) | None:
      avail = m.metrics.map(fn(mt) "#{mt.key} (#{mt.label})" end).join(", ")
      return Error("could not match question '#{clean_q}' to any governed metric; available: #{avail}")
  end

  dims = extract_dimensions(chosen, words, q_lower)
  filters = extract_filters(chosen, clean_q, words)
  lim = extract_limit(words)
  chart = pick_chart_type(chosen, dims)
  conf = if best_score >= 25: "high" else: "medium"
  venv_c = case venv_opt
    Some(v) if not v.trim.empty?: Some(v.trim)
    Some(_) | None: None
  end
  dim_desc = if dims.empty?: "overall aggregate" else: "grouped by [#{dims.join(", ")}]"
  flt_desc = if filters.empty?
    ""
  else
    " with filters [#{filters.map(fn(f) "#{f.column}#{f.op}#{f.value}" end).join(", ")}]"
  end

  Ok(
    ParsedMetricIntent(
      metric_key: chosen.key,
      dimensions: dims,
      filters: filters,
      limit: lim,
      virtual_env: venv_c,
      chart_type: chart,
      confidence: conf,
      planner_mode: "deterministic",
      explanation: "Matched metric '#{chosen.key}' (#{chosen.label}) #{dim_desc}#{flt_desc}."
    )
  )
end

fn strip_code_fences(raw: Text) : Text
  t = raw.trim
  if t.starts_with?("```")
    lines = t.lines.drop(1)
    kept = case lines.last
      Some(last_l) if last_l.trim.starts_with?("```"): lines.take(lines.size - 1)
      Some(_) | None: lines
    end
    kept.join("\n").trim
  else
    t
  end
end

fn build_llm_request(
  url: Text,
  key: Text,
  model: Text,
  m: Manifest,
  question: Text
) : Http.Request
  catalog_j = Json.Array(
    m.metrics.map(
      fn(mt)
        Json.Object({
          "key": Json.String(mt.key),
          "label": Json.String(mt.label),
          "measure": Json.String(mt.measure),
          "format": Json.String(mt.format),
          "dimensions": mt.dimensions.to_json,
          "time_dimension": case mt.time_dimension
            Some(td): Json.String(td)
            None: Json.Null
          end
        })
      end
    )
  )
  sys_prompt = "You are DanaFlow's governed semantic query planner. Return ONLY compact JSON with fields metric_key, dimensions (array), filters (array of {column, op, value}), limit (int). Only use declared metrics and dimensions."
  user_prompt = "Metrics catalog (schema metadata only, zero PII): #{catalog_j.to_text}\nQuestion: #{question}"

  req_body = Json.Object({
    "model": Json.String(model),
    "temperature": Json.int(0),
    "messages": Json.Array([
      Json.Object({"role": Json.String("system"), "content": Json.String(sys_prompt)}),
      Json.Object({"role": Json.String("user"), "content": Json.String(user_prompt)})
    ])
  })

  Http.post(url)
    .header("Authorization", "Bearer #{key}")
    .header("Accept", "application/json")
    .json(req_body)
end

fn try_llm_plan_intent(
  net: Network,
  env: Env,
  m: Manifest,
  question: Text,
  venv_opt: Option(Text)
) : Option(ParsedMetricIntent)
  url = (env.get("DANAFLOW_LLM_URL") or "").trim
  key = (env.get("DANAFLOW_LLM_API_KEY") or "").trim
  return None if url.empty? or key.empty? or m.metrics.empty?

  model = (env.get("DANAFLOW_LLM_MODEL") or "gpt-4o-mini").trim
  resp = case build_llm_request(url, key, model, m, question)
    .within(15.seconds)
    .send(net)
    Ok(r) if r.ok?: r
    Ok(_) | Error(_): return None
  end

  resp_j = case resp.json
    Ok(j): j
    Error(_): return None
  end
  content_txt = case resp_j.list_at("choices")
    Some(choices):
      case choices.first
        Some(c0): (c0.text_at("message.content") or "").trim
        None: ""
      end
    None: ""
  end
  return None if content_txt.empty?

  parsed = case Json.parse(strip_code_fences(content_txt))
    Ok(j): j
    Error(_): return None
  end
  mkey = (parsed.text_at("metric_key") or "").trim
  mt = case m.metrics.find(fn(mt) mt.key == mkey end)
    Some(v): v
    None: return None
  end
  allowed = allowed_dims_for(mt).to_set

  var dims = []
  for item in parsed.list_at("dimensions") or []
    case item
      Json.String(d) if allowed.has?(d.trim):
        if not dims.contains?(d.trim)
          dims = dims.append(d.trim)
        end
      Json.Null | Json.Boolean(_) | Json.Number(_) | Json.String(_) | Json.Array(_) | Json.Object(_):
        Unit
    end
  end

  var flts = []
  for fitem in parsed.list_at("filters") or []
    col = (fitem.text_at("column") or "").trim
    val = (fitem.text_at("value") or "").trim
    op = (fitem.text_at("op") or "=").trim
    if allowed.has?(col) and not val.empty?
      flts = flts.append(Metrics.MetricFilter(column: col, op: op, value: val))
    end
  end

  lim_raw = parsed.int_at("limit") or 50
  lim = if lim_raw <= 0
    50
  else if lim_raw > 500
    500
  else
    lim_raw
  end
  venv_c = case venv_opt
    Some(v) if not v.trim.empty?: Some(v.trim)
    Some(_) | None: None
  end

  Some(
    ParsedMetricIntent(
      metric_key: mt.key,
      dimensions: dims,
      filters: flts,
      limit: lim,
      virtual_env: venv_c,
      chart_type: pick_chart_type(mt, dims),
      confidence: "llm",
      planner_mode: "llm",
      explanation: "LLM-planned metric '#{mt.key}' validated against strict manifest allowlist."
    )
  )
end

fn fmt_metric_scalar(val_opt: Option(Json), fmt: Text) : Text
  case val_opt
    None | Some(Json.Null): "—"
    Some(j):
      s = case j
        Json.String(t): t
        Json.Number(_) | Json.Boolean(_): j.to_text
        Json.Array(_) | Json.Object(_): j.to_text
        Json.Null: "—"
      end
      if fmt == "percent"
        "#{s}%"
      else if fmt == "currency"
        "$#{s}"
      else
        s
      end
  end
end

fn summarize_query_answer(
  mt: MetricDef,
  intent: ParsedMetricIntent,
  qres: Metrics.MetricQueryResult
) : (Text, Text)
  privacy_notice = "Governed SQL executed cleanly on #{qres.relation} (#{qres.dialect}): zero raw PII rows accessed; FERPA k-anonymity k>=#{qres.min_group_size_enforced} enforced (#{qres.suppressed_groups} small group(s) suppressed)."

  if qres.rows.empty?
    ans = if qres.suppressed_groups > 0
      "#{mt.label} (#{mt.key}) returned 0 visible groups because all #{qres.suppressed_groups} cohort(s) fell below FERPA minimum group size k>=#{qres.min_group_size_enforced}."
    else
      "#{mt.label} (#{mt.key}) matched 0 rows in #{qres.relation}."
    end
    return (ans, privacy_notice)
  end

  first_r = qres.rows.first or Json.Object({})
  top_val = case first_r
    Json.Object(om): fmt_metric_scalar(om.get("metric_value"), mt.format)
    Json.Null | Json.Boolean(_) | Json.Number(_) | Json.String(_) | Json.Array(_): "—"
  end
  top_dim = if intent.dimensions.empty?
    "overall"
  else
    d0 = intent.dimensions.first or ""
    dv = case first_r
      Json.Object(om):
        case om.get(d0)
          Some(Json.String(t)): t
          Some(x): x.to_text
          None: "group"
        end
      Json.Null | Json.Boolean(_) | Json.Number(_) | Json.String(_) | Json.Array(_): "group"
    end
    "#{d0}=#{dv}"
  end

  sup_clause = if qres.suppressed_groups > 0
    " (#{qres.suppressed_groups} small cohort(s) suppressed for privacy)"
  else
    ""
  end
  ans = "#{mt.label} (#{mt.key}) returned #{qres.rows.size} row(s); top result #{top_dim}: #{top_val}#{sup_clause}."
  (ans, privacy_notice)
end

fn read_ledger_summary(rf: ReadFiles, dbp: Text) : (Bool, Text)
  return (false, "") if not rf.exists?(dbp)
  case ControlPlane.verify_ledger(rf, dbp)
    Ok(r): (true, r.audit.last_hash)
    Error(_): (false, "")
  end
end

## Translates a natural-language question into a governed `[metric.*]` query, enforces FERPA
## k-anonymity, returns chartable data + SQL + privacy notice, and logs to MoDB when requested.
fn ask_metrics(
  files: Files,
  cmd: Command,
  net: Network,
  clock: Clock,
  env: Env,
  m: Manifest,
  question: Text,
  virtual_env_opt: Option(Text),
  persist?: Bool,
  principal: Text
) : Result(CopilotAskReport, Text)
  secrets = Scrub.collect_env_secrets(env, m.discovered_secret_vars)
  extra_llm = (env.get("DANAFLOW_LLM_API_KEY") or "").trim
  all_secrets = if extra_llm.empty?: secrets else: secrets.append(extra_llm).unique

  intent = case try_llm_plan_intent(net, env, m, question, virtual_env_opt)
    Some(llm_i): llm_i
    None: try parse_question_deterministic(m, question, virtual_env_opt)
  end

  mt = try (m.metrics.find(fn(x) x.key == intent.metric_key end)).or_fail(
    "unknown metric '#{intent.metric_key}'"
  )
  mreq = Metrics.MetricQueryRequest(
    metric_key: intent.metric_key,
    dimensions: intent.dimensions,
    filters: intent.filters,
    limit: intent.limit,
    virtual_env: intent.virtual_env
  )
  qres = try Metrics.execute_metric_query(files.read_only, cmd, net, env, m, mreq).map_error(
    fn(e) Scrub.redact_secrets(e, all_secrets) end
  )
  (answer, privacy_notice) = summarize_query_answer(mt, intent, qres)

  pin_payload = Json.Object({
    "title": Json.String(mt.label),
    "metric_key": Json.String(mt.key),
    "dimensions": intent.dimensions.to_json,
    "filters_json": Json.String(intent.filters.to_json.to_text),
    "chart_type": Json.String(intent.chart_type),
    "limit": Json.int(intent.limit)
  }).to_text

  var actions = [
    RecommendedAction(
      id: "pin_#{mt.key}",
      kind: "pin_dashboard",
      title: "Pin '#{mt.label}' to Dashboard",
      description: "Save this governed query card in MoDB under Metrics & BI.",
      risk: "safe",
      method: "POST",
      endpoint: "/api/dashboards",
      payload_json: pin_payload,
      cli_command: "danaflow query #{mt.key}"
    )
  ]
  for ct in m.contracts
    if ct.asset == mt.asset
      actions = actions.append(
        RecommendedAction(
          id: "verify_#{ct.key}",
          kind: "verify_contracts",
          title: "Verify Contract '#{ct.key}'",
          description: "Confirm upstream asset '#{mt.asset}' satisfies freshness & quality rules.",
          risk: "read_only",
          method: "POST",
          endpoint: "/api/contracts/verify",
          payload_json: Json.Object({"contract_key": Json.String(ct.key)}).to_text,
          cli_command: "danaflow verify --contract #{ct.key}"
        )
      )
    end
  end

  dbp = db_path(env)
  env_name = case env.get("DANAFLOW_ENV")
    Some(v) if not v.trim.empty?: v.trim
    Some(_) | None: m.project.default_env
  end
  prof = active_env_profile(m, env_name)
  eff_venv = case intent.virtual_env
    Some(ve): ve
    None: prof.virtual_env
  end

  clean_ans = Scrub.redact_secrets(answer, all_secrets)
  var msg_id_opt = None
  if persist?
    _mk = files.make_folder(".danaflow")
    res_j = Json.Object({
      "intent": intent.to_json,
      "query_result": qres.to_json,
      "privacy_notice": Json.String(privacy_notice)
    }).to_text
    case ControlPlane.record_copilot_message(
      files,
      dbp,
      clock,
      "ask",
      Scrub.redact_secrets(question, all_secrets),
      clean_ans,
      intent.planner_mode,
      Some(mt.key),
      res_j,
      actions.to_json.to_text,
      eff_venv,
      principal
    )
      Ok(rec): msg_id_opt = Some(rec.id)
      Error(_): Unit
    end
  end

  (ver, tip) = read_ledger_summary(files.read_only, dbp)
  Ok(
    CopilotAskReport(
      question: question.trim,
      answer: clean_ans,
      planner_mode: intent.planner_mode,
      confidence: intent.confidence,
      intent: intent,
      query_result: qres,
      privacy_notice: privacy_notice,
      suggested_actions: actions,
      ledger_verified: ver,
      ledger_tip_hash: tip,
      message_id: msg_id_opt
    )
  )
end

fn parse_violations_summary(vjson: Text) : List(Text)
  case Json.parse(vjson)
    Ok(Json.Array(items)):
      items.filter_map(
        fn(it)
          msg = (it.text_at("message") or "").trim
          rule = (it.text_at("rule") or "").trim
          if msg.empty?
            None
          else if rule.empty?
            Some(msg)
          else
            Some("[#{rule}] #{msg}")
          end
        end
      )
    Ok(_) | Error(_): []
  end
end

## Correlates failed runs, breached contracts, quarantined ingestion rows, Keel PSI signals,
## and downstream Blast Radius into one Incident Dossier with ranked safe remediations.
fn triage_incident(
  files: Files,
  _cmd: Command,
  _net: Network,
  clock: Clock,
  env: Env,
  m: Manifest,
  run_id_opt: Option(Text),
  asset_key_opt: Option(Text),
  contract_key_opt: Option(Text),
  persist?: Bool,
  principal: Text
) : Result(IncidentDossier, Text)
  rf = files.read_only
  dbp = db_path(env)
  secrets = Scrub.collect_env_secrets(env, m.discovered_secret_vars)
  env_name = case env.get("DANAFLOW_ENV")
    Some(v) if not v.trim.empty?: v.trim
    Some(_) | None: m.project.default_env
  end
  prof = active_env_profile(m, env_name)
  active_venv = prof.virtual_env
  now_txt = clock.now.to_text

  runs = if rf.exists?(dbp)
    case ControlPlane.list_runs(rf, dbp, 25)
      Ok(xs): xs
      Error(_): []
    end
  else
    []
  end
  cstates = if rf.exists?(dbp)
    case ControlPlane.list_contract_statuses(rf, dbp)
      Ok(xs): xs
      Error(_): []
    end
  else
    []
  end
  sstates = if rf.exists?(dbp)
    case ControlPlane.list_source_states(rf, dbp)
      Ok(xs): xs
      Error(_): []
    end
  else
    []
  end
  dashboards = if rf.exists?(dbp)
    case ControlPlane.list_dashboards(rf, dbp)
      Ok(xs): xs
      Error(_): []
    end
  else
    []
  end
  venvs = if rf.exists?(dbp)
    case ControlPlane.list_virtual_envs(rf, dbp)
      Ok(xs): xs
      Error(_): []
    end
  else
    []
  end

  req_run_id = case run_id_opt
    Some(s) if not s.trim.empty?: Some(s.trim)
    Some(_) | None: None
  end
  req_asset = case asset_key_opt
    Some(s) if not s.trim.empty?: Some(s.trim)
    Some(_) | None: None
  end
  req_contract = case contract_key_opt
    Some(s) if not s.trim.empty?: Some(s.trim)
    Some(_) | None: None
  end

  # Pick primary failing run if requested or present
  target_run_opt = case req_run_id
    Some(rid): runs.find(fn(r) r.id == rid end)
    None:
      case req_asset
        Some(ak): runs.find(fn(r) r.status == "failed" and r.selected_assets.contains?(ak) end)
        None: runs.find(fn(r) r.status == "failed" end)
      end
  end

  var failed_steps = []
  var failed_step_assets = []
  var evidence = []
  var root_run_id = None
  case target_run_opt
    Some(tr):
      if tr.status == "failed" or req_run_id is Some(_)
        root_run_id = Some(tr.id)
        steps = case ControlPlane.list_step_runs(rf, dbp, tr.id)
          Ok(xs): xs
          Error(_): []
        end
        for st in steps
          if st.status == "failed"
            failed_steps = failed_steps.append(st.asset_key)
            failed_step_assets = failed_step_assets.append(st.asset_key)
            tail = st.stderr_tail.first or "step exited with status=#{st.status}"
            evidence = evidence.append(
              IncidentEvidence(
                kind: "step_failure",
                source: "#{tr.id}:#{st.asset_key}",
                severity: "critical",
                summary: Scrub.redact_secrets(tail, secrets)
              )
            )
          end
        end
        chks = case ControlPlane.list_checks_for_run(rf, dbp, tr.id)
          Ok(xs): xs
          Error(_): []
        end
        for chk in chks
          if not chk.passed
            evidence = evidence.append(
              IncidentEvidence(
                kind: "check_failed",
                source: "#{chk.asset_key}:#{chk.check_name}",
                severity: if chk.blocking: "critical" else: "warning",
                summary: Scrub.redact_secrets(chk.summary, secrets)
              )
            )
          end
        end
      end
    None: Unit
  end

  # Contracts correlation
  var breached_contracts = []
  var first_breached_contract_opt = None
  for cs in cstates
    matches_filter = (req_contract is None or req_contract == Some(cs.contract_key)) and (
      req_asset is None or req_asset == Some(cs.asset_key)
    )
    if matches_filter and (cs.status == "breached" or cs.status == "stale" or cs.status == "warn")
      breached_contracts = breached_contracts.append(cs.contract_key)
      if first_breached_contract_opt is None
        first_breached_contract_opt = Some(cs)
      end
      vmsgs = parse_violations_summary(cs.violations_json)
      msg = if vmsgs.empty?: "contract status=#{cs.status}" else: vmsgs.join("; ")
      evidence = evidence.append(
        IncidentEvidence(
          kind: "contract_#{cs.status}",
          source: "#{cs.contract_key} (#{cs.asset_key})",
          severity: if cs.severity == "block": "critical" else: "warning",
          summary: Scrub.redact_secrets(msg, secrets)
        )
      )
    end
  end

  # Ingestion quarantine & sync failures correlation
  var quarantined_sources = []
  var first_source_issue_opt = None
  for sr in sstates
    matches_s = req_asset is None or req_asset == Some(sr.source_key)
    if matches_s and (sr.last_sync_status == "failed" or sr.last_quarantine_rows > 0 or sr.total_quarantine_rows > 0)
      quarantined_sources = quarantined_sources.append(sr.source_key)
      if first_source_issue_opt is None
        first_source_issue_opt = Some(sr)
      end
      qmsg = if sr.last_sync_status == "failed"
        "Source sync failed: #{sr.last_error or "unknown error"} (quarantined=#{sr.total_quarantine_rows})"
      else
        "#{sr.last_quarantine_rows} row(s) quarantined on last sync (total=#{sr.total_quarantine_rows}) -> #{sr.quarantine_relation}"
      end
      evidence = evidence.append(
        IncidentEvidence(
          kind: "source_quarantine",
          source: sr.source_key,
          severity: if sr.last_sync_status == "failed": "critical" else: "warning",
          summary: Scrub.redact_secrets(qmsg, secrets)
        )
      )
    end
  end

  # Determine primary target kind & root asset
  (target_kind, target_key, root_asset_opt) = case req_contract
    Some(ck):
      c_asset = case m.contracts.find(fn(c) c.key == ck end)
        Some(c): Some(c.asset)
        None: req_asset
      end
      ("contract", ck, c_asset)
    None:
      case req_asset
        Some(ak): ("asset", ak, Some(ak))
        None:
          case root_run_id
            Some(rid):
              fa = failed_step_assets.first
              ("run", rid, fa)
            None:
              case first_breached_contract_opt
                Some(bc): ("contract", bc.contract_key, Some(bc.asset_key))
                None:
                  case first_source_issue_opt
                    Some(si): ("source", si.source_key, Some(si.source_key))
                    None: ("project", m.project.name, None)
                  end
              end
          end
      end
  end

  # Keel drift PSI & observation alerts on root asset (or all assets if project-level)
  var drift_psi_signals = []
  obs_assets = case root_asset_opt
    Some(ak): [ak]
    None: m.assets.map(fn(a) a.key end).take(5)
  end
  if rf.exists?(dbp)
    for ak in obs_assets
      obs_list = case ControlPlane.list_observations(rf, dbp, ak, 3)
        Ok(xs): xs
        Error(_): []
      end
      case obs_list.first
        Some(o):
          case o.drift_psi_txt
            Some(psi) if not psi.trim.empty?:
              sig = "#{ak}: PSI=#{psi.trim}"
              drift_psi_signals = drift_psi_signals.append(sig)
              evidence = evidence.append(
                IncidentEvidence(
                  kind: "keel_drift_psi",
                  source: ak,
                  severity: "info",
                  summary: "Latest Keel PSI drift measurement: #{psi.trim}"
                )
              )
            Some(_) | None: Unit
          end
          for ba in o.blocking_alerts
            evidence = evidence.append(
              IncidentEvidence(
                kind: "anomaly_guardrail",
                source: ak,
                severity: "critical",
                summary: Scrub.redact_secrets(ba, secrets)
              )
            )
          end
        None: Unit
      end
    end
  end

  blast_opt = case root_asset_opt
    Some(ak):
      if m.assets.any?(fn(a) a.key == ak end)
        Some(Contracts.compute_blast_radius(m, ak, dashboards))
      else
        None
      end
    None: None
  end

  # Latest inactive snapshot version for safe rollback
  var prior_ver_opt = None
  for v in venvs
    if v.env_name == active_venv and not v.active
      case prior_ver_opt
        None: prior_ver_opt = Some(v.version)
        Some(best_v) if v.version > best_v: prior_ver_opt = Some(v.version)
        Some(_): Unit
      end
    end
  end

  # Overall severity & root cause synthesis
  has_critical = (not failed_steps.empty?) or (not breached_contracts.empty?) or (
    sstates.any?(fn(s) s.last_sync_status == "failed" end)
  )
  (severity, health_status, root_cause) = if has_critical
    rc_txt = if not failed_steps.empty?
      ev0 = evidence.first.map(fn(e) e.summary end) or "step failure"
      "Pipeline failure on step(s) [#{failed_steps.join(", ")}]: #{ev0}"
    else if not breached_contracts.empty?
      bc0 = first_breached_contract_opt
      ev0 = case bc0
        Some(c): (parse_violations_summary(c.violations_json).first or c.status)
        None: "contract violation"
      end
      "Contract violation on [#{breached_contracts.join(", ")}]: #{ev0}"
    else
      "Source ingestion failure detected on [#{quarantined_sources.join(", ")}]"
    end
    ("critical", "degraded", rc_txt)
  else if not quarantined_sources.empty?
    ("warning", "warning", "Schema drift quarantine active on [#{quarantined_sources.join(", ")}] with valid baseline tables preserved")
  else
    ("healthy", "healthy", "No active failed runs, contract breaches, or critical incidents detected")
  end

  # Ranked safe remediation actions (never mutate prod blindly)
  var actions = []
  if severity != "healthy"
    case prior_ver_opt
      Some(pv):
        actions = actions.append(
          RecommendedAction(
            id: "rollback_#{active_venv}_v#{pv}",
            kind: "rollback_env",
            title: "Rollback '#{active_venv}' to Last Green v#{pv}",
            description: "Atomically restore Virtual Environment '#{active_venv}' pointer to prior green snapshot v#{pv}.",
            risk: "low",
            method: "POST",
            endpoint: "/api/virtual-envs/rollback",
            payload_json: Json.Object({"env_name": Json.String(active_venv), "version": Json.int(pv)})
              .to_text,
            cli_command: "danaflow rollback --version #{pv} --env #{active_venv}"
          )
        )
      None: Unit
    end
  end

  case root_run_id
    Some(rid) if not failed_steps.empty?:
      actions = actions.append(
        RecommendedAction(
          id: "resume_#{rid}",
          kind: "resume_run",
          title: "Resume Failed Run '#{rid}'",
          description: "Resume wave execution starting cleanly from the first failed step.",
          risk: "low",
          method: "POST",
          endpoint: "/api/runs/#{rid}/resume",
          payload_json: "{}",
          cli_command: "danaflow materialize --select #{failed_steps.join(",")}"
        )
      )
    Some(_) | None: Unit
  end

  case root_asset_opt
    Some(ak):
      actions = actions.append(
        RecommendedAction(
          id: "stage_replay_#{ak}",
          kind: "stage_replay",
          title: "Speculative Stage Replay for '#{ak}+'",
          description: "Run '#{ak}' and downstream dependents inside an isolated Stage World without mutating #{active_venv}.",
          risk: "safe",
          method: "POST",
          endpoint: "/api/stage",
          payload_json: Json.Object({
            "selectors": Json.Array([Json.String("#{ak}+")]),
            "label": Json.String("copilot triage replay #{ak}")
          }).to_text,
          cli_command: "danaflow materialize --stage --select #{ak}+"
        )
      )
      if m.contracts.any?(fn(c) c.asset == ak end)
        actions = actions.append(
          RecommendedAction(
            id: "verify_asset_#{ak}",
            kind: "verify_contracts",
            title: "Re-Verify Data Contracts on '#{ak}'",
            description: "Run live SQL contract checks & freshness SLA validation against '#{ak}'.",
            risk: "read_only",
            method: "POST",
            endpoint: "/api/contracts/verify",
            payload_json: Json.Object({"asset_key": Json.String(ak)}).to_text,
            cli_command: "danaflow verify #{ak}"
          )
        )
      end
    None: Unit
  end

  case quarantined_sources.first
    Some(qs):
      actions = actions.append(
        RecommendedAction(
          id: "inspect_q_#{qs}",
          kind: "inspect_quarantine",
          title: "Inspect Quarantined Drift Rows for '#{qs}'",
          description: "Preview malformed or drifted records isolated in #{qs} quarantine storage.",
          risk: "read_only",
          method: "GET",
          endpoint: "/api/sources/#{qs}/quarantine?limit=25",
          payload_json: "{}",
          cli_command: "danaflow quarantine #{qs} --limit 25"
        )
      )
    None: Unit
  end

  blast_clause = case blast_opt
    Some(br):
      " Blast radius: #{br.downstream_assets.size} downstream asset(s), #{br.impacted_metrics.size} metric(s), #{br.impacted_dashboards.size} dashboard(s)."
    None: ""
  end
  summary = "[#{severity.ascii_uppercase}] #{root_cause}#{blast_clause}"
  clean_summary = Scrub.redact_secrets(summary, secrets)
  clean_root = Scrub.redact_secrets(root_cause, secrets)

  var msg_id_opt = None
  if persist?
    _mk = files.make_folder(".danaflow")
    res_j = Json.Object({
      "target_kind": Json.String(target_kind),
      "target_key": Json.String(target_key),
      "severity": Json.String(severity),
      "root_cause": Json.String(clean_root),
      "evidence": evidence.to_json,
      "blast_radius": case blast_opt
        Some(br): br.to_json
        None: Json.Null
      end
    }).to_text
    case ControlPlane.record_copilot_message(
      files,
      dbp,
      clock,
      "triage",
      "triage #{target_kind}:#{target_key}",
      clean_summary,
      "deterministic",
      None,
      res_j,
      actions.to_json.to_text,
      active_venv,
      principal
    )
      Ok(rec): msg_id_opt = Some(rec.id)
      Error(_): Unit
    end
  end

  (ver, tip) = read_ledger_summary(rf, dbp)
  Ok(
    IncidentDossier(
      target_kind: target_kind,
      target_key: target_key,
      severity: severity,
      health_status: health_status,
      root_cause: clean_root,
      summary: clean_summary,
      failed_run_id: root_run_id,
      failed_steps: failed_steps.unique,
      breached_contracts: breached_contracts.unique,
      quarantined_sources: quarantined_sources.unique,
      drift_psi_signals: drift_psi_signals.unique,
      evidence: evidence,
      blast_radius: blast_opt,
      prior_green_snapshot: prior_ver_opt,
      active_env: active_venv,
      recommended_actions: actions,
      ledger_verified: ver,
      ledger_tip_hash: tip,
      generated_at: now_txt,
      message_id: msg_id_opt
    )
  )
end

test "Copilot deterministically parses governed metric questions, supports LLM mock with strict allowlist, and triages multi-signal incidents"
  m = case parse_manifest_text(
    """
    [project]
    name = "copilot-demo"
    policy = "dana/dana.policy"

    [env.local]
    db = { Db = "sqlite://academy.sqlite" }
    virtual_env = "prod"

    [source.raw_scholarships]
    kind = "file"
    path = "data/raw_scholarships.csv"
    drift_policy = "quarantine"
    schema = { id = "text", amount = "float" }

    [asset.stg_enrollments]
    sql = "sql/stg_enrollments.sql"
    deps = ["raw_scholarships"]

    [asset.retention_cohorts]
    cmd = "echo ok"
    deps = ["stg_enrollments"]

    [metric.avg_gpa]
    asset = "stg_enrollments"
    label = "Average GPA"
    description = "Mean course GPA across student enrollments"
    measure = "avg"
    column = "gpa"
    format = "decimal"
    dimensions = ["term", "department", "status", "cohort_year"]
    time_dimension = "term"
    min_group_size = 5
    privacy_tags = ["ferpa"]

    [metric.completion_rate]
    asset = "stg_enrollments"
    label = "Course Completion Rate"
    measure = "expr"
    expr = "ROUND(100.0 * COUNT(*) / COUNT(*), 2)"
    format = "percent"
    dimensions = ["term", "department"]
    time_dimension = "term"
    min_group_size = 10

    [contract.stg_enrollments_sla]
    asset = "stg_enrollments"
    consumers = ["ir-team"]
    severity = "block"
    freshness_sla = "24h"
    range = { gpa = "0.0..4.0" }
    """,
    Env.of({})
  )
    Ok(v): v
    Error(_): stop "manifest"
  end

  # Deterministic NL parsing
  p1 = case parse_question_deterministic(m, "Average GPA by departments for 2026SP top 10", None)
    Ok(v): v
    Error(_): stop "p1"
  end
  assert p1.metric_key == "avg_gpa"
  assert p1.dimensions == ["department"]
  assert p1.filters.size == 1
  assert (p1.filters.first or stop "f1").column == "term"
  assert (p1.filters.first or stop "f1").value == "2026SP"
  assert p1.limit == 10
  assert p1.chart_type == "bar"

  p2 = case parse_question_deterministic(m, "Completion rate across terms", None)
    Ok(v): v
    Error(_): stop "p2"
  end
  assert p2.metric_key == "completion_rate"
  assert p2.dimensions == ["term"]
  assert p2.chart_type == "line"

  assert parse_question_deterministic(m, "Show me unicorns and rainbows", None) is Error(_)

  # Optional LLM planner validates & falls back cleanly on unallowlisted output
  llm_url = "https://api.llm.test/v1/chat/completions"
  llm_key = "sk-secret-key"
  llm_json = "{\"choices\":[{\"message\":{\"content\":\"{\\\"metric_key\\\":\\\"avg_gpa\\\",\\\"dimensions\\\":[\\\"department\\\",\\\"ssn_secret\\\"],\\\"filters\\\":[{\\\"column\\\":\\\"term\\\",\\\"op\\\":\\\"=\\\",\\\"value\\\":\\\"2026SP\\\"}],\\\"limit\\\":25}\"}}]}"
  fake_net = Network.fake(
    Http.replies([
      (build_llm_request(llm_url, llm_key, "gpt-4o-mini", m, "GPA by department"), Http.reply(200, llm_json))
    ])
  )
  llm_env = Env.of({
    "DANAFLOW_LLM_URL": llm_url,
    "DANAFLOW_LLM_API_KEY": llm_key
  })
  assert llm_configured?(llm_env)
  llm_res = try_llm_plan_intent(fake_net, llm_env, m, "GPA by department", None) or stop "llm"
  assert llm_res.planner_mode == "llm"
  # Disallowed column `ssn_secret` stripped automatically!
  assert llm_res.dimensions == ["department"]

  # Autonomous Incident Triage correlation over MoDB state
  files = Files.in_memory({"danaflow.toml": "[project]\nname=\"copilot-demo\"\n"})
  _mk = files.make_folder(".danaflow")
  dbp = db_path(Env.of({}))
  clk = Clock.fixed(Time.parse("2026-11-29T12:00:00Z") or stop "clk")
  _v1 = ControlPlane.record_virtual_env_snapshot(files, dbp, clk, "prod", [], None, "test")
  _v2 = ControlPlane.record_virtual_env_snapshot(files, dbp, clk, "prod", [], None, "test")
  _cs = ControlPlane.upsert_contract_status(
    files,
    dbp,
    clk,
    ContractStatusRecord(
      contract_key: "stg_enrollments_sla",
      asset_key: "stg_enrollments",
      virtual_env: "prod",
      status: "breached",
      severity: "block",
      freshness_ok: true,
      age_seconds: Some(120),
      freshness_sla_sec: Some(86400),
      row_count: Some(28),
      checks_passed: 5,
      checks_failed: 1,
      violations_json: "[{\"rule\":\"range\",\"target\":\"gpa\",\"message\":\"Column 'gpa' has 3 row(s) outside range 0.0..4.0\"}]",
      blast_radius_json: "{}",
      last_verified_at: clk.now.to_text,
      last_run_id: None,
      verified_by: "test"
    ),
    "test"
  )
  _ss = ControlPlane.record_source_sync(
    files,
    dbp,
    clk,
    "raw_scholarships",
    "file",
    "raw_scholarships",
    "raw_scholarships__quarantine",
    None,
    "{}",
    "[]",
    5,
    1,
    true,
    None,
    None,
    "test"
  )

  dossier = case triage_incident(
    files,
    Command.fake({}),
    Network.fake(Http.replies([])),
    clk,
    Env.of({}),
    m,
    None,
    None,
    None,
    true,
    "test"
  )
    Ok(d): d
    Error(_): stop "dossier"
  end
  assert dossier.severity == "critical"
  assert dossier.breached_contracts == ["stg_enrollments_sla"]
  assert dossier.quarantined_sources == ["raw_scholarships"]
  assert dossier.prior_green_snapshot == Some(1)
  assert dossier.blast_radius.map(fn(b) b.downstream_assets end) == Some(["retention_cohorts"])
  assert dossier.recommended_actions.any?(fn(a) a.kind == "rollback_env" end)
  assert dossier.recommended_actions.any?(fn(a) a.kind == "inspect_quarantine" end)
  assert dossier.message_id is Some(_)
end
