import { useState } from "react";

interface McpModalProps {
  open: boolean;
  onClose: () => void;
  mcpUrl: string;
}

const MCP_TOOLS = [
  "danaflow_plan",
  "danaflow_doctor",
  "danaflow_materialize",
  "danaflow_stage_run",
  "danaflow_diff_world",
  "danaflow_promote_world",
  "danaflow_rollback_env",
  "danaflow_column_lineage",
  "danaflow_asset_detail",
  "danaflow_list_assets",
  "danaflow_run_status",
  "danaflow_backfill",
  "danaflow_toggle_schedule",
  "danaflow_search",
  "danaflow_verify_ledger",
  "danaflow_run_proof",
  "danaflow_reload",
  "danaflow_list_worlds",
  "danaflow_list_metrics",
  "danaflow_query_metric",
  "danaflow_list_dashboards",
  "danaflow_list_sources",
  "danaflow_sync_source",
  "danaflow_source_quarantine",
  "danaflow_ci_diff",
  "danaflow_list_contracts",
  "danaflow_verify_contracts",
  "danaflow_blast_radius",
  "danaflow_ask_metrics",
  "danaflow_triage_incident",
  "danaflow_recommend_remediation",
  "danaflow_export_parquet",
  "danaflow_inspect_parquet",
  "danaflow_open_in_danabook",
  "danaflow_list_bridge_proposals",
];

const MCP_RESOURCES = [
  "danaflow://manifest",
  "danaflow://dag",
  "danaflow://ledger/status",
  "danaflow://policy",
  "danaflow://metrics",
  "danaflow://sources",
  "danaflow://contracts",
];

export default function McpModal({ open, onClose, mcpUrl }: McpModalProps) {
  const [copied, setCopied] = useState<"http" | "stdio" | null>(null);

  if (!open) {
    return null;
  }

  const resolvedUrl =
    mcpUrl.startsWith("http")
      ? mcpUrl
      : `${typeof window !== "undefined" ? window.location.origin : "http://127.0.0.1:8095"}${mcpUrl}`;

  const httpSnippet = JSON.stringify(
    {
      mcpServers: {
        danaflow: {
          url: resolvedUrl,
        },
      },
    },
    null,
    2,
  );

  const stdioSnippet = JSON.stringify(
    {
      mcpServers: {
        danaflow: {
          command: "danaflow",
          args: ["mcp", "--url", resolvedUrl],
        },
      },
    },
    null,
    2,
  );

  async function copySnippet(kind: "http" | "stdio", text: string) {
    try {
      await navigator.clipboard.writeText(text);
      setCopied(kind);
      setTimeout(() => setCopied(null), 1800);
    } catch {
      // Clipboard may be unavailable in headless environments
    }
  }

  return (
    <div
      className="fixed inset-0 z-50 flex items-center justify-center bg-slate-950/80 p-4 backdrop-blur-sm"
      role="dialog"
      aria-modal="true"
      aria-labelledby="mcp-modal-title"
    >
      <div className="max-h-[90vh] w-full max-w-2xl overflow-y-auto rounded-2xl border border-slate-700/80 bg-[#121a24] p-5 shadow-2xl">
        <div className="flex items-start justify-between gap-4 border-b border-slate-800 pb-3">
          <div>
            <h2 id="mcp-modal-title" className="text-lg font-semibold text-slate-100">
              Connect Coding Agents (MCP 2025-03-26)
            </h2>
            <p className="mt-0.5 text-xs text-slate-400">
              {MCP_TOOLS.length} RBAC-governed tools and {MCP_RESOURCES.length} live resources over Streamable HTTP or stdio bridge. Authenticate remote or agent callers with a scoped <code className="font-mono text-sky-300">df_live_*</code> / <code className="font-mono text-sky-300">df_agent_*</code> Bearer token minted on Governance.
            </p>
          </div>
          <button
            type="button"
            onClick={onClose}
            className="rounded-lg border border-slate-700 px-2.5 py-1 text-xs font-medium text-slate-300 hover:bg-slate-800"
          >
            Close
          </button>
        </div>

        <div className="mt-4 space-y-4">
          <div>
            <div className="flex items-center justify-between">
              <span className="text-xs font-semibold uppercase tracking-wider text-sky-400">
                Streamable HTTP (Antigravity / Cursor / Claude)
              </span>
              <button
                type="button"
                onClick={() => void copySnippet("http", httpSnippet)}
                className="rounded border border-slate-700 px-2 py-0.5 text-xs text-slate-300 hover:bg-slate-800"
              >
                {copied === "http" ? "Copied" : "Copy JSON"}
              </button>
            </div>
            <pre className="mt-1.5 overflow-x-auto rounded-xl border border-slate-800 bg-slate-950/90 p-3 font-mono text-xs text-emerald-300">
              {httpSnippet}
            </pre>
          </div>

          <div>
            <div className="flex items-center justify-between">
              <span className="text-xs font-semibold uppercase tracking-wider text-sky-400">
                Stdio Bridge (Claude Desktop / Codex CLI)
              </span>
              <button
                type="button"
                onClick={() => void copySnippet("stdio", stdioSnippet)}
                className="rounded border border-slate-700 px-2 py-0.5 text-xs text-slate-300 hover:bg-slate-800"
              >
                {copied === "stdio" ? "Copied" : "Copy JSON"}
              </button>
            </div>
            <pre className="mt-1.5 overflow-x-auto rounded-xl border border-slate-800 bg-slate-950/90 p-3 font-mono text-xs text-sky-300">
              {stdioSnippet}
            </pre>
          </div>

          <div>
            <div className="text-xs font-semibold uppercase tracking-wider text-slate-400">
              Registered MCP Tools ({MCP_TOOLS.length})
            </div>
            <div className="mt-2 flex flex-wrap gap-1.5">
              {MCP_TOOLS.map((tool) => (
                <span
                  key={tool}
                  className="rounded-md border border-slate-800 bg-slate-900/80 px-2 py-0.5 font-mono text-[11px] text-slate-300"
                >
                  {tool}
                </span>
              ))}
            </div>
          </div>

          <div>
            <div className="text-xs font-semibold uppercase tracking-wider text-slate-400">
              Read Resources ({MCP_RESOURCES.length})
            </div>
            <div className="mt-2 flex flex-wrap gap-1.5">
              {MCP_RESOURCES.map((uri) => (
                <span
                  key={uri}
                  className="rounded-md border border-sky-900/60 bg-sky-950/40 px-2 py-0.5 font-mono text-[11px] text-sky-300"
                >
                  {uri}
                </span>
              ))}
            </div>
          </div>
        </div>
      </div>
    </div>
  );
}
