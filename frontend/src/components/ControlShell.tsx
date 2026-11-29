import { Link, router } from "@inertiajs/react";
import { useState, type ReactNode } from "react";
import type { SharedProps } from "../arvo.gen";
import { useArvoLive } from "../hooks/useArvoLive";
import { jsonHeaders } from "../lib/csrf";
import McpModal from "./McpModal";

interface ControlShellProps {
  shared: SharedProps;
  activeRoute: "graph" | "sources" | "runs" | "schedules" | "metrics" | "contracts" | "copilot" | "governance" | "detail";
  virtualEnv?: string;
  children: ReactNode;
}

export default function ControlShell({
  shared,
  activeRoute,
  virtualEnv,
  children,
}: ControlShellProps) {
  const { connected, lastEventReason } = useArvoLive();
  const [mcpOpen, setMcpOpen] = useState(false);
  const [mobileMenuOpen, setMobileMenuOpen] = useState(false);
  const [reloading, setReloading] = useState(false);
  const [actionMsg, setActionMsg] = useState<string | null>(null);

  const navItems: { id: ControlShellProps["activeRoute"]; label: string; href: string }[] = [
    { id: "graph", label: "Asset Graph", href: "/" },
    { id: "sources", label: "Sources & Drift", href: "/sources" },
    { id: "runs", label: "Runs & Stages", href: "/runs" },
    { id: "schedules", label: "Schedules & Alerts", href: "/schedules" },
    { id: "metrics", label: "Metrics & BI", href: "/metrics" },
    { id: "contracts", label: "Contracts & SLAs", href: "/contracts" },
    { id: "copilot", label: "AI Copilot", href: "/copilot" },
    { id: "governance", label: "Governance & Ledger", href: "/governance" },
  ];

  async function handleReloadManifest() {
    setReloading(true);
    setActionMsg(null);
    try {
      const res = await fetch("/api/reload", {
        method: "POST",
        headers: jsonHeaders(),
        body: "{}",
      });
      if (res.ok) {
        setActionMsg("Manifest reloaded and synced to MoDB");
        router.reload();
      } else {
        setActionMsg(`Reload failed (${res.status})`);
      }
    } catch {
      setActionMsg("Reload request error");
    } finally {
      setReloading(false);
    }
  }

  function handleLogout() {
    router.post("/logout");
  }

  return (
    <div className="min-h-screen bg-[#0b1118] text-slate-100">
      <header className="sticky top-0 z-30 border-b border-slate-800/90 bg-[#0d1520]/95 backdrop-blur-md">
        <div className="mx-auto flex max-w-7xl items-center justify-between gap-3 px-4 py-2.5 sm:px-6">
          <div className="flex min-w-0 items-center gap-3">
            <Link href="/" className="flex shrink-0 items-center gap-2">
              <span className="flex h-8 w-8 items-center justify-center rounded-lg bg-gradient-to-br from-sky-400 to-emerald-400 text-xs font-black text-slate-950 shadow">
                DF
              </span>
              <span className="text-sm font-bold tracking-tight text-white">
                {shared.app_name || "DanaFlow"}
              </span>
            </Link>

            <div className="hidden items-center gap-1.5 sm:flex">
              <span className="rounded-md border border-slate-700/80 bg-slate-900 px-2 py-0.5 font-mono text-[11px] text-slate-300">
                {shared.project_name}
              </span>
              <span className="rounded-md border border-sky-800/60 bg-sky-950/50 px-2 py-0.5 font-mono text-[11px] text-sky-300">
                env:{shared.env_name}
              </span>
              {virtualEnv ? (
                <span className="rounded-md border border-emerald-800/60 bg-emerald-950/50 px-2 py-0.5 font-mono text-[11px] text-emerald-300">
                  venv:{virtualEnv}
                </span>
              ) : null}
            </div>
          </div>

          <nav className="hidden items-center gap-1 md:flex" aria-label="Primary">
            {navItems.map((item) => {
              const active = activeRoute === item.id || (activeRoute === "detail" && item.id === "graph");
              return (
                <Link
                  key={item.href}
                  href={item.href}
                  className={`rounded-lg px-3 py-1.5 text-xs font-medium transition ${
                    active
                      ? "bg-sky-500/15 text-sky-300 ring-1 ring-sky-500/40"
                      : "text-slate-300 hover:bg-slate-800/70 hover:text-white"
                  }`}
                >
                  {item.label}
                </Link>
              );
            })}
          </nav>

          <div className="flex shrink-0 items-center gap-2">
            <span
              className="hidden items-center gap-1.5 rounded-full border border-slate-800 bg-slate-900/90 px-2.5 py-1 text-[11px] text-slate-400 lg:inline-flex"
              title={lastEventReason ? `Last event: ${lastEventReason}` : "SSE /live stream status"}
            >
              <span
                className={`h-2 w-2 rounded-full ${
                  connected ? "bg-emerald-400 shadow-[0_0_8px_#10b981]" : "bg-slate-600"
                }`}
              />
              {connected ? "Live" : "Idle"}
            </span>

            {shared.user ? (
              <span
                className="hidden items-center gap-1 rounded-full border border-indigo-700/60 bg-indigo-950/50 px-2.5 py-1 font-mono text-[11px] text-indigo-200 lg:inline-flex"
                title={`${shared.user.email} (${shared.user.mode})`}
              >
                role:{shared.user.role}
              </span>
            ) : null}

            <button
              type="button"
              onClick={() => void handleReloadManifest()}
              disabled={reloading}
              className="hidden rounded-lg border border-slate-700 bg-slate-900 px-2.5 py-1.5 text-xs font-medium text-slate-200 hover:bg-slate-800 disabled:opacity-50 sm:inline-flex"
            >
              {reloading ? "Reloading..." : "Reload"}
            </button>

            <button
              type="button"
              onClick={() => setMcpOpen(true)}
              className="rounded-lg border border-sky-700/60 bg-sky-950/60 px-2.5 py-1.5 text-xs font-semibold text-sky-300 hover:bg-sky-900/60"
            >
              Connect AI
            </button>

            {shared.auth_required && shared.authenticated ? (
              <button
                type="button"
                onClick={handleLogout}
                className="hidden rounded-lg border border-slate-700 px-2.5 py-1.5 text-xs text-slate-300 hover:bg-slate-800 sm:inline-flex"
              >
                Logout
              </button>
            ) : null}

            <button
              type="button"
              onClick={() => setMobileMenuOpen((v) => !v)}
              aria-label="Toggle navigation menu"
              className="inline-flex rounded-lg border border-slate-700 px-2.5 py-1.5 text-xs font-medium text-slate-200 md:hidden"
            >
              Menu
            </button>
          </div>
        </div>

        {mobileMenuOpen ? (
          <div className="border-t border-slate-800 bg-[#0d1520] px-4 py-3 md:hidden">
            <div className="flex flex-col gap-1">
              {navItems.map((item) => (
                <Link
                  key={item.href}
                  href={item.href}
                  onClick={() => setMobileMenuOpen(false)}
                  className="rounded-lg px-3 py-2 text-sm font-medium text-slate-200 hover:bg-slate-800"
                >
                  {item.label}
                </Link>
              ))}
              <button
                type="button"
                onClick={() => void handleReloadManifest()}
                className="mt-1 rounded-lg border border-slate-700 px-3 py-2 text-left text-xs font-medium text-slate-200"
              >
                Reload Manifest
              </button>
              {shared.auth_required && shared.authenticated ? (
                <button
                  type="button"
                  onClick={handleLogout}
                  className="rounded-lg border border-slate-700 px-3 py-2 text-left text-xs font-medium text-slate-300"
                >
                  Logout
                </button>
              ) : null}
            </div>
          </div>
        ) : null}
      </header>

      <main className="mx-auto max-w-7xl px-4 py-6 sm:px-6">
        {shared.flash.notice ? (
          <div className="mb-4 rounded-xl border border-emerald-700/50 bg-emerald-950/50 px-4 py-2.5 text-xs text-emerald-200">
            {shared.flash.notice}
          </div>
        ) : null}
        {shared.flash.alert ? (
          <div className="mb-4 rounded-xl border border-rose-700/50 bg-rose-950/50 px-4 py-2.5 text-xs text-rose-200">
            {shared.flash.alert}
          </div>
        ) : null}
        {actionMsg ? (
          <div className="mb-4 rounded-xl border border-sky-700/50 bg-sky-950/50 px-4 py-2 text-xs text-sky-200">
            {actionMsg}
          </div>
        ) : null}

        {children}
      </main>

      <McpModal open={mcpOpen} onClose={() => setMcpOpen(false)} mcpUrl={shared.mcp_url} />
    </div>
  );
}
