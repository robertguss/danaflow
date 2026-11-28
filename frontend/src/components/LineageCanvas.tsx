import { Link } from "@inertiajs/react";
import { useMemo, useState } from "react";
import type { AssetGraphProps } from "../arvo.gen";

interface LineageCanvasProps {
  assets: AssetGraphProps["assets"];
  edges: AssetGraphProps["edges"];
  columnsByAsset: AssetGraphProps["columns_by_asset"];
  mermaid: string;
}

type ColumnEdge = AssetGraphProps["edges"][number];

interface BlastRadius {
  asset: string;
  column: string;
  impacted_assets: string[];
  impacted_columns: string[];
  tags: string[];
}

interface RawBlastRadius {
  asset: string;
  column: string;
  impacted_assets?: string[];
  impacted_columns?: string[];
  upstream?: ColumnEdge[];
  downstream?: ColumnEdge[];
  tags?: string[];
}

function normalizeBlastRadius(raw: RawBlastRadius): BlastRadius {
  const upstream = raw.upstream ?? [];
  const downstream = raw.downstream ?? [];
  const derivedAssets = Array.from(
    new Set([
      raw.asset,
      ...upstream.map((e) => e.from_asset),
      ...downstream.map((e) => e.to_asset),
    ]),
  );
  const derivedCols = Array.from(
    new Set([
      `${raw.asset}.${raw.column}`,
      ...upstream.map((e) => `${e.from_asset}.${e.from_column}`),
      ...downstream.map((e) => `${e.to_asset}.${e.to_column}`),
    ]),
  );
  return {
    asset: raw.asset,
    column: raw.column,
    impacted_assets:
      raw.impacted_assets && raw.impacted_assets.length > 0 ? raw.impacted_assets : derivedAssets,
    impacted_columns:
      raw.impacted_columns && raw.impacted_columns.length > 0 ? raw.impacted_columns : derivedCols,
    tags: raw.tags ?? [],
  };
}

function stalenessStyle(staleness: string): string {
  switch (staleness) {
    case "fresh":
      return "border-emerald-700/60 bg-emerald-950/60 text-emerald-300";
    case "stale_code":
    case "stale_upstream":
    case "stale_check":
      return "border-amber-700/60 bg-amber-950/60 text-amber-300";
    default:
      return "border-slate-700 bg-slate-900 text-slate-300";
  }
}

export default function LineageCanvas({
  assets,
  edges,
  columnsByAsset,
  mermaid,
}: LineageCanvasProps) {
  const [viewMode, setViewMode] = useState<"canvas" | "mermaid">("canvas");
  const [selectedAsset, setSelectedAsset] = useState<string | null>(null);
  const [selectedCol, setSelectedCol] = useState<{ asset: string; column: string } | null>(null);
  const [blast, setBlast] = useState<BlastRadius | null>(null);
  const [loadingBlast, setLoadingBlast] = useState(false);

  const waveGroups = useMemo(() => {
    const byKey = new Map(assets.map((a) => [a.key, a]));
    const depth = new Map<string, number>();

    const visit = (k: string, seen: Set<string>): number => {
      if (depth.has(k)) return depth.get(k) ?? 0;
      if (seen.has(k)) return 0;
      seen.add(k);
      const a = byKey.get(k);
      if (!a || a.deps.length === 0) {
        depth.set(k, 0);
        return 0;
      }
      let maxDep = 0;
      for (const dep of a.deps) {
        if (byKey.has(dep)) {
          maxDep = Math.max(maxDep, visit(dep, seen) + 1);
        }
      }
      depth.set(k, maxDep);
      return maxDep;
    };

    for (const a of assets) {
      visit(a.key, new Set());
    }

    const grouped = new Map<number, AssetGraphProps["assets"]>();
    for (const a of assets) {
      const w = depth.get(a.key) ?? 0;
      const arr = grouped.get(w) ?? [];
      arr.push(a);
      grouped.set(w, arr);
    }
    return [...grouped.entries()].sort((a, b) => a[0] - b[0]);
  }, [assets]);

  async function inspectColumnImpact(assetKey: string, columnName: string) {
    setSelectedAsset(assetKey);
    setSelectedCol({ asset: assetKey, column: columnName });
    setLoadingBlast(true);
    try {
      const qs = new URLSearchParams({ asset_key: assetKey, column: columnName });
      const res = await fetch(`/api/lineage/column?${qs.toString()}`);
      if (res.ok) {
        const data = (await res.json()) as { blast_radius?: RawBlastRadius | null };
        if (data.blast_radius) {
          setBlast(normalizeBlastRadius(data.blast_radius));
        } else {
          setBlast({
            asset: assetKey,
            column: columnName,
            impacted_assets: [assetKey],
            impacted_columns: [`${assetKey}.${columnName}`],
            tags: [],
          });
        }
      }
    } catch {
      // Fallback local edge traversal
      const downstream = edges
        .filter((e) => e.from_asset === assetKey && e.from_column === columnName)
        .map((e) => `${e.to_asset}.${e.to_column}`);
      setBlast({
        asset: assetKey,
        column: columnName,
        impacted_assets: [
          assetKey,
          ...edges.filter((e) => e.from_asset === assetKey).map((e) => e.to_asset),
        ],
        impacted_columns: [`${assetKey}.${columnName}`, ...downstream],
        tags: [],
      });
    } finally {
      setLoadingBlast(false);
    }
  }

  const impactedSet = new Set(blast?.impacted_assets ?? []);
  const impactedColSet = new Set(blast?.impacted_columns ?? []);

  return (
    <section className="rounded-2xl border border-slate-800 bg-[#121a24] p-4 shadow-xl">
      <div className="flex flex-wrap items-center justify-between gap-3 border-b border-slate-800 pb-3">
        <div>
          <h2 className="text-sm font-semibold text-white">
            Polyglot Asset & Column Lineage DAG
          </h2>
          <p className="text-xs text-slate-400">
            Click any column chip to trace downstream sensitivity & blast radius across SQL and Dana.
          </p>
        </div>

        <div className="flex items-center gap-2">
          {blast ? (
            <button
              type="button"
              onClick={() => {
                setBlast(null);
                setSelectedCol(null);
              }}
              className="rounded-lg border border-amber-700/60 bg-amber-950/50 px-2.5 py-1 text-xs text-amber-200"
            >
              Clear impact ({blast.asset}.{blast.column})
            </button>
          ) : null}
          <div className="inline-flex rounded-lg border border-slate-700 bg-slate-900 p-0.5 text-xs">
            <button
              type="button"
              onClick={() => setViewMode("canvas")}
              className={`rounded-md px-2.5 py-1 font-medium ${
                viewMode === "canvas" ? "bg-sky-500/20 text-sky-300" : "text-slate-400"
              }`}
            >
              Canvas
            </button>
            <button
              type="button"
              onClick={() => setViewMode("mermaid")}
              className={`rounded-md px-2.5 py-1 font-medium ${
                viewMode === "mermaid" ? "bg-sky-500/20 text-sky-300" : "text-slate-400"
              }`}
            >
              Mermaid
            </button>
          </div>
        </div>
      </div>

      {viewMode === "mermaid" ? (
        <pre className="mt-4 overflow-x-auto rounded-xl border border-slate-800 bg-slate-950 p-4 font-mono text-xs text-sky-200">
          {mermaid}
        </pre>
      ) : (
        <div className="df-canvas-grid mt-4 overflow-x-auto rounded-xl border border-slate-800/90 p-4">
          <div className="grid gap-4 md:auto-cols-fr md:grid-flow-col">
            {waveGroups.map(([waveIdx, groupAssets]) => (
              <div key={waveIdx} className="min-w-0 space-y-3">
                <div className="flex items-center justify-between px-1">
                  <span className="font-mono text-[11px] font-semibold uppercase tracking-wider text-slate-400">
                    Wave {waveIdx}
                  </span>
                  <span className="font-mono text-[11px] text-slate-500">
                    {groupAssets.length} asset{groupAssets.length === 1 ? "" : "s"}
                  </span>
                </div>

                {groupAssets.map((asset) => {
                  const cols = columnsByAsset[asset.key] ?? [];
                  const isImpacted = impactedSet.has(asset.key);
                  const isSelected = selectedAsset === asset.key;

                  return (
                    <div
                      key={asset.key}
                      onClick={() => setSelectedAsset(asset.key)}
                      className={`rounded-xl border p-3 transition ${
                        isImpacted
                          ? "border-amber-400/80 bg-amber-950/20 shadow-[0_0_20px_rgba(245,158,11,0.12)]"
                          : isSelected
                            ? "border-sky-500 bg-[#172230]"
                            : "border-slate-800 bg-[#0e151e] hover:border-slate-700"
                      }`}
                    >
                      <div className="flex items-start justify-between gap-2">
                        <div className="min-w-0">
                          <Link
                            href={`/assets/${encodeURIComponent(asset.key)}`}
                            className="block truncate text-sm font-semibold text-white hover:text-sky-300"
                          >
                            {asset.key}
                          </Link>
                          <div className="mt-0.5 truncate font-mono text-[11px] text-slate-400">
                            {asset.group} · {asset.kind_tag} · fp:{asset.fp8}
                          </div>
                        </div>
                        <span
                          className={`shrink-0 rounded-md border px-2 py-0.5 font-mono text-[10px] ${stalenessStyle(asset.staleness)}`}
                        >
                          {asset.staleness}
                        </span>
                      </div>

                      {asset.privacy_tags.length > 0 ? (
                        <div className="mt-2 flex flex-wrap gap-1">
                          {asset.privacy_tags.map((tag) => (
                            <span
                              key={tag}
                              className="rounded border border-rose-700/60 bg-rose-950/50 px-1.5 py-0.5 font-mono text-[10px] text-rose-300"
                            >
                              [{tag}]
                            </span>
                          ))}
                          {asset.k_anonymity_cleared ? (
                            <span className="rounded border border-emerald-700/60 bg-emerald-950/50 px-1.5 py-0.5 font-mono text-[10px] text-emerald-300">
                              k-anon ok
                            </span>
                          ) : null}
                        </div>
                      ) : null}

                      {cols.length > 0 ? (
                        <div className="mt-2.5 flex flex-wrap gap-1">
                          {cols.slice(0, 6).map((col) => {
                            const fq = `${asset.key}.${col.name}`;
                            const activeCol =
                              (selectedCol?.asset === asset.key && selectedCol.column === col.name) ||
                              impactedColSet.has(fq);
                            return (
                              <button
                                key={col.name}
                                type="button"
                                onClick={(e) => {
                                  e.stopPropagation();
                                  void inspectColumnImpact(asset.key, col.name);
                                }}
                                className={`rounded border px-1.5 py-0.5 font-mono text-[10px] transition ${
                                  activeCol
                                    ? "border-amber-400 bg-amber-500/20 text-amber-200"
                                    : "border-slate-700/80 bg-slate-900/90 text-slate-300 hover:border-sky-500/60"
                                }`}
                              >
                                {col.name}
                                {col.tags.length > 0 ? ` [${col.tags.join(",")}]` : ""}
                              </button>
                            );
                          })}
                          {cols.length > 6 ? (
                            <span className="px-1 font-mono text-[10px] text-slate-500">
                              +{cols.length - 6} cols
                            </span>
                          ) : null}
                        </div>
                      ) : null}

                      {asset.deps.length > 0 ? (
                        <div className="mt-2 border-t border-slate-800/80 pt-1.5 font-mono text-[10px] text-slate-500">
                          deps: {asset.deps.join(", ")}
                        </div>
                      ) : null}
                    </div>
                  );
                })}
              </div>
            ))}
          </div>
        </div>
      )}

      {loadingBlast || blast ? (
        <div className="mt-3 rounded-xl border border-amber-800/50 bg-amber-950/20 px-3 py-2 text-xs text-amber-100">
          {loadingBlast ? (
            <span>Computing column blast radius...</span>
          ) : blast ? (
            <div className="flex flex-wrap items-center gap-x-4 gap-y-1">
              <span className="font-semibold">
                Blast radius for {blast.asset}.{blast.column}:
              </span>
              <span className="font-mono text-amber-300">
                Assets ({blast.impacted_assets.length}): {blast.impacted_assets.join(" -> ")}
              </span>
              <span className="font-mono text-slate-300">
                Columns: {blast.impacted_columns.join(", ")}
              </span>
              {blast.tags.length > 0 ? (
                <span className="flex flex-wrap gap-1">
                  {blast.tags.map((t) => (
                    <span
                      key={t}
                      className="rounded border border-rose-700/60 bg-rose-950/60 px-1.5 py-0.5 font-mono text-[10px] text-rose-200"
                    >
                      [{t}]
                    </span>
                  ))}
                </span>
              ) : null}
            </div>
          ) : null}
        </div>
      ) : null}
    </section>
  );
}
