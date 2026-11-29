import { useState } from "react";
import { jsonHeaders } from "../lib/csrf";

interface CiAssetDiff {
  asset_key: string;
  mode: string;
  before_rows: number | null;
  after_rows: number | null;
  delta_rows: number | null;
  before_columns: string[];
  after_columns: string[];
  added_columns: string[];
  removed_columns: string[];
  fanout_warning: boolean;
  notes: string[];
}

interface CiMetricDiff {
  metric_key: string;
  label: string;
  asset_key: string;
  format: string;
  base_value: number | null;
  head_value: number | null;
  delta: number | null;
  delta_pct: number | null;
  base_group_size: number | null;
  head_group_size: number | null;
  base_suppressed_groups: number;
  head_suppressed_groups: number;
  min_group_size_enforced: number;
  ferpa_regression: boolean;
  status: string;
  note: string;
}

export interface CiDiffReportPayload {
  project_name: string;
  base_env: string;
  head_env: string;
  run_id: string | null;
  world_id: string | null;
  status: string;
  exit_code: number;
  changed_files: string[];
  selected_assets: string[];
  asset_diffs: CiAssetDiff[];
  metric_diffs: CiMetricDiff[];
  breaking_changes: string[];
  warnings: string[];
  failed_steps: string[];
  quarantine_total: number;
  ledger_verified: boolean;
  ledger_tip_hash: string;
  ledger_entries: number;
  markdown: string;
}

function formatMetricValue(v: number | null, fmt: string): string {
  if (v === null || Number.isNaN(v)) return "—";
  if (fmt === "percent") return `${v.toFixed(2)}%`;
  if (fmt === "currency") return `$${v.toFixed(2)}`;
  if (Number.isInteger(v)) return String(v);
  return v.toFixed(4).replace(/\.?0+$/, "");
}

function formatDelta(delta: number | null, deltaPct: number | null): string {
  if (delta === null || Number.isNaN(delta)) return "—";
  const sign = delta > 0 ? "+" : "";
  const val = Number.isInteger(delta) ? `${sign}${delta}` : `${sign}${delta.toFixed(4).replace(/\.?0+$/, "")}`;
  if (deltaPct === null || Number.isNaN(deltaPct)) return val;
  const pctSign = deltaPct > 0 ? "+" : "";
  return `${val} (${pctSign}${deltaPct.toFixed(1)}%)`;
}

function verdictBadgeClasses(status: string): string {
  if (status === "fail") return "border-rose-700/70 bg-rose-950/70 text-rose-200";
  if (status === "warn") return "border-amber-700/70 bg-amber-950/70 text-amber-200";
  return "border-emerald-700/70 bg-emerald-950/70 text-emerald-200";
}

export default function CiDiffPanel() {
  const [baseEnv, setBaseEnv] = useState("prod");
  const [headEnv, setHeadEnv] = useState("pr_stage");
  const [selectorsInput, setSelectorsInput] = useState("");
  const [failOnBreaking, setFailOnBreaking] = useState(false);
  const [allMetrics, setAllMetrics] = useState(true);
  const [loading, setLoading] = useState(false);
  const [error, setError] = useState<string | null>(null);
  const [report, setReport] = useState<CiDiffReportPayload | null>(null);
  const [showMarkdown, setShowMarkdown] = useState(false);
  const [copied, setCopied] = useState(false);

  async function runDiff() {
    setLoading(true);
    setError(null);
    setCopied(false);
    try {
      const selectors = selectorsInput
        .split(",")
        .map((s) => s.trim())
        .filter((s) => s.length > 0);
      const res = await fetch("/api/ci-diff", {
        method: "POST",
        headers: jsonHeaders(),
        body: JSON.stringify({
          base_env: baseEnv.trim() || "prod",
          head_env: headEnv.trim() || "pr_stage",
          selectors,
          all_metrics: allMetrics,
          fail_on_breaking: failOnBreaking,
        }),
      });
      const data = (await res.json()) as Partial<CiDiffReportPayload> & {
        error?: string;
        reason?: string;
        message?: string;
      };
      if (!res.ok) {
        setError(data.reason || data.error || data.message || `PR diff failed (${res.status})`);
        return;
      }
      setReport(data as CiDiffReportPayload);
    } catch (err) {
      setError(err instanceof Error ? err.message : "Failed to run PR impact diff");
    } finally {
      setLoading(false);
    }
  }

  async function copyMarkdown() {
    if (!report?.markdown) return;
    try {
      await navigator.clipboard?.writeText(report.markdown);
      setCopied(true);
    } catch {
      setCopied(false);
    }
  }

  return (
    <section
      className="rounded-2xl border border-slate-800 bg-[#121a24] p-4"
      aria-label="PR Data Impact and Metric Diff"
    >
      <div className="flex flex-wrap items-center justify-between gap-2 border-b border-slate-800 pb-3">
        <div>
          <h2 className="text-sm font-semibold text-white">PR Data Impact &amp; Metric Diff (ci-diff)</h2>
          <p className="text-xs text-slate-400">
            Execute changes inside an isolated named PR Virtual Environment, inspect schema &amp; KPI deltas, and
            preview GitHub PR Markdown.
          </p>
        </div>
        {report ? (
          <span
            className={`rounded-lg border px-2.5 py-1 font-mono text-xs font-semibold ${verdictBadgeClasses(report.status)}`}
          >
            {report.status.toUpperCase()} · {report.base_env} → {report.head_env} (exit {report.exit_code})
          </span>
        ) : null}
      </div>

      <div className="mt-3 grid gap-3 sm:grid-cols-3">
        <label className="block text-xs text-slate-300">
          <span className="mb-1 block text-[11px] uppercase tracking-wide text-slate-400">Base Env</span>
          <input
            type="text"
            value={baseEnv}
            onChange={(e) => setBaseEnv(e.target.value)}
            placeholder="prod"
            className="w-full rounded-lg border border-slate-700 bg-[#0e151e] px-2.5 py-1.5 font-mono text-xs text-white focus:border-sky-500 focus:outline-none"
          />
        </label>
        <label className="block text-xs text-slate-300">
          <span className="mb-1 block text-[11px] uppercase tracking-wide text-slate-400">Head PR Env</span>
          <input
            type="text"
            value={headEnv}
            onChange={(e) => setHeadEnv(e.target.value)}
            placeholder="pr_stage"
            className="w-full rounded-lg border border-slate-700 bg-[#0e151e] px-2.5 py-1.5 font-mono text-xs text-white focus:border-sky-500 focus:outline-none"
          />
        </label>
        <label className="block text-xs text-slate-300">
          <span className="mb-1 block text-[11px] uppercase tracking-wide text-slate-400">Selectors</span>
          <input
            type="text"
            value={selectorsInput}
            onChange={(e) => setSelectorsInput(e.target.value)}
            placeholder="stg_enrollments+"
            className="w-full rounded-lg border border-slate-700 bg-[#0e151e] px-2.5 py-1.5 font-mono text-xs text-white focus:border-sky-500 focus:outline-none"
          />
        </label>
      </div>

      <div className="mt-3 flex flex-wrap items-center justify-between gap-3">
        <div className="flex flex-wrap items-center gap-4 text-xs text-slate-300">
          <label className="inline-flex items-center gap-1.5">
            <input
              type="checkbox"
              checked={failOnBreaking}
              onChange={(e) => setFailOnBreaking(e.target.checked)}
              className="rounded border-slate-700 bg-slate-900"
            />
            <span>Fail on breaking changes</span>
          </label>
          <label className="inline-flex items-center gap-1.5">
            <input
              type="checkbox"
              checked={allMetrics}
              onChange={(e) => setAllMetrics(e.target.checked)}
              className="rounded border-slate-700 bg-slate-900"
            />
            <span>Compare all metrics</span>
          </label>
        </div>

        <button
          type="button"
          disabled={loading}
          onClick={() => void runDiff()}
          className="rounded-lg bg-sky-500 px-3 py-1.5 text-xs font-semibold text-slate-950 hover:bg-sky-400 disabled:opacity-50"
        >
          {loading ? "Running PR Impact..." : "Run PR Impact Diff"}
        </button>
      </div>

      {error ? (
        <div className="mt-3 rounded-xl border border-rose-700/70 bg-rose-950/40 px-3 py-2 text-xs text-rose-200">
          {error}
        </div>
      ) : null}

      {report ? (
        <div className="mt-4 space-y-4" data-testid="ci-diff-report">
          <div className="flex flex-wrap items-center justify-between gap-2 rounded-xl border border-slate-800 bg-[#0e151e] px-3 py-2 text-xs">
            <div className="flex flex-wrap items-center gap-3 font-mono text-[11px] text-slate-300">
              <span>
                Ledger:{" "}
                <strong className={report.ledger_verified ? "text-emerald-300" : "text-amber-300"}>
                  {report.ledger_verified ? "VERIFIED" : "UNVERIFIED"}
                </strong>
              </span>
              <span>Tip: {report.ledger_tip_hash ? `${report.ledger_tip_hash.slice(0, 16)}…` : "—"}</span>
              <span>Entries: {report.ledger_entries}</span>
              <span>Quarantined: {report.quarantine_total}</span>
            </div>
            <div className="flex flex-wrap gap-2">
              <button
                type="button"
                onClick={() => void copyMarkdown()}
                className="rounded-lg border border-slate-700 px-2.5 py-1 text-xs text-slate-200 hover:bg-slate-800"
              >
                {copied ? "Copied PR Markdown" : "Copy PR Markdown"}
              </button>
              <button
                type="button"
                onClick={() => setShowMarkdown((v) => !v)}
                className="rounded-lg border border-slate-700 px-2.5 py-1 text-xs text-slate-200 hover:bg-slate-800"
              >
                {showMarkdown ? "Hide Markdown Preview" : "Show Markdown Preview"}
              </button>
            </div>
          </div>

          {report.breaking_changes.length > 0 ? (
            <div className="rounded-xl border border-rose-700/70 bg-rose-950/40 p-3 text-xs text-rose-200">
              <div className="font-semibold">Breaking Changes ({report.breaking_changes.length})</div>
              <ul className="mt-1 list-disc space-y-0.5 pl-4 font-mono text-[11px]">
                {report.breaking_changes.map((b) => (
                  <li key={b}>{b}</li>
                ))}
              </ul>
            </div>
          ) : null}

          {report.warnings.length > 0 ? (
            <div className="rounded-xl border border-amber-700/70 bg-amber-950/40 p-3 text-xs text-amber-200">
              <div className="font-semibold">Warnings ({report.warnings.length})</div>
              <ul className="mt-1 list-disc space-y-0.5 pl-4 font-mono text-[11px]">
                {report.warnings.map((w) => (
                  <li key={w}>{w}</li>
                ))}
              </ul>
            </div>
          ) : null}

          <div>
            <h3 className="mb-2 text-xs font-semibold uppercase tracking-wide text-slate-400">
              Asset &amp; Schema Impact ({report.asset_diffs.length})
            </h3>
            {report.asset_diffs.length === 0 ? (
              <div className="rounded-xl border border-slate-800 bg-[#0e151e] px-3 py-2 text-xs text-slate-400">
                No asset table changes detected.
              </div>
            ) : (
              <div className="overflow-x-auto rounded-xl border border-slate-800">
                <table className="w-full text-left text-xs">
                  <thead className="bg-[#0e151e] text-[11px] uppercase text-slate-400">
                    <tr>
                      <th className="px-3 py-2">Asset</th>
                      <th className="px-3 py-2">Rows</th>
                      <th className="px-3 py-2">Schema Delta</th>
                      <th className="px-3 py-2">Notes</th>
                    </tr>
                  </thead>
                  <tbody className="divide-y divide-slate-800 bg-[#101822]">
                    {report.asset_diffs.map((d) => (
                      <tr key={d.asset_key}>
                        <td className="px-3 py-2 font-mono font-semibold text-white">{d.asset_key}</td>
                        <td className="px-3 py-2 font-mono text-slate-300">
                          {d.before_rows ?? "—"} → {d.after_rows ?? "—"} (
                          {d.delta_rows === null ? "—" : d.delta_rows > 0 ? `+${d.delta_rows}` : d.delta_rows})
                        </td>
                        <td className="px-3 py-2 font-mono text-[11px]">
                          <div className="flex flex-wrap gap-1">
                            {d.added_columns.map((c) => (
                              <span key={c} className="rounded bg-emerald-950 px-1.5 py-0.5 text-emerald-300">
                                +{c}
                              </span>
                            ))}
                            {d.removed_columns.map((c) => (
                              <span key={c} className="rounded bg-rose-950 px-1.5 py-0.5 text-rose-300">
                                -{c}
                              </span>
                            ))}
                            {d.fanout_warning ? (
                              <span className="rounded bg-amber-950 px-1.5 py-0.5 text-amber-300">
                                FANOUT WARNING
                              </span>
                            ) : null}
                            {d.added_columns.length === 0 &&
                            d.removed_columns.length === 0 &&
                            !d.fanout_warning ? (
                              <span className="text-slate-500">unchanged</span>
                            ) : null}
                          </div>
                        </td>
                        <td className="px-3 py-2 text-slate-300">{d.notes.join("; ") || "—"}</td>
                      </tr>
                    ))}
                  </tbody>
                </table>
              </div>
            )}
          </div>

          <div>
            <h3 className="mb-2 text-xs font-semibold uppercase tracking-wide text-slate-400">
              Governed Metric KPI Deltas ({report.metric_diffs.length})
            </h3>
            {report.metric_diffs.length === 0 ? (
              <div className="rounded-xl border border-slate-800 bg-[#0e151e] px-3 py-2 text-xs text-slate-400">
                No governed metrics matched or changed.
              </div>
            ) : (
              <div className="overflow-x-auto rounded-xl border border-slate-800">
                <table className="w-full text-left text-xs">
                  <thead className="bg-[#0e151e] text-[11px] uppercase text-slate-400">
                    <tr>
                      <th className="px-3 py-2">Metric</th>
                      <th className="px-3 py-2">Base ({report.base_env})</th>
                      <th className="px-3 py-2">Head ({report.head_env})</th>
                      <th className="px-3 py-2">Delta</th>
                      <th className="px-3 py-2">Privacy &amp; Status</th>
                    </tr>
                  </thead>
                  <tbody className="divide-y divide-slate-800 bg-[#101822]">
                    {report.metric_diffs.map((m) => (
                      <tr key={m.metric_key}>
                        <td className="px-3 py-2">
                          <div className="font-mono font-semibold text-white">{m.metric_key}</div>
                          <div className="text-[11px] text-slate-400">{m.label}</div>
                        </td>
                        <td className="px-3 py-2 font-mono text-slate-300">
                          {formatMetricValue(m.base_value, m.format)}
                        </td>
                        <td className="px-3 py-2 font-mono text-white">
                          {formatMetricValue(m.head_value, m.format)}
                        </td>
                        <td className="px-3 py-2 font-mono text-sky-300">
                          {formatDelta(m.delta, m.delta_pct)}
                        </td>
                        <td className="px-3 py-2 font-mono text-[11px]">
                          <div className="flex flex-wrap items-center gap-1.5">
                            <span className="rounded bg-slate-800 px-1.5 py-0.5 text-slate-300">
                              k≥{m.min_group_size_enforced}
                            </span>
                            {m.ferpa_regression ? (
                              <span className="rounded bg-rose-950 px-1.5 py-0.5 text-rose-300">
                                FERPA REGRESSION
                              </span>
                            ) : (
                              <span className="rounded bg-slate-800 px-1.5 py-0.5 text-slate-300">
                                {m.status}
                              </span>
                            )}
                          </div>
                          {m.note ? <div className="mt-1 text-slate-400">{m.note}</div> : null}
                        </td>
                      </tr>
                    ))}
                  </tbody>
                </table>
              </div>
            )}
          </div>

          {showMarkdown ? (
            <pre
              data-testid="ci-diff-markdown"
              className="max-h-72 overflow-auto rounded-xl border border-slate-800 bg-slate-950 p-3 font-mono text-[11px] text-slate-200"
            >
              {report.markdown}
            </pre>
          ) : null}
        </div>
      ) : null}
    </section>
  );
}
