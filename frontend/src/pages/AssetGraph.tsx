import { Link, router } from "@inertiajs/react";
import { useMemo, useState } from "react";
import type { AssetGraphPageProps } from "../arvo.gen";
import ControlShell from "../components/ControlShell";
import OpenInDanaBookButton from "../components/OpenInDanaBookButton";
import LineageCanvas from "../components/LineageCanvas";
import StageDiffDrawer from "../components/StageDiffDrawer";
import { jsonHeaders } from "../lib/csrf";

type StageWorld = AssetGraphPageProps["open_worlds"][number];

export default function AssetGraph(props: AssetGraphPageProps) {
  const [groupFilter, setGroupFilter] = useState("all");
  const [kindFilter, setKindFilter] = useState("all");
  const [piiOnly, setPiiOnly] = useState(false);
  const [busyAction, setBusyAction] = useState<string | null>(null);
  const [banner, setBanner] = useState<string | null>(null);
  const [drawerWorld, setDrawerWorld] = useState<StageWorld | null>(null);

  const groups = useMemo(
    () => Array.from(new Set(props.assets.map((a) => a.group))).sort(),
    [props.assets],
  );
  const kinds = useMemo(
    () => Array.from(new Set(props.assets.map((a) => a.kind_tag))).sort(),
    [props.assets],
  );

  const filteredAssets = useMemo(
    () =>
      props.assets.filter((a) => {
        if (groupFilter !== "all" && a.group !== groupFilter) return false;
        if (kindFilter !== "all" && a.kind_tag !== kindFilter) return false;
        if (piiOnly && a.privacy_tags.length === 0) return false;
        return true;
      }),
    [props.assets, groupFilter, kindFilter, piiOnly],
  );

  const staleCount = props.assets.filter((a) => a.staleness !== "fresh").length;
  const piiCount = props.assets.filter((a) => a.privacy_tags.length > 0).length;
  const latestVenv = props.active_envs[0] ?? null;

  async function triggerMaterialize(staleOnly: boolean) {
    setBusyAction(staleOnly ? "stale" : "all");
    setBanner(null);
    try {
      const res = await fetch("/api/materialize", {
        method: "POST",
        headers: jsonHeaders(),
        body: JSON.stringify({ stale_only: staleOnly, sync: false }),
      });
      if (res.ok) {
        const data = (await res.json()) as { run?: { id?: string } };
        setBanner(`Queued run ${data.run?.id ?? ""}`);
        router.reload();
      } else {
        setBanner(`Materialize failed (${res.status})`);
      }
    } finally {
      setBusyAction(null);
    }
  }

  async function triggerStagePreview() {
    setBusyAction("stage");
    setBanner(null);
    try {
      const res = await fetch("/api/stage", {
        method: "POST",
        headers: jsonHeaders(),
        body: JSON.stringify({ label: "Graph Stage Preview" }),
      });
      if (res.ok) {
        const data = (await res.json()) as { world?: StageWorld | null };
        setBanner(`Stage World ready: ${data.world?.world_id ?? "created"}`);
        if (data.world) {
          setDrawerWorld(data.world);
        }
        router.reload();
      } else {
        setBanner(`Stage run failed (${res.status})`);
      }
    } finally {
      setBusyAction(null);
    }
  }

  async function rollbackToVersion(version: number) {
    setBusyAction("rollback");
    setBanner(null);
    try {
      const res = await fetch("/api/virtual-envs/rollback", {
        method: "POST",
        headers: jsonHeaders(),
        body: JSON.stringify({ env_name: props.virtual_env, version }),
      });
      if (res.ok) {
        setBanner(`Rolled back virtual env ${props.virtual_env} to version v${version}`);
        router.reload();
      } else {
        setBanner(`Rollback failed (${res.status})`);
      }
    } finally {
      setBusyAction(null);
    }
  }

  return (
    <ControlShell shared={props} activeRoute="graph" virtualEnv={props.virtual_env}>
      <div className="space-y-5">
        <div className="flex flex-wrap items-center justify-between gap-3">
          <div>
            <h1 className="text-xl font-bold tracking-tight text-white">
              {props.project_name} Control Plane
            </h1>
            <p className="text-xs text-slate-400">
              Virtual Data Environment <code className="text-emerald-300">{props.virtual_env}</code>
              {latestVenv ? ` · active v${latestVenv.version}` : ""} · zero-copy swaps & cryptographic audit proofs
            </p>
          </div>

          <div className="flex flex-wrap items-center gap-2">
            <button
              type="button"
              disabled={busyAction !== null}
              onClick={() => void triggerMaterialize(false)}
              className="rounded-lg bg-sky-500 px-3.5 py-2 text-xs font-semibold text-slate-950 hover:bg-sky-400 disabled:opacity-50"
            >
              {busyAction === "all" ? "Queuing..." : "Materialize All"}
            </button>
            <button
              type="button"
              disabled={busyAction !== null}
              onClick={() => void triggerMaterialize(true)}
              className="rounded-lg border border-amber-600/70 bg-amber-950/50 px-3 py-2 text-xs font-semibold text-amber-200 hover:bg-amber-900/50 disabled:opacity-50"
            >
              {busyAction === "stale" ? "Queuing..." : `Materialize Stale (${staleCount})`}
            </button>
            <button
              type="button"
              disabled={busyAction !== null}
              onClick={() => void triggerStagePreview()}
              className="rounded-lg border border-emerald-600/70 bg-emerald-950/50 px-3 py-2 text-xs font-semibold text-emerald-200 hover:bg-emerald-900/50 disabled:opacity-50"
            >
              {busyAction === "stage" ? "Staging..." : "Stage Preview"}
            </button>
            <OpenInDanaBookButton />
          </div>
        </div>

        {banner ? (
          <div className="rounded-xl border border-sky-700/60 bg-sky-950/50 px-4 py-2.5 text-xs text-sky-200">
            {banner}
          </div>
        ) : null}

        <div className="grid grid-cols-2 gap-3 sm:grid-cols-4">
          <div className="rounded-xl border border-slate-800 bg-[#121a24] p-3.5">
            <div className="text-[11px] uppercase tracking-wider text-slate-400">Assets</div>
            <div className="mt-1 font-mono text-2xl font-bold text-white">{props.assets.length}</div>
          </div>
          <div className="rounded-xl border border-slate-800 bg-[#121a24] p-3.5">
            <div className="text-[11px] uppercase tracking-wider text-slate-400">Needs Run</div>
            <div className="mt-1 font-mono text-2xl font-bold text-amber-300">{staleCount}</div>
          </div>
          <div className="rounded-xl border border-slate-800 bg-[#121a24] p-3.5">
            <div className="text-[11px] uppercase tracking-wider text-slate-400">Governed PII</div>
            <div className="mt-1 font-mono text-2xl font-bold text-rose-300">{piiCount}</div>
          </div>
          <div className="rounded-xl border border-slate-800 bg-[#121a24] p-3.5">
            <div className="text-[11px] uppercase tracking-wider text-slate-400">Open Worlds</div>
            <div className="mt-1 font-mono text-2xl font-bold text-emerald-300">
              {props.open_worlds.length}
            </div>
          </div>
        </div>

        {props.open_worlds.length > 0 ? (
          <div className="rounded-xl border border-emerald-800/60 bg-emerald-950/25 p-3.5">
            <div className="flex flex-wrap items-center justify-between gap-2">
              <span className="text-xs font-semibold text-emerald-200">
                Open Stage Preview Worlds Ready for Diff & Promotion ({props.open_worlds.length})
              </span>
              <div className="flex flex-wrap gap-2">
                {props.open_worlds.map((w) => (
                  <button
                    key={w.world_id}
                    type="button"
                    onClick={() => setDrawerWorld(w)}
                    className="rounded-lg border border-emerald-700/70 bg-emerald-950/70 px-2.5 py-1 font-mono text-xs text-emerald-200 hover:bg-emerald-900/70"
                  >
                    Inspect {w.world_id} ({w.status})
                  </button>
                ))}
              </div>
            </div>
          </div>
        ) : null}

        <div className="flex flex-wrap items-center justify-between gap-3 rounded-xl border border-slate-800 bg-[#121a24] px-3.5 py-2.5">
          <div className="flex flex-wrap items-center gap-2 text-xs">
            <select
              aria-label="Filter by group"
              value={groupFilter}
              onChange={(e) => setGroupFilter(e.target.value)}
              className="rounded-lg border border-slate-700 bg-slate-900 px-2.5 py-1 text-xs text-slate-200"
            >
              <option value="all">All groups</option>
              {groups.map((g) => (
                <option key={g} value={g}>
                  group:{g}
                </option>
              ))}
            </select>

            <select
              aria-label="Filter by asset kind"
              value={kindFilter}
              onChange={(e) => setKindFilter(e.target.value)}
              className="rounded-lg border border-slate-700 bg-slate-900 px-2.5 py-1 text-xs text-slate-200"
            >
              <option value="all">All runtimes</option>
              {kinds.map((k) => (
                <option key={k} value={k}>
                  {k}
                </option>
              ))}
            </select>

            <label className="flex cursor-pointer items-center gap-1.5 rounded-lg border border-slate-700 px-2.5 py-1 text-xs text-slate-300">
              <input
                type="checkbox"
                checked={piiOnly}
                onChange={(e) => setPiiOnly(e.target.checked)}
                className="accent-rose-400"
              />
              PII / FERPA Only
            </label>
          </div>

          {props.active_envs.length > 1 ? (
            <div className="flex items-center gap-2 text-xs">
              <span className="text-slate-400">Rollback env:</span>
              {props.active_envs.slice(1, 4).map((snap) => (
                <button
                  key={snap.key}
                  type="button"
                  onClick={() => void rollbackToVersion(snap.version)}
                  className="rounded border border-slate-700 bg-slate-900 px-2 py-0.5 font-mono text-[11px] text-slate-300 hover:bg-slate-800"
                >
                  Restore v{snap.version}
                </button>
              ))}
            </div>
          ) : null}
        </div>

        <LineageCanvas
          assets={filteredAssets}
          edges={props.edges}
          columnsByAsset={props.columns_by_asset}
          mermaid={props.mermaid}
        />

        {props.recent_runs.length > 0 ? (
          <section className="rounded-2xl border border-slate-800 bg-[#121a24] p-4">
            <div className="flex items-center justify-between">
              <h2 className="text-sm font-semibold text-white">Recent Runs</h2>
              <Link href="/runs" className="text-xs text-sky-400 hover:underline">
                View all runs
              </Link>
            </div>
            <div className="mt-3 grid gap-2 sm:grid-cols-2 lg:grid-cols-3">
              {props.recent_runs.slice(0, 6).map((r) => (
                <Link
                  key={r.id}
                  href={`/runs?run_id=${encodeURIComponent(r.id)}`}
                  className="rounded-xl border border-slate-800 bg-[#0e151e] p-3 hover:border-slate-700"
                >
                  <div className="flex items-center justify-between gap-2">
                    <span className="font-mono text-xs font-semibold text-white">{r.id}</span>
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
                  <div className="mt-1 truncate text-xs text-slate-400">
                    {r.mode} · {r.trigger} · {r.duration_ms}ms
                  </div>
                </Link>
              ))}
            </div>
          </section>
        ) : null}
      </div>

      <StageDiffDrawer world={drawerWorld} onClose={() => setDrawerWorld(null)} />
    </ControlShell>
  );
}
