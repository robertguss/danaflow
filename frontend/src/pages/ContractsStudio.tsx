import { Link, router } from "@inertiajs/react";
import { useState } from "react";
import type {
  BlastRadiusSummary,
  ContractCatalogView,
  ContractsStudioPageProps,
} from "../arvo.gen";
import ControlShell from "../components/ControlShell";
import { jsonHeaders } from "../lib/csrf";

interface ContractViolation {
  rule: string;
  target: string;
  severity: string;
  failed_rows: number;
  message: string;
}

interface ContractEvalResult {
  contract_key: string;
  asset_key: string;
  status: string;
  freshness_ok: boolean;
  age_seconds: number | null;
  freshness_sla_sec: number | null;
  row_count: number | null;
  checks_passed: number;
  checks_failed: number;
  violations: ContractViolation[];
  blast_radius: BlastRadiusSummary;
  last_verified_at: string;
  last_run_id: string | null;
}

interface VerifyResponsePayload {
  project_name: string;
  virtual_env: string;
  total: number;
  passed: number;
  warned: number;
  stale: number;
  breached: number;
  exit_code: number;
  contracts: ContractEvalResult[];
  ledger_verified: boolean;
  ledger_tip_hash: string;
  ledger_entries: number;
}

function parseJsonSafe<T>(raw: string | undefined | null, fallback: T): T {
  if (!raw) return fallback;
  try {
    return JSON.parse(raw) as T;
  } catch {
    return fallback;
  }
}

function formatDuration(sec: number | null): string {
  if (sec === null || Number.isNaN(sec)) return "—";
  if (sec < 60) return `${sec}s`;
  if (sec < 3600) return `${Math.floor(sec / 60)}m`;
  return `${(sec / 3600).toFixed(1)}h`;
}

function statusBadgeStyle(status: string): string {
  if (status === "pass") return "border-emerald-700/70 bg-emerald-950/70 text-emerald-300";
  if (status === "breached") return "border-rose-700/70 bg-rose-950/70 text-rose-200";
  if (status === "stale") return "border-amber-700/70 bg-amber-950/70 text-amber-200";
  if (status === "warn") return "border-amber-700/60 bg-amber-950/50 text-amber-300";
  return "border-slate-700 bg-slate-900 text-slate-300";
}

export default function ContractsStudio(props: ContractsStudioPageProps) {
  const [liveResults, setLiveResults] = useState<Record<string, ContractEvalResult>>({});
  const [verifyingKey, setVerifyingKey] = useState<string | null>(null);
  const [odcsYaml, setOdcsYaml] = useState<string | null>(null);
  const [loadingOdcs, setLoadingOdcs] = useState(false);
  const [banner, setBanner] = useState<string | null>(null);
  const [error, setError] = useState<string | null>(null);
  const [rollingBack, setRollingBack] = useState(false);

  const priorSnapshot = props.virtual_envs.find((v) => !v.active) ?? null;

  function effectiveContractView(c: ContractCatalogView) {
    const live = liveResults[c.key];
    if (live) {
      return {
        status: live.status,
        freshnessOk: live.freshness_ok,
        ageSec: live.age_seconds,
        rowCount: live.row_count,
        passed: live.checks_passed,
        failed: live.checks_failed,
        violations: live.violations,
        blast: live.blast_radius,
        lastVerified: live.last_verified_at,
      };
    }
    const st = c.state;
    const violations = parseJsonSafe<ContractViolation[]>(st?.violations_json, []);
    const storedBlast = parseJsonSafe<BlastRadiusSummary | null>(st?.blast_radius_json, null);
    return {
      status: st?.status ?? "unverified",
      freshnessOk: st?.freshness_ok ?? true,
      ageSec: st?.age_seconds ?? null,
      rowCount: st?.row_count ?? null,
      passed: st?.checks_passed ?? 0,
      failed: st?.checks_failed ?? 0,
      violations,
      blast: storedBlast ?? c.blast_radius,
      lastVerified: st?.last_verified_at ?? null,
    };
  }

  async function verifyContracts(contractKey?: string) {
    const label = contractKey ?? "__all__";
    setVerifyingKey(label);
    setError(null);
    setBanner(null);
    try {
      const res = await fetch("/api/contracts/verify", {
        method: "POST",
        headers: jsonHeaders(),
        body: JSON.stringify(contractKey ? { contract_key: contractKey } : {}),
      });
      const data = (await res.json()) as Partial<VerifyResponsePayload> & {
        error?: string;
        reason?: string;
        message?: string;
      };
      if (!res.ok) {
        setError(data.reason || data.error || data.message || `Verify failed (${res.status})`);
        return;
      }
      const next: Record<string, ContractEvalResult> = { ...liveResults };
      for (const item of data.contracts ?? []) {
        next[item.contract_key] = item;
      }
      setLiveResults(next);
      setBanner(
        `Verified ${data.total ?? 0} contract(s) on ${data.virtual_env ?? props.active_env}: ${data.passed ?? 0} pass, ${data.breached ?? 0} breached, ${data.stale ?? 0} stale`,
      );
    } catch (err) {
      setError(err instanceof Error ? err.message : "Failed verifying data contracts");
    } finally {
      setVerifyingKey(null);
    }
  }

  async function handleExportOdcs() {
    if (odcsYaml !== null) {
      setOdcsYaml(null);
      return;
    }
    setLoadingOdcs(true);
    setError(null);
    try {
      const res = await fetch("/api/contracts?format=odcs");
      if (!res.ok) {
        setError(`ODCS export failed (${res.status})`);
        return;
      }
      const yaml = await res.text();
      setOdcsYaml(yaml);
    } catch (err) {
      setError(err instanceof Error ? err.message : "Failed exporting ODCS YAML");
    } finally {
      setLoadingOdcs(false);
    }
  }

  async function handleRollback() {
    if (!priorSnapshot) return;
    setRollingBack(true);
    setError(null);
    try {
      const res = await fetch("/api/virtual-envs/rollback", {
        method: "POST",
        headers: jsonHeaders(),
        body: JSON.stringify({ env_name: priorSnapshot.env_name, version: priorSnapshot.version }),
      });
      if (res.ok) {
        setBanner(`Rolled back ${priorSnapshot.env_name} to v${priorSnapshot.version}`);
        router.reload();
      } else {
        setError(`Rollback failed (${res.status})`);
      }
    } catch (err) {
      setError(err instanceof Error ? err.message : "Rollback error");
    } finally {
      setRollingBack(false);
    }
  }

  const statuses = props.contracts.map((c) => effectiveContractView(c).status);
  const passingCount = statuses.filter((s) => s === "pass").length;
  const incidentCount = statuses.filter((s) => s === "breached" || s === "stale").length;

  return (
    <ControlShell shared={props} activeRoute="contracts" virtualEnv={props.active_env}>
      <div className="space-y-5">
        <div className="flex flex-wrap items-center justify-between gap-3">
          <div>
            <h1 className="text-xl font-bold text-white">
              Data Contracts, Freshness SLAs &amp; Blast-Radius Center
            </h1>
            <p className="text-xs text-slate-400">
              Enforce declarative schema, uniqueness, range &amp; freshness SLAs with downstream metric/dashboard
              impact analysis and ODCS v3 export.
            </p>
          </div>
          <div className="flex flex-wrap items-center gap-2">
            <button
              type="button"
              disabled={loadingOdcs}
              onClick={() => void handleExportOdcs()}
              className="rounded-lg border border-slate-700 bg-slate-900 px-3 py-1.5 text-xs font-medium text-slate-200 hover:bg-slate-800 disabled:opacity-50"
            >
              {loadingOdcs ? "Exporting ODCS..." : odcsYaml !== null ? "Hide ODCS YAML" : "Export ODCS v3 YAML"}
            </button>
            <button
              type="button"
              disabled={verifyingKey !== null}
              onClick={() => void verifyContracts()}
              className="rounded-lg bg-sky-500 px-3 py-1.5 text-xs font-semibold text-slate-950 hover:bg-sky-400 disabled:opacity-50"
            >
              {verifyingKey === "__all__" ? "Verifying Contracts..." : "Verify All Contracts"}
            </button>
          </div>
        </div>

        <div className="grid gap-3 sm:grid-cols-4">
          <div className="rounded-2xl border border-slate-800 bg-[#121a24] p-3.5">
            <div className="text-[11px] uppercase tracking-wide text-slate-400">Declared Contracts</div>
            <div className="mt-1 font-mono text-2xl font-bold text-white">{props.contracts.length}</div>
          </div>
          <div className="rounded-2xl border border-slate-800 bg-[#121a24] p-3.5">
            <div className="text-[11px] uppercase tracking-wide text-slate-400">Passing</div>
            <div className="mt-1 font-mono text-2xl font-bold text-emerald-300">{passingCount}</div>
          </div>
          <div className="rounded-2xl border border-slate-800 bg-[#121a24] p-3.5">
            <div className="text-[11px] uppercase tracking-wide text-slate-400">Breached / Stale</div>
            <div
              className={`mt-1 font-mono text-2xl font-bold ${
                incidentCount > 0 ? "text-rose-300" : "text-slate-300"
              }`}
            >
              {incidentCount}
            </div>
          </div>
          <div className="rounded-2xl border border-slate-800 bg-[#121a24] p-3.5">
            <div className="text-[11px] uppercase tracking-wide text-slate-400">Ledger &amp; Virtual Env</div>
            <div className="mt-1 flex items-center gap-2 font-mono text-sm font-semibold text-sky-300">
              <span>{props.active_env}</span>
              <span
                className={`rounded px-1.5 py-0.5 text-[10px] ${
                  props.ledger_verified ? "bg-emerald-950 text-emerald-300" : "bg-slate-800 text-slate-400"
                }`}
              >
                {props.ledger_verified ? "VERIFIED" : "UNINIT"}
              </span>
            </div>
            <div className="mt-0.5 font-mono text-[10px] text-slate-500">
              {props.ledger_tip_hash ? `${props.ledger_tip_hash.slice(0, 14)}…` : "—"} · {props.ledger_entries} entries
            </div>
          </div>
        </div>

        {banner ? (
          <div className="rounded-xl border border-emerald-700/60 bg-emerald-950/40 px-4 py-2 text-xs text-emerald-200">
            {banner}
          </div>
        ) : null}

        {error ? (
          <div className="rounded-xl border border-rose-700/70 bg-rose-950/40 px-4 py-2 text-xs text-rose-200">
            {error}
          </div>
        ) : null}

        {odcsYaml !== null ? (
          <section className="rounded-2xl border border-slate-800 bg-[#121a24] p-4">
            <div className="flex items-center justify-between border-b border-slate-800 pb-2">
              <h2 className="text-xs font-semibold uppercase tracking-wide text-slate-300">
                Open Data Contract Standard (ODCS v3.0.0 YAML)
              </h2>
              <button
                type="button"
                onClick={() => void navigator.clipboard?.writeText(odcsYaml)}
                className="rounded border border-slate-700 px-2 py-1 text-[11px] text-slate-300 hover:bg-slate-800"
              >
                Copy YAML
              </button>
            </div>
            <pre
              data-testid="odcs-yaml-preview"
              className="mt-3 max-h-72 overflow-auto rounded-xl bg-slate-950 p-3 font-mono text-[11px] text-emerald-300"
            >
              {odcsYaml}
            </pre>
          </section>
        ) : null}

        {props.contracts.length === 0 ? (
          <div className="rounded-2xl border border-slate-800 bg-[#121a24] p-6 text-center text-xs text-slate-400">
            No <code>[contract.*]</code> blocks declared in <code>danaflow.toml</code>.
          </div>
        ) : (
          <div className="space-y-4">
            {props.contracts.map((c) => {
              const view = effectiveContractView(c);
              const accepted = parseJsonSafe<Record<string, string[]>>(c.accepted_values_json, {});
              const ranges = parseJsonSafe<Record<string, string>>(c.ranges_json, {});
              const schemaMap = parseJsonSafe<Record<string, string>>(c.schema_json, {});
              const isIncident = view.status === "breached" || view.status === "stale";

              return (
                <article
                  key={c.key}
                  className="rounded-2xl border border-slate-800 bg-[#121a24] p-4"
                  data-testid={`contract-card-${c.key}`}
                >
                  <div className="flex flex-wrap items-start justify-between gap-3 border-b border-slate-800 pb-3">
                    <div>
                      <div className="flex flex-wrap items-center gap-2">
                        <h2 className="font-mono text-sm font-bold text-white">{c.key}</h2>
                        <span
                          className={`rounded-md border px-2 py-0.5 font-mono text-[11px] font-semibold uppercase ${statusBadgeStyle(view.status)}`}
                        >
                          {view.status}
                        </span>
                        <span className="rounded bg-slate-800 px-1.5 py-0.5 font-mono text-[10px] text-slate-300">
                          severity:{c.severity}
                        </span>
                        {c.tags.map((t) => (
                          <span
                            key={t}
                            className="rounded bg-sky-950/60 px-1.5 py-0.5 font-mono text-[10px] text-sky-300"
                          >
                            {t}
                          </span>
                        ))}
                      </div>
                      <div className="mt-1 text-xs text-slate-400">
                        Asset:{" "}
                        <Link
                          href={`/assets/${encodeURIComponent(c.asset)}`}
                          className="font-mono text-sky-300 hover:underline"
                        >
                          {c.asset}
                        </Link>
                        {c.owner ? ` · Owner: ${c.owner}` : ""}
                        {c.consumers.length > 0 ? ` · Consumers: ${c.consumers.join(", ")}` : ""}
                      </div>
                      {c.description ? <p className="mt-1 text-xs text-slate-300">{c.description}</p> : null}
                    </div>

                    <div className="flex flex-wrap items-center gap-2">
                      {isIncident && priorSnapshot ? (
                        <button
                          type="button"
                          disabled={rollingBack}
                          onClick={() => void handleRollback()}
                          className="rounded-lg border border-amber-600/70 bg-amber-950/60 px-2.5 py-1 text-xs font-semibold text-amber-200 hover:bg-amber-900/60 disabled:opacity-50"
                        >
                          Rollback to v{priorSnapshot.version}
                        </button>
                      ) : null}
                      <button
                        type="button"
                        disabled={verifyingKey !== null}
                        onClick={() => void verifyContracts(c.key)}
                        className="rounded-lg border border-sky-700/70 bg-sky-950/60 px-2.5 py-1 text-xs font-medium text-sky-200 hover:bg-sky-900/60 disabled:opacity-50"
                      >
                        {verifyingKey === c.key ? "Verifying..." : "Verify Now"}
                      </button>
                    </div>
                  </div>

                  <div className="mt-3 grid gap-3 sm:grid-cols-4 text-xs">
                    <div className="rounded-xl border border-slate-800 bg-[#0e151e] p-2.5">
                      <div className="text-[10px] uppercase text-slate-500">Freshness SLA</div>
                      <div className="mt-0.5 font-mono text-slate-200">
                        {c.freshness_sla ?? "none"}{" "}
                        {view.ageSec !== null ? `(age ${formatDuration(view.ageSec)})` : ""}
                      </div>
                    </div>
                    <div className="rounded-xl border border-slate-800 bg-[#0e151e] p-2.5">
                      <div className="text-[10px] uppercase text-slate-500">Row Count</div>
                      <div className="mt-0.5 font-mono text-slate-200">
                        {view.rowCount !== null ? view.rowCount : "—"}
                        {c.min_rows !== null ? ` (min ${c.min_rows})` : ""}
                      </div>
                    </div>
                    <div className="rounded-xl border border-slate-800 bg-[#0e151e] p-2.5">
                      <div className="text-[10px] uppercase text-slate-500">Checks Result</div>
                      <div className="mt-0.5 font-mono text-slate-200">
                        <span className="text-emerald-300">{view.passed} pass</span> ·{" "}
                        <span className={view.failed > 0 ? "text-rose-300" : "text-slate-400"}>
                          {view.failed} fail
                        </span>
                      </div>
                    </div>
                    <div className="rounded-xl border border-slate-800 bg-[#0e151e] p-2.5">
                      <div className="text-[10px] uppercase text-slate-500">Last Verified</div>
                      <div className="mt-0.5 truncate font-mono text-[11px] text-slate-300">
                        {view.lastVerified ?? "Not yet verified"}
                      </div>
                    </div>
                  </div>

                  <div className="mt-3 flex flex-wrap gap-1.5 font-mono text-[11px]">
                    {c.not_null.map((col) => (
                      <span key={`nn-${col}`} className="rounded bg-slate-800 px-2 py-0.5 text-slate-300">
                        not_null:{col}
                      </span>
                    ))}
                    {c.unique_keys.map((cols) => (
                      <span
                        key={`uniq-${cols.join(",")}`}
                        className="rounded bg-slate-800 px-2 py-0.5 text-slate-300"
                      >
                        unique:({cols.join(",")})
                      </span>
                    ))}
                    {Object.entries(ranges).map(([col, spec]) => (
                      <span key={`rng-${col}`} className="rounded bg-slate-800 px-2 py-0.5 text-slate-300">
                        range:{col}={spec}
                      </span>
                    ))}
                    {Object.entries(accepted).map(([col, vals]) => (
                      <span key={`acc-${col}`} className="rounded bg-slate-800 px-2 py-0.5 text-slate-300">
                        enum:{col}[{vals.join("|")}]
                      </span>
                    ))}
                    {Object.entries(schemaMap).map(([col, ty]) => (
                      <span key={`sch-${col}`} className="rounded bg-slate-800 px-2 py-0.5 text-slate-300">
                        {col}:{ty}
                      </span>
                    ))}
                  </div>

                  {view.violations.length > 0 ? (
                    <div
                      className="mt-3 rounded-xl border border-rose-700/70 bg-rose-950/40 p-3 text-xs text-rose-200"
                      data-testid={`violations-${c.key}`}
                    >
                      <div className="font-semibold">Violations ({view.violations.length})</div>
                      <ul className="mt-1 space-y-1 font-mono text-[11px]">
                        {view.violations.map((v, idx) => (
                          <li key={`${v.rule}-${v.target}-${idx}`}>
                            [{v.rule}:{v.target}] {v.message}
                          </li>
                        ))}
                      </ul>
                    </div>
                  ) : null}

                  <div
                    className="mt-3 rounded-xl border border-slate-800 bg-[#0e151e] p-3 text-xs"
                    data-testid={`blast-radius-${c.key}`}
                  >
                    <div className="flex flex-wrap items-center justify-between gap-2">
                      <span className="font-semibold text-slate-200">
                        Downstream Blast Radius ({view.blast.total_impacted_objects} impacted object(s))
                      </span>
                      {view.blast.privacy_tags.length > 0 ? (
                        <span className="font-mono text-[10px] text-amber-300">
                          privacy: {view.blast.privacy_tags.join(", ")}
                        </span>
                      ) : null}
                    </div>
                    <div className="mt-2 grid gap-2 sm:grid-cols-3 text-[11px] font-mono">
                      <div>
                        <span className="text-slate-500">Assets: </span>
                        <span className="text-slate-200">
                          {view.blast.downstream_assets.join(", ") || "none"}
                        </span>
                      </div>
                      <div>
                        <span className="text-slate-500">Metrics: </span>
                        <span className="text-sky-300">
                          {view.blast.impacted_metrics.join(", ") || "none"}
                        </span>
                      </div>
                      <div>
                        <span className="text-slate-500">Dashboards: </span>
                        <span className="text-emerald-300">
                          {view.blast.impacted_dashboards.join(", ") || "none"}
                        </span>
                      </div>
                    </div>
                  </div>
                </article>
              );
            })}
          </div>
        )}
      </div>
    </ControlShell>
  );
}
