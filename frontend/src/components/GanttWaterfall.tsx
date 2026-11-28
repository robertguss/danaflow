import { useState } from "react";
import type { RunsTimelineProps } from "../arvo.gen";

interface GanttWaterfallProps {
  steps: RunsTimelineProps["steps"];
  checks: RunsTimelineProps["checks"];
}

export default function GanttWaterfall({ steps, checks }: GanttWaterfallProps) {
  const [expandedKey, setExpandedKey] = useState<string | null>(steps[0]?.key ?? null);
  const maxDur = Math.max(...steps.map((s) => Math.max(s.duration_ms, 1)), 1);

  if (steps.length === 0) {
    return (
      <div className="rounded-xl border border-slate-800 bg-[#121a24] p-4 text-xs text-slate-400">
        No step executions recorded for this run yet.
      </div>
    );
  }

  return (
    <div className="space-y-2">
      {steps.map((step) => {
        const pct = Math.max(Math.round((step.duration_ms / maxDur) * 100), 4);
        const stepChecks = checks.filter((c) => c.asset_key === step.asset_key);
        const isOpen = expandedKey === step.key;
        const barColor =
          step.status === "succeeded"
            ? "bg-emerald-500"
            : step.status === "failed"
              ? "bg-rose-500"
              : step.status === "running"
                ? "bg-sky-400"
                : "bg-slate-600";

        return (
          <div key={step.key} className="rounded-xl border border-slate-800 bg-[#0e151e] p-3">
            <button
              type="button"
              onClick={() => setExpandedKey(isOpen ? null : step.key)}
              className="flex w-full flex-wrap items-center justify-between gap-3 text-left"
            >
              <div className="min-w-0">
                <span className="font-mono text-xs font-semibold text-white">
                  [W{step.wave_index}] {step.asset_key}
                </span>
                {step.partition_key ? (
                  <span className="ml-2 rounded bg-slate-800 px-1.5 py-0.5 font-mono text-[10px] text-sky-300">
                    {step.partition_key}
                  </span>
                ) : null}
                {step.physical_table ? (
                  <span className="ml-2 hidden font-mono text-[10px] text-slate-400 sm:inline">
                    {step.physical_table}
                  </span>
                ) : null}
              </div>

              <div className="flex items-center gap-3">
                <div className="hidden h-2.5 w-36 overflow-hidden rounded-full bg-slate-900 sm:block">
                  <div className={`h-full rounded-full ${barColor}`} style={{ width: `${pct}%` }} />
                </div>
                <span className="font-mono text-[11px] text-slate-300">{step.duration_ms}ms</span>
                <span
                  className={`rounded px-1.5 py-0.5 font-mono text-[10px] ${
                    step.status === "succeeded"
                      ? "bg-emerald-950 text-emerald-300"
                      : step.status === "failed"
                        ? "bg-rose-950 text-rose-300"
                        : "bg-slate-800 text-slate-300"
                  }`}
                >
                  {step.status}
                </span>
              </div>
            </button>

            {isOpen ? (
              <div className="mt-3 space-y-2 border-t border-slate-800/80 pt-3">
                {stepChecks.length > 0 ? (
                  <div className="flex flex-wrap gap-1.5">
                    {stepChecks.map((c) => (
                      <span
                        key={c.key}
                        className={`rounded border px-2 py-0.5 font-mono text-[10px] ${
                          c.passed
                            ? "border-emerald-800 bg-emerald-950/40 text-emerald-300"
                            : "border-rose-800 bg-rose-950/40 text-rose-300"
                        }`}
                      >
                        {c.check_name} ({c.kind}): {c.passed ? "PASS" : "FAIL"}
                      </span>
                    ))}
                  </div>
                ) : null}

                {step.stdout_tail.length > 0 ? (
                  <pre className="overflow-x-auto rounded-lg bg-slate-950 p-2.5 font-mono text-[11px] text-slate-200">
                    {step.stdout_tail.join("\n")}
                  </pre>
                ) : null}

                {step.stderr_tail.length > 0 ? (
                  <pre className="overflow-x-auto rounded-lg border border-rose-900/60 bg-rose-950/30 p-2.5 font-mono text-[11px] text-rose-200">
                    {step.stderr_tail.join("\n")}
                  </pre>
                ) : null}
              </div>
            ) : null}
          </div>
        );
      })}
    </div>
  );
}
