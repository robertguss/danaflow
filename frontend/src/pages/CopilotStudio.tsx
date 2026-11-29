import { useState } from "react";
import type {
  BlastRadiusSummary,
  CopilotMessageRecord,
  CopilotStudioPageProps,
} from "../arvo.gen";
import ControlShell from "../components/ControlShell";
import OpenInDanaBookButton from "../components/OpenInDanaBookButton";
import { jsonHeaders } from "../lib/csrf";

interface RecommendedAction {
  id: string;
  kind: string;
  title: string;
  description: string;
  risk: string;
  method: string;
  endpoint: string;
  payload_json: string;
  cli_command: string;
}

interface MetricQueryResult {
  metric_key: string;
  label: string;
  asset_key: string;
  format: string;
  relation: string;
  dialect: string;
  dimensions: string[];
  min_group_size_enforced: number;
  suppressed_groups: number;
  privacy_tags: string[];
  certified: boolean;
  compiled_sql: string;
  rows: Record<string, unknown>[];
}

interface CopilotAskPayload {
  question: string;
  answer: string;
  planner_mode: string;
  confidence: string;
  intent: {
    metric_key: string;
    dimensions: string[];
    chart_type: string;
    explanation: string;
  };
  query_result: MetricQueryResult;
  privacy_notice: string;
  suggested_actions: RecommendedAction[];
  ledger_verified: boolean;
  ledger_tip_hash: string;
  message_id: string | null;
}

interface IncidentEvidence {
  kind: string;
  source: string;
  severity: string;
  summary: string;
}

interface IncidentDossierPayload {
  target_kind: string;
  target_key: string;
  severity: string;
  health_status: string;
  root_cause: string;
  summary: string;
  failed_run_id: string | null;
  failed_steps: string[];
  breached_contracts: string[];
  quarantined_sources: string[];
  drift_psi_signals: string[];
  evidence: IncidentEvidence[];
  blast_radius: BlastRadiusSummary | null;
  prior_green_snapshot: number | null;
  active_env: string;
  recommended_actions: RecommendedAction[];
  ledger_verified: boolean;
  ledger_tip_hash: string;
  generated_at: string;
  message_id: string | null;
}

function formatCellValue(raw: unknown, fmt?: string): string {
  if (raw === null || raw === undefined) return "—";
  if (typeof raw === "number") {
    if (fmt === "percent") return `${raw.toFixed(2)}%`;
    if (fmt === "currency") return `$${raw.toFixed(2)}`;
    return Number.isInteger(raw) ? String(raw) : raw.toFixed(3).replace(/\.?0+$/, "");
  }
  return String(raw);
}

function riskBadgeStyle(risk: string): string {
  if (risk === "read_only") return "border-sky-700/70 bg-sky-950/60 text-sky-300";
  if (risk === "safe") return "border-emerald-700/70 bg-emerald-950/60 text-emerald-300";
  return "border-amber-700/70 bg-amber-950/60 text-amber-200";
}

function severityStyle(sev: string): string {
  if (sev === "critical") return "border-rose-700/70 bg-rose-950/70 text-rose-200";
  if (sev === "warning") return "border-amber-700/70 bg-amber-950/70 text-amber-200";
  return "border-emerald-700/70 bg-emerald-950/70 text-emerald-300";
}

export default function CopilotStudio(props: CopilotStudioPageProps) {
  const [question, setQuestion] = useState("");
  const [venvOverride, setVenvOverride] = useState("");
  const [asking, setAsking] = useState(false);
  const [askError, setAskError] = useState<string | null>(null);
  const [askReport, setAskReport] = useState<CopilotAskPayload | null>(null);
  const [showSql, setShowSql] = useState(false);

  const [triageAsset, setTriageAsset] = useState("");
  const [triageContract, setTriageContract] = useState("");
  const [triageRun, setTriageRun] = useState("");
  const [triaging, setTriaging] = useState(false);
  const [triageError, setTriageError] = useState<string | null>(null);
  const [dossier, setDossier] = useState<IncidentDossierPayload | null>(null);

  const [history, setHistory] = useState<CopilotMessageRecord[]>(props.history);
  const [actionBanner, setActionBanner] = useState<string | null>(null);
  const [runningActionId, setRunningActionId] = useState<string | null>(null);

  const quickPrompts = props.metrics.slice(0, 4).map((m) => {
    const dim = m.dimensions[0] ?? m.time_dimension;
    return dim ? `${m.label} by ${dim}` : m.label;
  });

  async function refreshHistory() {
    try {
      const res = await fetch("/api/copilot/history");
      if (res.ok) {
        const data = (await res.json()) as { history?: CopilotMessageRecord[] };
        if (data.history) setHistory(data.history);
      }
    } catch {
      // ignore non-fatal refresh error
    }
  }

  async function submitQuestion(qText?: string) {
    const q = (qText ?? question).trim();
    if (!q) return;
    setQuestion(q);
    setAsking(true);
    setAskError(null);
    setActionBanner(null);
    try {
      const res = await fetch("/api/copilot/ask", {
        method: "POST",
        headers: jsonHeaders(),
        body: JSON.stringify({
          question: q,
          virtual_env: venvOverride.trim() || undefined,
        }),
      });
      const data = (await res.json()) as Partial<CopilotAskPayload> & {
        error?: string;
        reason?: string;
        message?: string;
      };
      if (!res.ok) {
        setAskError(data.reason || data.error || data.message || `Ask failed (${res.status})`);
        return;
      }
      setAskReport(data as CopilotAskPayload);
      await refreshHistory();
    } catch (err) {
      setAskError(err instanceof Error ? err.message : "Failed executing copilot question");
    } finally {
      setAsking(false);
    }
  }

  async function runAutoTriage() {
    setTriaging(true);
    setTriageError(null);
    setActionBanner(null);
    try {
      const res = await fetch("/api/copilot/triage", {
        method: "POST",
        headers: jsonHeaders(),
        body: JSON.stringify({
          asset_key: triageAsset.trim() || undefined,
          contract_key: triageContract.trim() || undefined,
          run_id: triageRun.trim() || undefined,
        }),
      });
      const data = (await res.json()) as Partial<IncidentDossierPayload> & {
        error?: string;
        reason?: string;
        message?: string;
      };
      if (!res.ok) {
        setTriageError(data.reason || data.error || data.message || `Triage failed (${res.status})`);
        return;
      }
      setDossier(data as IncidentDossierPayload);
      await refreshHistory();
    } catch (err) {
      setTriageError(err instanceof Error ? err.message : "Failed running auto-triage");
    } finally {
      setTriaging(false);
    }
  }

  async function executeAction(action: RecommendedAction) {
    setRunningActionId(action.id);
    setActionBanner(null);
    try {
      const res =
        action.method.toUpperCase() === "GET"
          ? await fetch(action.endpoint)
          : await fetch(action.endpoint, {
              method: action.method,
              headers: jsonHeaders(),
              body: action.payload_json || "{}",
            });
      if (res.ok) {
        setActionBanner(`Executed action: ${action.title}`);
      } else {
        setActionBanner(`Action '${action.title}' returned HTTP ${res.status}`);
      }
    } catch (err) {
      setActionBanner(err instanceof Error ? err.message : "Action request failed");
    } finally {
      setRunningActionId(null);
    }
  }

  async function handleClearHistory() {
    const res = await fetch("/api/copilot/clear", {
      method: "POST",
      headers: jsonHeaders(),
      body: "{}",
    });
    if (res.ok) {
      setHistory([]);
      setActionBanner("Cleared copilot session history");
    }
  }

  return (
    <ControlShell shared={props} activeRoute="copilot" virtualEnv={props.active_env}>
      <div className="space-y-5">
        <div className="flex flex-wrap items-center justify-between gap-3">
          <div>
            <h1 className="text-xl font-bold text-white">
              Governed AI Analyst &amp; Autonomous Incident Copilot
            </h1>
            <p className="text-xs text-slate-400">
              Natural-language BI strictly compiled through governed <code>[metric.*]</code> (FERPA
              k-anonymity enforced, zero raw PII) paired with multi-signal failure triage.
            </p>
          </div>
          <div className="flex flex-wrap items-center gap-2 font-mono text-[11px]">
            <OpenInDanaBookButton />
            <span className="rounded-md border border-emerald-700/70 bg-emerald-950/60 px-2.5 py-1 text-emerald-300">
              Zero Raw PII · Governed [metric.*] Only
            </span>
            <span className="rounded-md border border-slate-700 bg-slate-900 px-2.5 py-1 text-slate-300">
              {props.llm_configured ? "LLM Assisted" : "Deterministic Planner"}
            </span>
          </div>
        </div>

        <div className="grid gap-3 sm:grid-cols-4">
          <div className="rounded-2xl border border-slate-800 bg-[#121a24] p-3.5">
            <div className="text-[11px] uppercase tracking-wide text-slate-400">Failed Runs</div>
            <div
              className={`mt-1 font-mono text-2xl font-bold ${
                props.failed_runs > 0 ? "text-rose-300" : "text-slate-300"
              }`}
            >
              {props.failed_runs}
            </div>
          </div>
          <div className="rounded-2xl border border-slate-800 bg-[#121a24] p-3.5">
            <div className="text-[11px] uppercase tracking-wide text-slate-400">Breached SLAs</div>
            <div
              className={`mt-1 font-mono text-2xl font-bold ${
                props.breached_contracts > 0 ? "text-rose-300" : "text-slate-300"
              }`}
            >
              {props.breached_contracts}
            </div>
          </div>
          <div className="rounded-2xl border border-slate-800 bg-[#121a24] p-3.5">
            <div className="text-[11px] uppercase tracking-wide text-slate-400">Quarantined Sources</div>
            <div
              className={`mt-1 font-mono text-2xl font-bold ${
                props.quarantined_sources > 0 ? "text-amber-300" : "text-slate-300"
              }`}
            >
              {props.quarantined_sources}
            </div>
          </div>
          <div className="rounded-2xl border border-slate-800 bg-[#121a24] p-3.5">
            <div className="text-[11px] uppercase tracking-wide text-slate-400">Governed Metrics</div>
            <div className="mt-1 font-mono text-2xl font-bold text-sky-300">{props.metrics.length}</div>
          </div>
        </div>

        {actionBanner ? (
          <div className="rounded-xl border border-sky-700/60 bg-sky-950/40 px-4 py-2 text-xs text-sky-200">
            {actionBanner}
          </div>
        ) : null}

        <div className="grid gap-5 lg:grid-cols-2">
          <section className="rounded-2xl border border-slate-800 bg-[#121a24] p-4 space-y-3">
            <div className="border-b border-slate-800 pb-2.5">
              <h2 className="text-sm font-semibold text-white">Ask Governed Metrics (Zero PII)</h2>
              <p className="text-xs text-slate-400">
                Translates English questions directly to allowlisted metric SQL with mandatory k-anonymity floors.
              </p>
            </div>

            <div className="grid gap-2 sm:grid-cols-3">
              <label className="sm:col-span-2 block text-xs">
                <span className="sr-only">Ask a governed question</span>
                <input
                  type="text"
                  aria-label="Ask a governed question"
                  value={question}
                  onChange={(e) => setQuestion(e.target.value)}
                  placeholder="e.g. Average GPA by department for 2026SP"
                  className="w-full rounded-lg border border-slate-700 bg-[#0e151e] px-3 py-2 text-xs text-white focus:border-sky-500 focus:outline-none"
                />
              </label>
              <label className="block text-xs">
                <span className="sr-only">Virtual Env</span>
                <input
                  type="text"
                  aria-label="Virtual Env"
                  value={venvOverride}
                  onChange={(e) => setVenvOverride(e.target.value)}
                  placeholder={`venv (${props.active_env})`}
                  className="w-full rounded-lg border border-slate-700 bg-[#0e151e] px-2.5 py-2 font-mono text-xs text-white focus:border-sky-500 focus:outline-none"
                />
              </label>
            </div>

            <div className="flex flex-wrap items-center justify-between gap-2">
              <div className="flex flex-wrap gap-1.5">
                {quickPrompts.map((qp) => (
                  <button
                    key={qp}
                    type="button"
                    onClick={() => void submitQuestion(qp)}
                    className="rounded-md border border-slate-700 bg-[#0e151e] px-2 py-1 text-[11px] text-slate-300 hover:border-sky-500/60 hover:text-white"
                  >
                    {qp}
                  </button>
                ))}
              </div>
              <button
                type="button"
                disabled={asking}
                onClick={() => void submitQuestion()}
                className="rounded-lg bg-sky-500 px-3 py-1.5 text-xs font-semibold text-slate-950 hover:bg-sky-400 disabled:opacity-50"
              >
                {asking ? "Querying..." : "Ask DanaFlow"}
              </button>
            </div>

            {askError ? (
              <div className="rounded-xl border border-rose-700/70 bg-rose-950/40 px-3 py-2 text-xs text-rose-200">
                {askError}
              </div>
            ) : null}

            {askReport ? (
              <div className="space-y-3 pt-1" data-testid="copilot-ask-result">
                <div className="rounded-xl border border-emerald-700/60 bg-emerald-950/30 p-3">
                  <div className="flex flex-wrap items-center justify-between gap-2">
                    <span className="font-mono text-xs font-semibold text-emerald-300">
                      {askReport.query_result.label} ({askReport.query_result.metric_key})
                    </span>
                    <span className="rounded bg-slate-800 px-1.5 py-0.5 font-mono text-[10px] text-slate-300">
                      {askReport.planner_mode} · {askReport.intent.chart_type}
                    </span>
                  </div>
                  <p className="mt-1 text-xs text-white">{askReport.answer}</p>
                  <p className="mt-1 font-mono text-[11px] text-amber-300" data-testid="copilot-privacy-notice">
                    {askReport.privacy_notice}
                  </p>
                </div>

                {askReport.query_result.rows.length > 0 ? (
                  <div className="overflow-x-auto rounded-xl border border-slate-800">
                    <table className="w-full text-left text-xs">
                      <thead className="bg-[#0e151e] text-[11px] uppercase text-slate-400">
                        <tr>
                          {askReport.query_result.dimensions.map((d) => (
                            <th key={d} className="px-3 py-2">
                              {d}
                            </th>
                          ))}
                          <th className="px-3 py-2">metric_value</th>
                          <th className="px-3 py-2">group_size</th>
                        </tr>
                      </thead>
                      <tbody className="divide-y divide-slate-800 bg-[#101822]">
                        {askReport.query_result.rows.map((row, idx) => (
                          <tr key={idx}>
                            {askReport.query_result.dimensions.map((d) => (
                              <td key={d} className="px-3 py-1.5 font-mono text-slate-200">
                                {formatCellValue(row[d])}
                              </td>
                            ))}
                            <td className="px-3 py-1.5 font-mono font-semibold text-sky-300">
                              {formatCellValue(row.metric_value, askReport.query_result.format)}
                            </td>
                            <td className="px-3 py-1.5 font-mono text-slate-400">
                              {formatCellValue(row.group_size)}
                            </td>
                          </tr>
                        ))}
                      </tbody>
                    </table>
                  </div>
                ) : null}

                <div className="flex flex-wrap gap-2">
                  <button
                    type="button"
                    onClick={() => setShowSql((v) => !v)}
                    className="rounded-lg border border-slate-700 px-2.5 py-1 text-xs text-slate-200 hover:bg-slate-800"
                  >
                    {showSql ? "Hide Governed SQL" : "Show Governed SQL"}
                  </button>
                  {askReport.suggested_actions.map((act) => (
                    <button
                      key={act.id}
                      type="button"
                      disabled={runningActionId !== null}
                      onClick={() => void executeAction(act)}
                      className="rounded-lg border border-sky-700/70 bg-sky-950/60 px-2.5 py-1 text-xs font-medium text-sky-200 hover:bg-sky-900/60 disabled:opacity-50"
                    >
                      {act.title}
                    </button>
                  ))}
                </div>

                {showSql ? (
                  <pre
                    data-testid="copilot-compiled-sql"
                    className="overflow-x-auto rounded-xl bg-slate-950 p-3 font-mono text-[11px] text-emerald-300"
                  >
                    {askReport.query_result.compiled_sql}
                  </pre>
                ) : null}
              </div>
            ) : null}
          </section>

          <section className="rounded-2xl border border-slate-800 bg-[#121a24] p-4 space-y-3">
            <div className="flex flex-wrap items-center justify-between gap-2 border-b border-slate-800 pb-2.5">
              <div>
                <h2 className="text-sm font-semibold text-white">Autonomous Incident Triage</h2>
                <p className="text-xs text-slate-400">
                  Correlates failed runs, breached contracts, quarantine drift, PSI signals &amp; Blast Radius.
                </p>
              </div>
              <button
                type="button"
                disabled={triaging}
                onClick={() => void runAutoTriage()}
                className="rounded-lg bg-amber-500 px-3 py-1.5 text-xs font-semibold text-slate-950 hover:bg-amber-400 disabled:opacity-50"
              >
                {triaging ? "Triaging..." : "Run Auto-Triage"}
              </button>
            </div>

            <div className="grid gap-2 sm:grid-cols-3 text-xs">
              <input
                type="text"
                aria-label="Triage Asset"
                value={triageAsset}
                onChange={(e) => setTriageAsset(e.target.value)}
                placeholder="asset (optional)"
                className="rounded-lg border border-slate-700 bg-[#0e151e] px-2.5 py-1.5 font-mono text-xs text-white"
              />
              <input
                type="text"
                aria-label="Triage Contract"
                value={triageContract}
                onChange={(e) => setTriageContract(e.target.value)}
                placeholder="contract (optional)"
                className="rounded-lg border border-slate-700 bg-[#0e151e] px-2.5 py-1.5 font-mono text-xs text-white"
              />
              <input
                type="text"
                aria-label="Triage Run"
                value={triageRun}
                onChange={(e) => setTriageRun(e.target.value)}
                placeholder="run_id (optional)"
                className="rounded-lg border border-slate-700 bg-[#0e151e] px-2.5 py-1.5 font-mono text-xs text-white"
              />
            </div>

            {triageError ? (
              <div className="rounded-xl border border-rose-700/70 bg-rose-950/40 px-3 py-2 text-xs text-rose-200">
                {triageError}
              </div>
            ) : null}

            {dossier ? (
              <div className="space-y-3" data-testid="copilot-triage-dossier">
                <div className="rounded-xl border border-slate-800 bg-[#0e151e] p-3">
                  <div className="flex flex-wrap items-center justify-between gap-2">
                    <span className="font-mono text-xs font-semibold text-white">
                      {dossier.target_kind}: {dossier.target_key}
                    </span>
                    <span
                      className={`rounded-md border px-2 py-0.5 font-mono text-[10px] font-semibold uppercase ${severityStyle(dossier.severity)}`}
                    >
                      {dossier.severity} · {dossier.health_status}
                    </span>
                  </div>
                  <p className="mt-1.5 text-xs text-slate-200">{dossier.root_cause}</p>
                  {dossier.blast_radius ? (
                    <div className="mt-2 font-mono text-[11px] text-sky-300">
                      Blast radius: {dossier.blast_radius.downstream_assets.join(", ") || "none"} · Metrics:{" "}
                      {dossier.blast_radius.impacted_metrics.join(", ") || "none"}
                    </div>
                  ) : null}
                </div>

                {dossier.evidence.length > 0 ? (
                  <div className="space-y-1.5">
                    <div className="text-[11px] font-semibold uppercase tracking-wide text-slate-400">
                      Correlated Evidence ({dossier.evidence.length})
                    </div>
                    {dossier.evidence.map((ev, idx) => (
                      <div
                        key={idx}
                        className="rounded-lg border border-slate-800 bg-[#0e151e] px-3 py-2 text-xs"
                      >
                        <div className="font-mono text-[10px] text-amber-300">
                          [{ev.kind}] {ev.source}
                        </div>
                        <div className="mt-0.5 text-slate-300">{ev.summary}</div>
                      </div>
                    ))}
                  </div>
                ) : null}

                {dossier.recommended_actions.length > 0 ? (
                  <div className="space-y-2">
                    <div className="text-[11px] font-semibold uppercase tracking-wide text-slate-400">
                      Safe Remediation Actions ({dossier.recommended_actions.length})
                    </div>
                    {dossier.recommended_actions.map((act) => (
                      <div
                        key={act.id}
                        className="flex flex-wrap items-center justify-between gap-2 rounded-xl border border-slate-800 bg-[#0e151e] p-2.5 text-xs"
                      >
                        <div className="min-w-0 flex-1">
                          <div className="flex flex-wrap items-center gap-2">
                            <span className="font-semibold text-white">{act.title}</span>
                            <span
                              className={`rounded border px-1.5 py-0.5 font-mono text-[10px] ${riskBadgeStyle(act.risk)}`}
                            >
                              {act.risk}
                            </span>
                          </div>
                          <div className="mt-0.5 text-[11px] text-slate-400">{act.description}</div>
                          <div className="mt-1 font-mono text-[10px] text-slate-500">{act.cli_command}</div>
                        </div>
                        <button
                          type="button"
                          disabled={runningActionId !== null}
                          onClick={() => void executeAction(act)}
                          className="rounded-lg border border-sky-700/70 bg-sky-950/60 px-2.5 py-1 text-xs font-medium text-sky-200 hover:bg-sky-900/60 disabled:opacity-50"
                        >
                          {runningActionId === act.id ? "Running..." : "Run Action"}
                        </button>
                      </div>
                    ))}
                  </div>
                ) : null}
              </div>
            ) : null}
          </section>
        </div>

        <section className="rounded-2xl border border-slate-800 bg-[#121a24] p-4" data-testid="copilot-history">
          <div className="flex items-center justify-between border-b border-slate-800 pb-2.5">
            <h2 className="text-sm font-semibold text-white">
              Persisted Copilot Session History ({history.length})
            </h2>
            {history.length > 0 ? (
              <button
                type="button"
                onClick={() => void handleClearHistory()}
                className="rounded-lg border border-slate-700 px-2.5 py-1 text-xs text-slate-300 hover:bg-slate-800"
              >
                Clear History
              </button>
            ) : null}
          </div>
          <div className="mt-3 space-y-2">
            {history.length === 0 ? (
              <div className="text-xs text-slate-400">No copilot interactions persisted yet.</div>
            ) : (
              history.map((h) => (
                <div key={h.id} className="rounded-xl border border-slate-800 bg-[#0e151e] p-3 text-xs">
                  <div className="flex items-center justify-between gap-2 font-mono text-[10px] text-slate-400">
                    <span>
                      {h.id} · {h.mode.toUpperCase()} · {h.planner_mode} · venv:{h.virtual_env}
                    </span>
                    <span>{h.created_at}</span>
                  </div>
                  <div className="mt-1 font-semibold text-sky-300">{h.question}</div>
                  <div className="mt-0.5 text-slate-300">{h.answer}</div>
                </div>
              ))
            )}
          </div>
        </section>
      </div>
    </ControlShell>
  );
}
