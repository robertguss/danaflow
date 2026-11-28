import { router } from "@inertiajs/react";
import { useEffect, useState } from "react";
import type { RunsTimelineProps } from "../arvo.gen";
import { jsonHeaders } from "../lib/csrf";

type WorldMeta = RunsTimelineProps["worlds"][number];

interface DiffRow {
  asset_key: string;
  mode?: string;
  before_rows?: number | null;
  after_rows?: number | null;
  delta_rows?: number | null;
  before_columns?: string[];
  after_columns?: string[];
  added_columns?: string[];
  removed_columns?: string[];
  fanout_warning?: boolean;
  notes?: string | string[];
  dry_run_stdout?: string[];
}

interface StageDiffDrawerProps {
  world: WorldMeta | null;
  onClose: () => void;
}

export default function StageDiffDrawer({ world, onClose }: StageDiffDrawerProps) {
  const [diffs, setDiffs] = useState<DiffRow[]>([]);
  const [summaryInput, setSummaryInput] = useState("Stage checks verified cleanly");
  const [busy, setBusy] = useState(false);
  const [feedback, setFeedback] = useState<string | null>(null);

  useEffect(() => {
    if (!world) return;
    setFeedback(null);
    let cancelled = false;
    async function load() {
      try {
        const res = await fetch(`/api/worlds/${encodeURIComponent(world!.world_id)}/diff`);
        if (!cancelled && res.ok) {
          const data = (await res.json()) as { diffs?: DiffRow[] };
          setDiffs(Array.isArray(data.diffs) ? data.diffs : []);
        }
      } catch {
        // Fallback to world.diff_json
      }
    }
    try {
      const parsed = JSON.parse(world.diff_json) as DiffRow[];
      if (Array.isArray(parsed)) setDiffs(parsed);
    } catch {
      setDiffs([]);
    }
    void load();
    return () => {
      cancelled = true;
    };
  }, [world]);

  if (!world) return null;

  async function proposeWorld() {
    if (!world) return;
    setBusy(true);
    setFeedback(null);
    try {
      const res = await fetch(`/api/worlds/${encodeURIComponent(world.world_id)}/propose`, {
        method: "POST",
        headers: jsonHeaders(),
        body: JSON.stringify({ summary: summaryInput }),
      });
      setFeedback(res.ok ? "Proposal recorded in MoDB World" : `Propose failed (${res.status})`);
      if (res.ok) router.reload();
    } finally {
      setBusy(false);
    }
  }

  async function promoteWorld() {
    if (!world) return;
    setBusy(true);
    setFeedback(null);
    try {
      const res = await fetch(`/api/worlds/${encodeURIComponent(world.world_id)}/promote`, {
        method: "POST",
        headers: jsonHeaders(),
        body: JSON.stringify({ target_env: "prod" }),
      });
      setFeedback(res.ok ? "Promoted Virtual Env views atomically to prod" : `Promote failed (${res.status})`);
      if (res.ok) router.reload();
    } finally {
      setBusy(false);
    }
  }

  async function dropWorld() {
    if (!world) return;
    setBusy(true);
    setFeedback(null);
    try {
      const res = await fetch(`/api/worlds/${encodeURIComponent(world.world_id)}/drop`, {
        method: "POST",
        headers: jsonHeaders(),
        body: "{}",
      });
      if (res.ok) {
        router.reload();
        onClose();
      } else {
        setFeedback(`Drop failed (${res.status})`);
      }
    } finally {
      setBusy(false);
    }
  }

  return (
    <div
      className="fixed inset-y-0 right-0 z-40 w-full max-w-xl overflow-y-auto border-l border-slate-700/90 bg-[#121a24] p-5 shadow-2xl"
      role="dialog"
      aria-label="Stage World Diff Inspector"
    >
      <div className="flex items-start justify-between gap-3 border-b border-slate-800 pb-3">
        <div>
          <span className="font-mono text-[11px] text-sky-400">STAGE WORLD · {world.world_id}</span>
          <h3 className="text-base font-semibold text-white">{world.label}</h3>
          <p className="text-xs text-slate-400">
            Status: <code className="text-slate-200">{world.status}</code> · Run {world.run_id}
          </p>
        </div>
        <button
          type="button"
          onClick={onClose}
          className="rounded-lg border border-slate-700 px-2.5 py-1 text-xs text-slate-300 hover:bg-slate-800"
        >
          Close
        </button>
      </div>

      {feedback ? (
        <div className="mt-3 rounded-lg border border-sky-700/60 bg-sky-950/40 px-3 py-2 text-xs text-sky-200">
          {feedback}
        </div>
      ) : null}

      <div className="mt-4 space-y-3">
        <div className="text-xs font-semibold uppercase tracking-wider text-slate-400">
          Before / After Stage Diffs ({diffs.length})
        </div>
        {diffs.length === 0 ? (
          <div className="rounded-xl border border-slate-800 bg-slate-950/60 p-3 text-xs text-slate-400">
            No tabular diff entries recorded; inspect physical tables bound in this world before promoting.
          </div>
        ) : (
          diffs.map((d, idx) => {
            const notesList = Array.isArray(d.notes) ? d.notes : d.notes ? [d.notes] : [];
            const addedCols = d.added_columns ?? [];
            const removedCols = d.removed_columns ?? [];
            const dryLines = d.dry_run_stdout ?? [];
            return (
              <div key={`${d.asset_key}-${idx}`} className="rounded-xl border border-slate-800 bg-[#0e151e] p-3">
                <div className="flex flex-wrap items-center justify-between gap-2">
                  <div className="flex items-center gap-2">
                    <span className="font-mono text-xs font-semibold text-white">{d.asset_key}</span>
                    {d.fanout_warning ? (
                      <span className="rounded border border-rose-700/70 bg-rose-950/70 px-1.5 py-0.5 font-mono text-[10px] font-semibold text-rose-200">
                        FANOUT WARNING
                      </span>
                    ) : null}
                  </div>
                  {d.delta_rows != null ? (
                    <span
                      className={`rounded px-2 py-0.5 font-mono text-[11px] ${
                        d.delta_rows >= 0
                          ? "bg-emerald-950 text-emerald-300"
                          : "bg-amber-950 text-amber-300"
                      }`}
                    >
                      {d.delta_rows >= 0 ? `+${d.delta_rows}` : d.delta_rows} rows
                    </span>
                  ) : null}
                </div>
                <div className="mt-1 font-mono text-[11px] text-slate-400">
                  before: {d.before_rows ?? "n/a"} · after: {d.after_rows ?? "n/a"}
                </div>
                {(addedCols.length > 0 || removedCols.length > 0) ? (
                  <div className="mt-2 flex flex-wrap gap-1.5">
                    {addedCols.map((c) => (
                      <span
                        key={`add-${c}`}
                        className="rounded border border-emerald-700/60 bg-emerald-950/50 px-1.5 py-0.5 font-mono text-[10px] text-emerald-300"
                      >
                        +{c}
                      </span>
                    ))}
                    {removedCols.map((c) => (
                      <span
                        key={`rem-${c}`}
                        className="rounded border border-rose-700/60 bg-rose-950/50 px-1.5 py-0.5 font-mono text-[10px] text-rose-300"
                      >
                        -{c}
                      </span>
                    ))}
                  </div>
                ) : null}
                {notesList.length > 0 ? (
                  <ul className="mt-1.5 space-y-0.5 text-xs text-slate-300">
                    {notesList.map((n, ni) => (
                      <li key={ni}>{n}</li>
                    ))}
                  </ul>
                ) : null}
                {dryLines.length > 0 ? (
                  <pre className="mt-2 max-h-28 overflow-auto rounded border border-slate-800 bg-slate-950 p-2 font-mono text-[11px] text-sky-200">
                    {dryLines.join("\n")}
                  </pre>
                ) : null}
              </div>
            );
          })
        )}
      </div>

      <div className="mt-5 space-y-3 border-t border-slate-800 pt-4">
        <label className="block">
          <span className="text-xs font-medium text-slate-300">Proposal Review Note</span>
          <input
            type="text"
            value={summaryInput}
            onChange={(e) => setSummaryInput(e.target.value)}
            className="mt-1 w-full rounded-lg border border-slate-700 bg-slate-950 px-3 py-1.5 text-xs text-white"
          />
        </label>

        <div className="flex flex-wrap gap-2">
          <button
            type="button"
            disabled={busy}
            onClick={() => void proposeWorld()}
            className="rounded-lg border border-slate-700 bg-slate-900 px-3 py-1.5 text-xs font-medium text-slate-200 hover:bg-slate-800"
          >
            Propose Promotion
          </button>
          <button
            type="button"
            disabled={
              busy ||
              world.status === "landed" ||
              world.status === "promoted" ||
              world.status === "dropped"
            }
            onClick={() => void promoteWorld()}
            className="rounded-lg bg-emerald-500 px-3.5 py-1.5 text-xs font-semibold text-slate-950 hover:bg-emerald-400 disabled:opacity-40"
          >
            Promote to prod
          </button>
          <button
            type="button"
            disabled={busy || world.status === "dropped"}
            onClick={() => void dropWorld()}
            className="rounded-lg border border-rose-800/70 bg-rose-950/40 px-3 py-1.5 text-xs font-medium text-rose-200 hover:bg-rose-900/50"
          >
            Drop World
          </button>
        </div>
      </div>
    </div>
  );
}
