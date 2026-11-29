import { router } from "@inertiajs/react";
import { useEffect, useMemo, useState } from "react";
import type {
  SourceCatalogView,
  SourceStateRecord,
  SourcesStudioPageProps,
} from "../arvo.gen";
import ControlShell from "../components/ControlShell";
import { jsonHeaders } from "../lib/csrf";

interface DriftEvent {
  kind: string;
  column: string;
  detail?: string;
}

interface QuarantineRow {
  _df_source_key: string;
  _df_run_id: string;
  _df_ingested_at: string;
  _df_quarantine_reason: string;
  _df_raw_payload: unknown;
}

interface QuarantinePayload {
  source_key: string;
  quarantine_relation: string;
  dialect: string;
  rows: QuarantineRow[];
}

function parseJsonObject(raw: string | undefined | null): Record<string, string> {
  if (!raw) {
    return {};
  }
  try {
    const parsed = JSON.parse(raw);
    if (!parsed || typeof parsed !== "object" || Array.isArray(parsed)) {
      return {};
    }
    const out: Record<string, string> = {};
    for (const [k, v] of Object.entries(parsed)) {
      out[k] = String(v);
    }
    return out;
  } catch {
    return {};
  }
}

function parseDriftEvents(raw: string | undefined | null): DriftEvent[] {
  if (!raw) {
    return [];
  }
  try {
    const parsed = JSON.parse(raw);
    return Array.isArray(parsed) ? (parsed as DriftEvent[]) : [];
  } catch {
    return [];
  }
}

function driftBadgeClasses(policy: string): string {
  switch (policy) {
    case "strict":
      return "border-rose-700/70 bg-rose-950/60 text-rose-300";
    case "quarantine":
      return "border-amber-700/70 bg-amber-950/60 text-amber-300";
    default:
      return "border-sky-700/70 bg-sky-950/60 text-sky-300";
  }
}

function statusBadgeClasses(status: string): string {
  if (status === "succeeded") {
    return "border-emerald-700/70 bg-emerald-950/60 text-emerald-300";
  }
  if (status === "failed") {
    return "border-rose-700/70 bg-rose-950/60 text-rose-300";
  }
  return "border-slate-700 bg-slate-900 text-slate-400";
}

function formatRawPayload(raw: unknown): string {
  if (typeof raw === "string") {
    try {
      return JSON.stringify(JSON.parse(raw));
    } catch {
      return raw;
    }
  }
  try {
    return JSON.stringify(raw ?? {});
  } catch {
    return String(raw ?? "");
  }
}

export default function SourcesStudio(props: SourcesStudioPageProps) {
  const [sources, setSources] = useState<SourceCatalogView[]>(props.sources);
  const [search, setSearch] = useState("");
  const [busyKey, setBusyKey] = useState<string | null>(null);
  const [errorMsg, setErrorMsg] = useState<string | null>(null);
  const [statusNote, setStatusNote] = useState<string | null>(null);
  const [quarantine, setQuarantine] = useState<QuarantinePayload | null>(null);
  const [loadingQuarantine, setLoadingQuarantine] = useState<string | null>(null);

  useEffect(() => {
    setSources(props.sources);
  }, [props.sources]);

  const filteredSources = useMemo(() => {
    const q = search.trim().toLowerCase();
    if (!q) {
      return sources;
    }
    return sources.filter(
      (s) =>
        s.key.toLowerCase().includes(q) ||
        s.connector.toLowerCase().includes(q) ||
        s.target_table.toLowerCase().includes(q),
    );
  }, [sources, search]);

  const totals = useMemo(() => {
    let loaded = 0;
    let quarantined = 0;
    let driftActive = 0;
    for (const s of sources) {
      loaded += s.state?.last_rows_loaded ?? 0;
      quarantined += s.state?.total_quarantine_rows ?? 0;
      const evs = parseDriftEvents(s.state?.last_drift_events_json);
      if (evs.length > 0 || s.state?.last_sync_status === "failed") {
        driftActive += 1;
      }
    }
    return { loaded, quarantined, driftActive };
  }, [sources]);

  function updateSourceState(key: string, nextState: SourceStateRecord | null) {
    if (!nextState) {
      return;
    }
    setSources((prev) =>
      prev.map((s) => (s.key === key ? { ...s, state: nextState } : s)),
    );
  }

  async function inspectQuarantine(key: string) {
    setLoadingQuarantine(key);
    setErrorMsg(null);
    try {
      const res = await fetch(
        `/api/sources/${encodeURIComponent(key)}/quarantine?limit=50`,
      );
      const payload = (await res.json()) as QuarantinePayload & {
        error?: string;
        reason?: string;
      };
      if (!res.ok) {
        setErrorMsg(payload.error || payload.reason || `Quarantine lookup failed (${res.status})`);
        return;
      }
      setQuarantine(payload);
    } catch (err) {
      setErrorMsg(err instanceof Error ? err.message : "Failed inspecting quarantine");
    } finally {
      setLoadingQuarantine(null);
    }
  }

  async function syncSource(key: string, fullRefresh: boolean) {
    setBusyKey(key);
    setErrorMsg(null);
    setStatusNote(null);
    try {
      const res = await fetch(`/api/sources/${encodeURIComponent(key)}/sync`, {
        method: "POST",
        headers: jsonHeaders(),
        body: JSON.stringify({ full_refresh: fullRefresh }),
      });
      const payload = (await res.json()) as {
        ok?: boolean;
        rows_loaded?: number;
        quarantine_rows?: number;
        relation?: string;
        state?: SourceStateRecord | null;
        error?: string;
        reason?: string;
      };
      if (!res.ok) {
        setErrorMsg(payload.error || payload.reason || `Sync failed (${res.status})`);
        try {
          router.reload({ only: ["sources"] });
        } catch {
          // Standalone test render
        }
        return;
      }
      updateSourceState(key, payload.state ?? null);
      setStatusNote(
        `Synced ${key} -> ${payload.relation ?? key}: ${payload.rows_loaded ?? 0} loaded, ${payload.quarantine_rows ?? 0} quarantined`,
      );
      if (quarantine?.source_key === key) {
        void inspectQuarantine(key);
      }
      try {
        router.reload({ only: ["sources"] });
      } catch {
        // Standalone test render
      }
    } catch (err) {
      setErrorMsg(err instanceof Error ? err.message : "Failed syncing source");
    } finally {
      setBusyKey(null);
    }
  }

  async function resetWatermark(key: string) {
    setBusyKey(key);
    setErrorMsg(null);
    setStatusNote(null);
    try {
      const res = await fetch(
        `/api/sources/${encodeURIComponent(key)}/reset-watermark`,
        {
          method: "POST",
          headers: jsonHeaders(),
          body: JSON.stringify({}),
        },
      );
      const payload = (await res.json()) as {
        state?: SourceStateRecord | null;
        error?: string;
        reason?: string;
      };
      if (!res.ok) {
        setErrorMsg(payload.error || payload.reason || `Watermark reset failed (${res.status})`);
        return;
      }
      updateSourceState(key, payload.state ?? null);
      setStatusNote(`Incremental watermark cleared for ${key}.`);
      try {
        router.reload({ only: ["sources"] });
      } catch {
        // Standalone test render
      }
    } catch (err) {
      setErrorMsg(err instanceof Error ? err.message : "Failed resetting watermark");
    } finally {
      setBusyKey(null);
    }
  }

  return (
    <ControlShell shared={props} activeRoute="sources" virtualEnv={props.active_env}>
      <div className="space-y-5">
        <div className="flex flex-wrap items-center justify-between gap-3">
          <div>
            <h1 className="text-xl font-bold text-white">Declarative Ingestion &amp; Schema Drift Studio</h1>
            <p className="text-xs text-slate-400">
              Zero-vendor EL connectors (<code className="text-sky-300">[source.*]</code>) with incremental MoDB watermarks and{" "}
              <code className="text-sky-300">strict | evolve | quarantine</code> drift enforcement.
            </p>
          </div>
          <input
            type="search"
            aria-label="Filter sources"
            value={search}
            onChange={(e) => setSearch(e.target.value)}
            placeholder="Filter sources..."
            className="w-56 rounded-lg border border-slate-700 bg-[#0e151e] px-2.5 py-1.5 text-xs text-slate-100 placeholder:text-slate-500 focus:border-sky-500 focus:outline-none"
          />
        </div>

        {/* Summary KPI Strip */}
        <div className="grid gap-3 sm:grid-cols-2 lg:grid-cols-4">
          <div className="rounded-2xl border border-slate-800 bg-[#121a24] p-4">
            <div className="text-[11px] uppercase tracking-wider text-slate-400">Configured Sources</div>
            <div className="mt-1 font-mono text-2xl font-bold text-white tabular-nums">{sources.length}</div>
          </div>
          <div className="rounded-2xl border border-slate-800 bg-[#121a24] p-4">
            <div className="text-[11px] uppercase tracking-wider text-slate-400">Loaded Rows (Latest)</div>
            <div className="mt-1 font-mono text-2xl font-bold text-emerald-300 tabular-nums">
              {totals.loaded.toLocaleString()}
            </div>
          </div>
          <div className="rounded-2xl border border-slate-800 bg-[#121a24] p-4">
            <div className="text-[11px] uppercase tracking-wider text-slate-400">Quarantined Rows (Total)</div>
            <div className="mt-1 font-mono text-2xl font-bold text-amber-300 tabular-nums">
              {totals.quarantined.toLocaleString()}
            </div>
          </div>
          <div className="rounded-2xl border border-slate-800 bg-[#121a24] p-4">
            <div className="text-[11px] uppercase tracking-wider text-slate-400">Drift Signals</div>
            <div className="mt-1 font-mono text-2xl font-bold text-sky-300 tabular-nums">
              {totals.driftActive}
            </div>
          </div>
        </div>

        {statusNote ? (
          <div role="status" className="rounded-xl border border-emerald-700/70 bg-emerald-950/50 p-3 text-xs text-emerald-200">
            {statusNote}
          </div>
        ) : null}

        {errorMsg ? (
          <div role="alert" className="rounded-xl border border-rose-700/70 bg-rose-950/50 p-3 text-xs text-rose-200">
            {errorMsg}
          </div>
        ) : null}

        {filteredSources.length === 0 ? (
          <div className="rounded-2xl border border-slate-800 bg-[#121a24] p-6 text-sm text-slate-300">
            <div className="font-semibold text-white">No declarative sources configured</div>
            <p className="mt-1 text-xs text-slate-400">
              Add a <code className="text-sky-300">[source.*]</code> section (<code className="text-sky-300">rest</code>,{" "}
              <code className="text-sky-300">file</code>, or <code className="text-sky-300">sql</code>) to{" "}
              <code className="text-sky-300">danaflow.toml</code> to ingest tables directly into your warehouse.
            </p>
          </div>
        ) : (
          <div className="grid gap-4 lg:grid-cols-2">
            {filteredSources.map((src) => {
              const st = src.state;
              const schemaObj = {
                ...parseJsonObject(src.declared_schema_json),
                ...parseJsonObject(st?.schema_json),
              };
              const schemaEntries = Object.entries(schemaObj);
              const driftEvents = parseDriftEvents(st?.last_drift_events_json);
              const busy = busyKey === src.key;

              return (
                <article
                  key={src.key}
                  className="rounded-2xl border border-slate-800 bg-[#121a24] p-4 space-y-3"
                >
                  <div className="flex flex-wrap items-start justify-between gap-2">
                    <div>
                      <div className="flex items-center gap-2">
                        <h2 className="font-mono text-sm font-bold text-white">{src.key}</h2>
                        <span className="rounded border border-slate-700 bg-slate-900 px-1.5 py-0.5 font-mono text-[10px] uppercase text-sky-300">
                          {src.connector}
                        </span>
                        <span
                          className={`rounded border px-1.5 py-0.5 font-mono text-[10px] uppercase ${driftBadgeClasses(
                            src.drift_policy,
                          )}`}
                        >
                          {src.drift_policy}
                        </span>
                      </div>
                      {src.description ? (
                        <p className="mt-1 text-xs text-slate-400">{src.description}</p>
                      ) : null}
                    </div>
                    <span
                      className={`rounded-md border px-2 py-0.5 font-mono text-[11px] ${statusBadgeClasses(
                        st?.last_sync_status ?? "never",
                      )}`}
                    >
                      {st?.last_sync_status ?? "never"}
                    </span>
                  </div>

                  <div className="grid gap-2 rounded-xl border border-slate-800/80 bg-[#0e151e] p-3 text-xs sm:grid-cols-2">
                    <div>
                      <div className="text-[10px] uppercase text-slate-500">Target Relation</div>
                      <div className="font-mono text-slate-200">{st?.target_relation ?? src.target_table}</div>
                    </div>
                    <div>
                      <div className="text-[10px] uppercase text-slate-500">Quarantine Relation</div>
                      <div className="font-mono text-amber-300">
                        {st?.quarantine_relation ?? src.quarantine_table}
                      </div>
                    </div>
                    <div>
                      <div className="text-[10px] uppercase text-slate-500">Write Mode / Format</div>
                      <div className="font-mono text-slate-300">
                        {src.write_mode} &middot; {src.format}
                        {src.primary_key ? ` (pk: ${src.primary_key})` : ""}
                      </div>
                    </div>
                    <div>
                      <div className="text-[10px] uppercase text-slate-500">Incremental Watermark</div>
                      <div className="font-mono text-slate-200">
                        {src.cursor_field ? `${src.cursor_field} = ${st?.watermark ?? "none"}` : "full snapshot"}
                      </div>
                    </div>
                  </div>

                  <div className="flex flex-wrap items-center gap-3 text-xs text-slate-400">
                    <span>
                      Loaded:{" "}
                      <strong className="font-mono text-emerald-300">
                        {st?.last_rows_loaded ?? 0}
                      </strong>
                    </span>
                    <span>
                      Last Quarantined:{" "}
                      <strong className="font-mono text-amber-300">
                        {st?.last_quarantine_rows ?? 0}
                      </strong>
                    </span>
                    <span>
                      Cumulative Quarantined:{" "}
                      <strong className="font-mono text-amber-300">
                        {st?.total_quarantine_rows ?? 0}
                      </strong>
                    </span>
                    {st?.last_synced_at ? (
                      <span className="font-mono text-[11px] text-slate-500">
                        at {st.last_synced_at}
                      </span>
                    ) : null}
                  </div>

                  {st?.last_error ? (
                    <div className="rounded-lg border border-rose-800/70 bg-rose-950/40 px-2.5 py-2 font-mono text-[11px] text-rose-200">
                      {st.last_error}
                    </div>
                  ) : null}

                  {schemaEntries.length > 0 ? (
                    <div className="flex flex-wrap gap-1.5">
                      {schemaEntries.map(([col, ty]) => (
                        <span
                          key={col}
                          className="rounded border border-slate-800 bg-slate-950/70 px-2 py-0.5 font-mono text-[10px] text-slate-300"
                        >
                          {col}: <span className="text-sky-300">{ty}</span>
                        </span>
                      ))}
                    </div>
                  ) : null}

                  {driftEvents.length > 0 ? (
                    <div className="rounded-xl border border-amber-700/50 bg-amber-950/30 p-2.5 text-xs">
                      <div className="font-semibold text-amber-200">Recent Schema Drift Events</div>
                      <ul className="mt-1 space-y-1 font-mono text-[11px] text-amber-100">
                        {driftEvents.map((ev, i) => (
                          <li key={`${ev.kind}-${ev.column}-${i}`}>
                            [{ev.kind}] {ev.column}
                            {ev.detail ? ` — ${ev.detail}` : ""}
                          </li>
                        ))}
                      </ul>
                    </div>
                  ) : null}

                  <div className="flex flex-wrap items-center gap-2 border-t border-slate-800 pt-3">
                    <button
                      type="button"
                      disabled={busy}
                      onClick={() => void syncSource(src.key, false)}
                      className="rounded-xl bg-sky-600 px-3 py-1.5 text-xs font-semibold text-white hover:bg-sky-500 disabled:opacity-50"
                    >
                      {busy ? "Syncing..." : "Sync Now"}
                    </button>
                    <button
                      type="button"
                      disabled={busy}
                      onClick={() => void syncSource(src.key, true)}
                      className="rounded-xl border border-slate-700 bg-slate-900 px-3 py-1.5 text-xs font-medium text-slate-200 hover:bg-slate-800 disabled:opacity-50"
                    >
                      Full Refresh
                    </button>
                    {(src.cursor_field || st?.watermark) ? (
                      <button
                        type="button"
                        disabled={busy}
                        onClick={() => void resetWatermark(src.key)}
                        className="rounded-xl border border-slate-700 px-3 py-1.5 text-xs text-slate-300 hover:bg-slate-800 disabled:opacity-50"
                      >
                        Reset Watermark
                      </button>
                    ) : null}
                    <button
                      type="button"
                      disabled={loadingQuarantine === src.key}
                      onClick={() => void inspectQuarantine(src.key)}
                      className="rounded-xl border border-amber-700/70 bg-amber-950/40 px-3 py-1.5 text-xs font-medium text-amber-200 hover:bg-amber-900/50 disabled:opacity-50"
                    >
                      {loadingQuarantine === src.key ? "Loading..." : "Inspect Quarantine"}
                    </button>
                  </div>
                </article>
              );
            })}
          </div>
        )}

        {/* Quarantine Inspector Drawer / Table */}
        {quarantine ? (
          <section
            data-testid="quarantine-inspector"
            className="rounded-2xl border border-amber-700/50 bg-[#121a24] p-4 space-y-3"
          >
            <div className="flex flex-wrap items-center justify-between gap-2">
              <div>
                <h2 className="text-sm font-semibold text-white">
                  Quarantine Inspector &mdash;{" "}
                  <span className="font-mono text-amber-300">{quarantine.source_key}</span>
                </h2>
                <div className="text-[11px] text-slate-400">
                  Relation: <span className="font-mono text-slate-200">{quarantine.quarantine_relation}</span> ({quarantine.dialect}) &middot;{" "}
                  {quarantine.rows.length} record(s)
                </div>
              </div>
              <button
                type="button"
                onClick={() => setQuarantine(null)}
                className="rounded-lg border border-slate-700 px-2.5 py-1 text-xs text-slate-300 hover:bg-slate-800"
              >
                Close Inspector
              </button>
            </div>

            {quarantine.rows.length === 0 ? (
              <div className="rounded-xl border border-dashed border-slate-700 bg-[#0e151e] p-4 text-xs text-slate-400">
                No quarantined records recorded for {quarantine.source_key}.
              </div>
            ) : (
              <div className="overflow-x-auto rounded-xl border border-slate-800">
                <table className="min-w-full divide-y divide-slate-800 text-left text-xs">
                  <thead className="bg-slate-950/80 text-[11px] uppercase tracking-wider text-slate-400">
                    <tr>
                      <th className="px-3 py-2 font-mono">Reason</th>
                      <th className="px-3 py-2 font-mono">Run ID</th>
                      <th className="px-3 py-2 font-mono">Ingested At</th>
                      <th className="px-3 py-2 font-mono">Raw Payload</th>
                    </tr>
                  </thead>
                  <tbody className="divide-y divide-slate-800/80 bg-[#0e151e] text-slate-200">
                    {quarantine.rows.map((r, i) => (
                      <tr key={`${r._df_run_id}-${i}`} className="align-top hover:bg-slate-900/50">
                        <td className="px-3 py-2 font-mono text-amber-300">{r._df_quarantine_reason}</td>
                        <td className="px-3 py-2 font-mono text-slate-400">{r._df_run_id}</td>
                        <td className="px-3 py-2 font-mono text-slate-400">{r._df_ingested_at}</td>
                        <td className="px-3 py-2 font-mono text-[11px] text-slate-200 break-all">
                          {formatRawPayload(r._df_raw_payload)}
                        </td>
                      </tr>
                    ))}
                  </tbody>
                </table>
              </div>
            )}
          </section>
        ) : null}
      </div>
    </ControlShell>
  );
}
