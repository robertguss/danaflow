import { useState } from "react";
import { jsonHeaders } from "../lib/csrf";

interface OpenInDanaBookButtonProps {
  assetKey?: string;
  metricKey?: string;
  runId?: string;
  label?: string;
}

interface BridgeOpenResponse {
  connected?: boolean;
  notebook_id?: string;
  notebook_url?: string | null;
  danabook_url?: string | null;
  payload?: Record<string, unknown>;
  reason?: string;
}

export default function OpenInDanaBookButton({
  assetKey,
  metricKey,
  runId,
  label = "Open in DanaBook",
}: OpenInDanaBookButtonProps) {
  const [opening, setOpening] = useState(false);
  const [result, setResult] = useState<BridgeOpenResponse | null>(null);
  const [err, setErr] = useState<string | null>(null);
  const [modalOpen, setModalOpen] = useState(false);

  async function handleOpen() {
    setOpening(true);
    setErr(null);
    try {
      const res = await fetch("/api/bridge/open-in-danabook", {
        method: "POST",
        headers: jsonHeaders(),
        body: JSON.stringify({
          asset_key: assetKey || null,
          metric_key: metricKey || null,
          run_id: runId || null,
        }),
      });
      const data = (await res.json()) as BridgeOpenResponse;
      if (!res.ok) {
        setErr(data.reason || "Unable to start DanaBook session");
        return;
      }
      setResult(data);
      if (data.connected && data.notebook_url && typeof window !== "undefined") {
        window.open(data.notebook_url, "_blank", "noopener,noreferrer");
      } else {
        setModalOpen(true);
      }
    } catch (e) {
      setErr(e instanceof Error ? e.message : "Network error");
    } finally {
      setOpening(false);
    }
  }

  return (
    <>
      <button
        type="button"
        disabled={opening}
        onClick={() => void handleOpen()}
        className="rounded-lg border border-indigo-600/60 bg-indigo-950/60 px-3 py-1.5 text-xs font-semibold text-indigo-200 hover:bg-indigo-900/60 disabled:opacity-50"
      >
        {opening ? "Opening DanaBook..." : label}
      </button>

      {err ? (
        <span className="text-xs text-rose-300" role="alert">
          {err}
        </span>
      ) : null}

      {result?.connected && result.notebook_url ? (
        <a
          href={result.notebook_url}
          target="_blank"
          rel="noreferrer"
          className="rounded-lg border border-emerald-700/60 bg-emerald-950/50 px-2.5 py-1 text-xs font-medium text-emerald-200 hover:bg-emerald-900/60"
        >
          Notebook Ready ↗
        </a>
      ) : null}

      {modalOpen && result ? (
        <div
          className="fixed inset-0 z-50 flex items-center justify-center bg-slate-950/80 p-4 backdrop-blur-sm"
          role="dialog"
          aria-modal="true"
          aria-label="DanaBook Session Handoff"
        >
          <div className="max-h-[85vh] w-full max-w-2xl overflow-y-auto rounded-2xl border border-slate-700 bg-[#121a24] p-5 shadow-2xl">
            <div className="flex items-start justify-between gap-4 border-b border-slate-800 pb-3">
              <div>
                <h2 className="text-base font-semibold text-white">DanaBook Workbench Handoff</h2>
                <p className="mt-0.5 text-xs text-slate-400">
                  Set <code className="font-mono text-sky-300">DANABOOK_URL</code> for automatic one-click creation, or import the role-governed payload below directly into DanaBook.
                </p>
              </div>
              <button
                type="button"
                onClick={() => setModalOpen(false)}
                className="rounded-lg border border-slate-700 px-2.5 py-1 text-xs text-slate-300 hover:bg-slate-800"
              >
                Close
              </button>
            </div>
            <pre className="mt-3 overflow-x-auto rounded-xl border border-slate-800 bg-slate-950 p-3 font-mono text-xs text-emerald-200">
              {JSON.stringify(result.payload ?? result, null, 2)}
            </pre>
          </div>
        </div>
      ) : null}
    </>
  );
}
