import { Link, router } from "@inertiajs/react";
import { useState } from "react";
import type { AssetDetailPageProps } from "../arvo.gen";
import ControlShell from "../components/ControlShell";
import OpenInDanaBookButton from "../components/OpenInDanaBookButton";
import PartitionMatrix from "../components/PartitionMatrix";
import SparklineCard from "../components/SparklineCard";
import { jsonHeaders } from "../lib/csrf";

interface PreviewPayload {
  view?: string;
  dialect?: string;
  note?: string;
  rows?: Record<string, unknown>[];
}

export default function AssetDetail(props: AssetDetailPageProps) {
  const { asset } = props;
  const [busy, setBusy] = useState(false);
  const [exporting, setExporting] = useState(false);
  const [banner, setBanner] = useState<string | null>(null);
  const [preview, setPreview] = useState<PreviewPayload | null>(null);
  const [loadingPreview, setLoadingPreview] = useState(false);
  const [blastResult, setBlastResult] = useState<{
    column: string;
    impacted_assets: string[];
    impacted_columns: string[];
    tags: string[];
  } | null>(null);

  const rowSeries = [...props.observations]
    .reverse()
    .map((o) => o.row_count)
    .filter((v): v is number => typeof v === "number");
  const durSeries = [...props.observations].reverse().map((o) => o.duration_ms);
  const latestObs = props.observations[0] ?? null;
  const danabookHref = props.danabook_url
    ? `${props.danabook_url.replace(/\/+$/, "")}/explorer?asset=${encodeURIComponent(asset.key)}&source=${encodeURIComponent(asset.source_path)}&fp=${encodeURIComponent(asset.fp8)}&from=danaflow`
    : null;
  const rowBadge =
    latestObs && latestObs.blocking_alerts.length > 0
      ? latestObs.drift_psi_txt
        ? `ANOMALY ALERT · PSI ${latestObs.drift_psi_txt}`
        : "ANOMALY ALERT"
      : latestObs?.drift_psi_txt
        ? `PSI ${latestObs.drift_psi_txt}`
        : asset.k_anonymity_cleared
          ? "k-anon cleared"
          : null;

  async function runAsset(stage: boolean) {
    setBusy(true);
    setBanner(null);
    try {
      const res = await fetch(stage ? "/api/stage" : "/api/materialize", {
        method: "POST",
        headers: jsonHeaders(),
        body: JSON.stringify({
          selectors: [asset.key],
          sync: true,
          label: stage ? `Stage ${asset.key}` : undefined,
        }),
      });
      if (res.ok) {
        setBanner(stage ? `Stage World completed for ${asset.key}` : `Materialized ${asset.key}`);
        router.reload();
      } else {
        setBanner(`Action failed (${res.status})`);
      }
    } finally {
      setBusy(false);
    }
  }

  async function exportParquet() {
    setExporting(true);
    setBanner(null);
    const defaultOut = `.danaflow/exports/${asset.key}.parquet`;
    try {
      const res = await fetch(
        `/api/assets/${encodeURIComponent(asset.key)}/export-parquet`,
        {
          method: "POST",
          headers: jsonHeaders(),
          body: JSON.stringify({
            output_path: defaultOut,
            compression: "zstd",
          }),
        },
      );
      const data = (await res.json()) as {
        ok?: boolean;
        output?: string;
        row_count?: number;
        size_bytes?: number;
        reason?: string;
      };
      if (res.ok && data.ok) {
        setBanner(
          `Exported Parquet -> ${data.output ?? defaultOut} (${data.row_count ?? 0} rows, ${data.size_bytes ?? 0} B)`,
        );
      } else {
        setBanner(`Parquet export failed: ${data.reason ?? res.status}`);
      }
    } finally {
      setExporting(false);
    }
  }

  async function loadPreview() {
    setLoadingPreview(true);
    try {
      const res = await fetch(`/api/assets/${encodeURIComponent(asset.key)}/preview`);
      if (res.ok) {
        setPreview((await res.json()) as PreviewPayload);
      }
    } finally {
      setLoadingPreview(false);
    }
  }

  async function inspectColumn(colName: string) {
    const qs = new URLSearchParams({ asset_key: asset.key, column: colName });
    const res = await fetch(`/api/lineage/column?${qs.toString()}`);
    if (res.ok) {
      const data = (await res.json()) as {
        blast_radius?: {
          impacted_assets?: string[];
          impacted_columns?: string[];
          upstream?: { from_asset: string; from_column: string }[];
          downstream?: { to_asset: string; to_column: string }[];
          tags?: string[];
        };
      };
      const br = data.blast_radius;
      const derivedAssets = Array.from(
        new Set([
          asset.key,
          ...(br?.upstream ?? []).map((e) => e.from_asset),
          ...(br?.downstream ?? []).map((e) => e.to_asset),
        ]),
      );
      const derivedCols = Array.from(
        new Set([
          `${asset.key}.${colName}`,
          ...(br?.upstream ?? []).map((e) => `${e.from_asset}.${e.from_column}`),
          ...(br?.downstream ?? []).map((e) => `${e.to_asset}.${e.to_column}`),
        ]),
      );
      setBlastResult({
        column: colName,
        impacted_assets:
          br?.impacted_assets && br.impacted_assets.length > 0 ? br.impacted_assets : derivedAssets,
        impacted_columns:
          br?.impacted_columns && br.impacted_columns.length > 0 ? br.impacted_columns : derivedCols,
        tags: br?.tags ?? [],
      });
    }
  }

  return (
    <ControlShell shared={props} activeRoute="detail">
      <div className="space-y-5">
        <div className="flex flex-wrap items-start justify-between gap-3">
          <div>
            <Link href="/" className="text-xs text-sky-400 hover:underline">
              ← Back to Asset Graph
            </Link>
            <h1 className="mt-1 text-xl font-bold text-white">{asset.key}</h1>
            <p className="text-xs text-slate-400">
              {asset.description || asset.source_path} · group:{asset.group} · runtime:{asset.kind_tag} · fp:{asset.fp8}
            </p>
          </div>

          <div className="flex flex-wrap items-center gap-2">
            <OpenInDanaBookButton assetKey={asset.key} />
            {danabookHref ? (
              <a
                href={danabookHref}
                target="_blank"
                rel="noreferrer"
                className="rounded-lg border border-slate-700 px-3 py-2 text-xs text-slate-200 hover:bg-slate-800"
              >
                DanaBook Link ↗
              </a>
            ) : null}
            <button
              type="button"
              disabled={exporting}
              onClick={() => void exportParquet()}
              className="rounded-lg border border-indigo-700 bg-indigo-950/60 px-3 py-2 text-xs font-semibold text-indigo-200 hover:bg-indigo-900/60"
            >
              {exporting ? "Exporting..." : "Export Parquet"}
            </button>
            <button
              type="button"
              disabled={busy}
              onClick={() => void runAsset(true)}
              className="rounded-lg border border-emerald-700 bg-emerald-950/60 px-3 py-2 text-xs font-semibold text-emerald-200 hover:bg-emerald-900/60"
            >
              Stage Preview
            </button>
            <button
              type="button"
              disabled={busy}
              onClick={() => void runAsset(false)}
              className="rounded-lg bg-sky-500 px-3.5 py-2 text-xs font-semibold text-slate-950 hover:bg-sky-400"
            >
              {busy ? "Running..." : "Materialize Asset"}
            </button>
          </div>
        </div>

        {banner ? (
          <div className="rounded-xl border border-sky-700/60 bg-sky-950/40 px-4 py-2 text-xs text-sky-200">
            {banner}
          </div>
        ) : null}

        <div className="grid gap-3 md:grid-cols-2">
          <SparklineCard
            title="Row Count Telemetry (14-run baseline)"
            subtitle="Guardrail & rolling median anomaly window"
            points={rowSeries}
            accent="emerald"
            latestBadge={rowBadge}
          />
          <SparklineCard
            title="Step Duration Telemetry"
            subtitle={`Staleness: ${asset.staleness} (${asset.staleness_reason})`}
            points={durSeries}
            unit="ms"
            accent="sky"
            latestBadge={asset.policy_ok ? "policy:OK" : "policy:WARN"}
          />
        </div>

        <section className="rounded-xl border border-slate-800 bg-[#121a24] p-4">
          <div className="flex flex-wrap items-center justify-between gap-2 border-b border-slate-800 pb-3">
            <div>
              <h2 className="text-sm font-semibold text-white">
                Schema, Sensitivity Tags & Column Impact ({props.columns.length})
              </h2>
              <p className="text-xs text-slate-400">
                {asset.pushdown_summary || "Static Dana & SQLKeel AST introspection"}
              </p>
            </div>
            <button
              type="button"
              onClick={() => void loadPreview()}
              disabled={loadingPreview}
              className="rounded-lg border border-slate-700 bg-slate-900 px-3 py-1.5 text-xs text-slate-200 hover:bg-slate-800"
            >
              {loadingPreview ? "Querying..." : "Preview Data"}
            </button>
          </div>

          <div className="mt-3 overflow-x-auto">
            <table className="w-full text-left text-xs">
              <thead>
                <tr className="border-b border-slate-800 text-slate-400">
                  <th className="py-2 pr-4">Column</th>
                  <th className="py-2 pr-4">Type</th>
                  <th className="py-2 pr-4">Schema</th>
                  <th className="py-2">Governance Tags</th>
                </tr>
              </thead>
              <tbody>
                {props.columns.map((c) => (
                  <tr key={`${c.schema_name}.${c.name}`} className="border-b border-slate-800/60">
                    <td className="py-2 pr-4">
                      <button
                        type="button"
                        onClick={() => void inspectColumn(c.name)}
                        className="font-mono font-semibold text-sky-300 hover:underline"
                      >
                        {c.name}
                      </button>
                    </td>
                    <td className="py-2 pr-4 font-mono text-slate-300">{c.ty}</td>
                    <td className="py-2 pr-4 font-mono text-slate-400">{c.schema_name}</td>
                    <td className="py-2">
                      <div className="flex flex-wrap gap-1">
                        {c.tags.length === 0 ? (
                          <span className="text-slate-500">public</span>
                        ) : (
                          c.tags.map((t) => (
                            <span
                              key={t}
                              className="rounded border border-rose-700/60 bg-rose-950/50 px-1.5 py-0.5 font-mono text-[10px] text-rose-300"
                            >
                              [{t}]
                            </span>
                          ))
                        )}
                      </div>
                    </td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>

          {blastResult ? (
            <div className="mt-3 flex flex-wrap items-center gap-2 rounded-lg border border-amber-700/50 bg-amber-950/25 p-3 text-xs text-amber-100">
              <span>
                Impact for <code className="font-semibold">{blastResult.column}</code>: assets{" "}
                <code className="text-amber-300">{blastResult.impacted_assets.join(" -> ")}</code> ·
                columns <code>{blastResult.impacted_columns.join(", ")}</code>
              </span>
              {blastResult.tags.map((t) => (
                <span
                  key={t}
                  className="rounded border border-rose-700/60 bg-rose-950/50 px-1.5 py-0.5 font-mono text-[10px] text-rose-200"
                >
                  [{t}]
                </span>
              ))}
            </div>
          ) : null}

          {preview ? (
            <div className="mt-4 rounded-xl border border-slate-800 bg-slate-950 p-3">
              <div className="flex items-center justify-between text-xs text-slate-400">
                <span>
                  Preview {preview.view ? `view: ${preview.view}` : asset.key}
                  {preview.dialect ? ` (${preview.dialect})` : ""}
                </span>
                {preview.note ? <span>{preview.note}</span> : null}
              </div>
              {preview.rows && preview.rows.length > 0 ? (
                <pre className="mt-2 overflow-x-auto font-mono text-[11px] text-emerald-200">
                  {JSON.stringify(preview.rows, null, 2)}
                </pre>
              ) : null}
            </div>
          ) : null}
        </section>

        <PartitionMatrix
          assetKey={asset.key}
          definedKeys={props.partition_keys_defined}
          records={props.partitions}
        />

        <section className="rounded-xl border border-slate-800 bg-[#121a24] p-4">
          <h2 className="text-sm font-semibold text-white">
            Quality Checks ({props.checks.length}) & Recent Step Runs ({props.recent_steps.length})
          </h2>
          <div className="mt-3 grid gap-2 sm:grid-cols-2">
            {props.checks.map((chk) => (
              <div key={chk.key} className="rounded-lg border border-slate-800 bg-[#0e151e] p-3 text-xs">
                <div className="flex items-center justify-between">
                  <span className="font-mono font-semibold text-white">
                    {chk.check_name} ({chk.kind})
                  </span>
                  <span
                    className={`rounded px-1.5 py-0.5 font-mono text-[10px] ${
                      chk.passed ? "bg-emerald-950 text-emerald-300" : "bg-rose-950 text-rose-300"
                    }`}
                  >
                    {chk.passed ? "PASS" : "FAIL"}
                  </span>
                </div>
                <div className="mt-1 text-slate-400">{chk.summary}</div>
              </div>
            ))}
          </div>

          {props.recent_steps.length > 0 ? (
            <div className="mt-4 space-y-2">
              {props.recent_steps.slice(0, 5).map((sr) => (
                <div key={sr.key} className="rounded-lg border border-slate-800 bg-[#0e151e] p-3 text-xs">
                  <div className="flex items-center justify-between font-mono">
                    <Link href={`/runs?run_id=${encodeURIComponent(sr.run_id)}`} className="text-sky-300 hover:underline">
                      {sr.run_id}
                    </Link>
                    <span className="text-slate-300">
                      {sr.status} · {sr.duration_ms}ms
                    </span>
                  </div>
                  {sr.stdout_tail.length > 0 ? (
                    <pre className="mt-2 overflow-x-auto rounded bg-slate-950 p-2 font-mono text-[11px] text-slate-300">
                      {sr.stdout_tail.join("\n")}
                    </pre>
                  ) : null}
                </div>
              ))}
            </div>
          ) : null}
        </section>
      </div>
    </ControlShell>
  );
}
