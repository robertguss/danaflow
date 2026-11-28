import { router } from "@inertiajs/react";
import { useState } from "react";
import type { AssetDetailProps } from "../arvo.gen";
import { jsonHeaders } from "../lib/csrf";

interface PartitionMatrixProps {
  assetKey: string;
  definedKeys: string[];
  records: AssetDetailProps["partitions"];
}

export default function PartitionMatrix({
  assetKey,
  definedKeys,
  records,
}: PartitionMatrixProps) {
  const byKey = new Map(records.map((r) => [r.partition_key, r]));
  const allKeys = Array.from(new Set([...definedKeys, ...records.map((r) => r.partition_key)]));
  const [selected, setSelected] = useState<string[]>([]);
  const [running, setRunning] = useState(false);
  const [statusMsg, setStatusMsg] = useState<string | null>(null);

  if (allKeys.length === 0) {
    return (
      <div className="rounded-xl border border-slate-800 bg-[#121a24] p-4 text-xs text-slate-400">
        No partitions declared for <code className="text-slate-300">{assetKey}</code>.
      </div>
    );
  }

  function toggleKey(k: string) {
    setSelected((prev) => (prev.includes(k) ? prev.filter((x) => x !== k) : [...prev, k]));
  }

  function selectMissing() {
    setSelected(allKeys.filter((k) => byKey.get(k)?.status !== "materialized"));
  }

  async function triggerBackfill() {
    if (selected.length === 0) return;
    setRunning(true);
    setStatusMsg(null);
    try {
      const res = await fetch("/api/backfill", {
        method: "POST",
        headers: jsonHeaders(),
        body: JSON.stringify({ asset_key: assetKey, partition_keys: selected }),
      });
      if (res.ok) {
        setStatusMsg(`Backfilled ${selected.length} partition(s)`);
        setSelected([]);
        router.reload();
      } else {
        setStatusMsg(`Backfill failed (${res.status})`);
      }
    } catch {
      setStatusMsg("Backfill network error");
    } finally {
      setRunning(false);
    }
  }

  return (
    <div className="rounded-xl border border-slate-800 bg-[#121a24] p-4">
      <div className="flex flex-wrap items-center justify-between gap-2 border-b border-slate-800 pb-3">
        <div>
          <h3 className="text-sm font-semibold text-white">Partition Health Matrix</h3>
          <p className="text-xs text-slate-400">
            Select partition tiles to backfill declaratively.
          </p>
        </div>
        <div className="flex flex-wrap items-center gap-2">
          <button
            type="button"
            onClick={selectMissing}
            className="rounded-lg border border-slate-700 px-2.5 py-1 text-xs text-slate-300 hover:bg-slate-800"
          >
            Select Missing
          </button>
          <button
            type="button"
            onClick={() => void triggerBackfill()}
            disabled={selected.length === 0 || running}
            className="rounded-lg bg-sky-500 px-3 py-1 text-xs font-semibold text-slate-950 hover:bg-sky-400 disabled:opacity-40"
          >
            {running ? "Running..." : `Backfill Selected (${selected.length})`}
          </button>
        </div>
      </div>

      {statusMsg ? (
        <div className="mt-3 rounded-lg border border-sky-800/60 bg-sky-950/40 px-3 py-1.5 text-xs text-sky-200">
          {statusMsg}
        </div>
      ) : null}

      <div className="mt-3 grid grid-cols-2 gap-2 sm:grid-cols-4 md:grid-cols-6">
        {allKeys.map((pk) => {
          const rec = byKey.get(pk);
          const status = rec?.status ?? "missing";
          const checked = selected.includes(pk);
          const badgeTone =
            status === "materialized"
              ? "border-emerald-700/70 bg-emerald-950/40 text-emerald-300"
              : status === "failed"
                ? "border-rose-700/70 bg-rose-950/40 text-rose-300"
                : "border-slate-700 bg-slate-900 text-slate-300";

          return (
            <label
              key={pk}
              className={`flex cursor-pointer flex-col gap-1 rounded-lg border p-2.5 transition ${badgeTone} ${
                checked ? "ring-2 ring-sky-400" : ""
              }`}
            >
              <div className="flex items-center justify-between gap-2">
                <span className="font-mono text-xs font-semibold">{pk}</span>
                <input
                  type="checkbox"
                  checked={checked}
                  onChange={() => toggleKey(pk)}
                  aria-label={`Select partition ${pk}`}
                  className="h-3.5 w-3.5 accent-sky-400"
                />
              </div>
              <span className="font-mono text-[10px] opacity-85">
                {status}
                {rec?.row_count != null ? ` · ${rec.row_count} rows` : ""}
              </span>
            </label>
          );
        })}
      </div>
    </div>
  );
}
