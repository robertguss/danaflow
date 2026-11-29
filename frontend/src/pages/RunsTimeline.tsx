import { Link, router } from "@inertiajs/react";
import { useState } from "react";
import type { RunsTimelinePageProps } from "../arvo.gen";
import CiDiffPanel from "../components/CiDiffPanel";
import ControlShell from "../components/ControlShell";
import OpenInDanaBookButton from "../components/OpenInDanaBookButton";
import GanttWaterfall from "../components/GanttWaterfall";
import StageDiffDrawer from "../components/StageDiffDrawer";
import { jsonHeaders } from "../lib/csrf";

type StageWorld = RunsTimelinePageProps["worlds"][number];

export default function RunsTimeline(props: RunsTimelinePageProps) {
  const [drawerWorld, setDrawerWorld] = useState<StageWorld | null>(null);
  const [proofJson, setProofJson] = useState<string | null>(null);
  const [banner, setBanner] = useState<string | null>(null);

  const activeRun = props.selected_run ?? props.runs[0] ?? null;

  async function inspectProof(runId: string) {
    const res = await fetch(`/api/runs/${encodeURIComponent(runId)}/proof`);
    if (res.ok) {
      const data = (await res.json()) as unknown;
      setProofJson(JSON.stringify(data, null, 2));
    }
  }

  async function resumeRun(runId: string) {
    const res = await fetch(`/api/runs/${encodeURIComponent(runId)}/resume`, {
      method: "POST",
      headers: jsonHeaders(),
      body: "{}",
    });
    setBanner(res.ok ? `Resumed run from failed/incomplete wave` : `Resume skipped (${res.status})`);
    if (res.ok) router.reload();
  }

  async function cancelRun(runId: string) {
    const res = await fetch(`/api/runs/${encodeURIComponent(runId)}/cancel`, {
      method: "POST",
      headers: jsonHeaders(),
      body: "{}",
    });
    setBanner(res.ok ? `Cancelled run ${runId}` : `Cancel failed (${res.status})`);
    if (res.ok) router.reload();
  }

  async function rollbackEnv(envName: string, version: number) {
    const res = await fetch("/api/virtual-envs/rollback", {
      method: "POST",
      headers: jsonHeaders(),
      body: JSON.stringify({ env_name: envName, version }),
    });
    setBanner(res.ok ? `Rolled back ${envName} to v${version}` : `Rollback failed (${res.status})`);
    if (res.ok) router.reload();
  }

  return (
    <ControlShell shared={props} activeRoute="runs">
      <div className="space-y-5">
        <div className="flex flex-wrap items-center justify-between gap-3">
          <div>
            <h1 className="text-xl font-bold text-white">Runs, Stage Worlds & Virtual Environments</h1>
            <p className="text-xs text-slate-400">
              Wave execution Gantt waterfall, resumable failures, Stage preview diffs, and instant rollbacks.
            </p>
          </div>
          <div className="flex flex-wrap items-center gap-2">
            <OpenInDanaBookButton runId={activeRun?.id} />
          </div>
        </div>

        {banner ? (
          <div className="rounded-xl border border-sky-700/60 bg-sky-950/40 px-4 py-2 text-xs text-sky-200">
            {banner}
          </div>
        ) : null}

        <div className="grid gap-5 lg:grid-cols-3">
          <div className="space-y-2 rounded-2xl border border-slate-800 bg-[#121a24] p-4">
            <h2 className="text-sm font-semibold text-white">Run History ({props.runs.length})</h2>
            <div className="space-y-2">
              {props.runs.map((r) => {
                const isSelected = activeRun?.id === r.id;
                return (
                  <Link
                    key={r.id}
                    href={`/runs?run_id=${encodeURIComponent(r.id)}`}
                    className={`block rounded-xl border p-3 text-xs transition ${
                      isSelected
                        ? "border-sky-500 bg-[#172230]"
                        : "border-slate-800 bg-[#0e151e] hover:border-slate-700"
                    }`}
                  >
                    <div className="flex items-center justify-between gap-2">
                      <span className="font-mono font-semibold text-white">{r.id}</span>
                      <span
                        className={`rounded px-1.5 py-0.5 font-mono text-[10px] ${
                          r.status === "succeeded"
                            ? "bg-emerald-950 text-emerald-300"
                            : r.status === "failed"
                              ? "bg-rose-950 text-rose-300"
                              : "bg-sky-950 text-sky-300"
                        }`}
                      >
                        {r.status}
                      </span>
                    </div>
                    <div className="mt-1 text-slate-400">
                      {r.mode} · {r.trigger} · venv:{r.virtual_env} · {r.duration_ms}ms
                    </div>
                  </Link>
                );
              })}
            </div>
          </div>

          <div className="space-y-4 lg:col-span-2">
            {activeRun ? (
              <div className="rounded-2xl border border-slate-800 bg-[#121a24] p-4">
                <div className="flex flex-wrap items-center justify-between gap-2 border-b border-slate-800 pb-3">
                  <div>
                    <div className="font-mono text-sm font-bold text-white">{activeRun.id}</div>
                    <div className="text-xs text-slate-400">{activeRun.summary || activeRun.trigger}</div>
                  </div>
                  <div className="flex flex-wrap gap-2">
                    <button
                      type="button"
                      onClick={() => void inspectProof(activeRun.id)}
                      className="rounded-lg border border-emerald-700 bg-emerald-950/60 px-2.5 py-1 text-xs font-medium text-emerald-200"
                    >
                      Run Proof Receipt
                    </button>
                    {activeRun.status === "failed" ? (
                      <button
                        type="button"
                        onClick={() => void resumeRun(activeRun.id)}
                        className="rounded-lg bg-amber-500 px-2.5 py-1 text-xs font-semibold text-slate-950"
                      >
                        Resume Failed Wave
                      </button>
                    ) : null}
                    {activeRun.status === "running" || activeRun.status === "queued" ? (
                      <button
                        type="button"
                        onClick={() => void cancelRun(activeRun.id)}
                        className="rounded-lg border border-rose-700 px-2.5 py-1 text-xs text-rose-200"
                      >
                        Cancel
                      </button>
                    ) : null}
                  </div>
                </div>

                <div className="mt-4">
                  <GanttWaterfall steps={props.steps} checks={props.checks} />
                </div>
              </div>
            ) : null}

            <section className="rounded-2xl border border-slate-800 bg-[#121a24] p-4">
              <h2 className="text-sm font-semibold text-white">Stage Preview Worlds ({props.worlds.length})</h2>
              <div className="mt-3 grid gap-2 sm:grid-cols-2">
                {props.worlds.map((w) => (
                  <button
                    key={w.world_id}
                    type="button"
                    onClick={() => setDrawerWorld(w)}
                    className="rounded-xl border border-slate-800 bg-[#0e151e] p-3 text-left text-xs hover:border-sky-500/60"
                  >
                    <div className="flex items-center justify-between font-mono">
                      <span className="font-semibold text-white">{w.world_id}</span>
                      <span className="rounded bg-slate-800 px-1.5 py-0.5 text-[10px] text-emerald-300">
                        {w.status}
                      </span>
                    </div>
                    <div className="mt-1 text-slate-300">{w.label}</div>
                  </button>
                ))}
              </div>
            </section>

            <section className="rounded-2xl border border-slate-800 bg-[#121a24] p-4">
              <h2 className="text-sm font-semibold text-white">
                Virtual Environment Snapshots ({props.virtual_envs.length})
              </h2>
              <div className="mt-3 space-y-2">
                {props.virtual_envs.map((v) => (
                  <div
                    key={v.key}
                    className="flex flex-wrap items-center justify-between gap-2 rounded-xl border border-slate-800 bg-[#0e151e] px-3 py-2 text-xs"
                  >
                    <div>
                      <span className="font-mono font-semibold text-white">
                        {v.env_name} v{v.version}
                      </span>
                      {v.active ? (
                        <span className="ml-2 rounded bg-emerald-950 px-1.5 py-0.5 font-mono text-[10px] text-emerald-300">
                          ACTIVE
                        </span>
                      ) : null}
                      <div className="font-mono text-[11px] text-slate-400">
                        by {v.created_by} at {v.created_at}
                      </div>
                    </div>
                    {!v.active ? (
                      <button
                        type="button"
                        onClick={() => void rollbackEnv(v.env_name, v.version)}
                        className="rounded-lg border border-slate-700 px-2.5 py-1 text-xs text-slate-200 hover:bg-slate-800"
                      >
                        Rollback to v{v.version}
                      </button>
                    ) : null}
                  </div>
                ))}
              </div>
            </section>

            <CiDiffPanel />
          </div>
        </div>
      </div>

      {proofJson ? (
        <div
          className="fixed inset-0 z-50 flex items-center justify-center bg-slate-950/80 p-4"
          role="dialog"
          aria-modal="true"
        >
          <div className="max-h-[85vh] w-full max-w-2xl overflow-y-auto rounded-2xl border border-slate-700 bg-[#121a24] p-5">
            <div className="flex items-center justify-between border-b border-slate-800 pb-3">
              <h3 className="text-sm font-semibold text-white">Cryptographic Run Proof Receipt</h3>
              <button
                type="button"
                onClick={() => setProofJson(null)}
                className="rounded border border-slate-700 px-2.5 py-1 text-xs text-slate-300"
              >
                Close
              </button>
            </div>
            <pre className="mt-3 overflow-x-auto rounded-xl bg-slate-950 p-3 font-mono text-xs text-emerald-300">
              {proofJson}
            </pre>
          </div>
        </div>
      ) : null}

      <StageDiffDrawer world={drawerWorld} onClose={() => setDrawerWorld(null)} />
    </ControlShell>
  );
}
