import { router } from "@inertiajs/react";
import { useState, type FormEvent } from "react";
import type { GovernanceAuditPageProps } from "../arvo.gen";
import ControlShell from "../components/ControlShell";
import { jsonHeaders } from "../lib/csrf";

interface VerifyResponse {
  verified: boolean;
  entry_count: number;
  tip_hash: string;
  invariants_checked: number;
}

export default function GovernanceAudit(props: GovernanceAuditPageProps) {
  const [query, setQuery] = useState(props.search_query);
  const [hits, setHits] = useState(props.search_hits);
  const [verifyState, setVerifyState] = useState<VerifyResponse>({
    verified: props.ledger_verified,
    entry_count: props.ledger_entries,
    tip_hash: props.ledger_tip_hash,
    invariants_checked: 3,
  });
  const [verifying, setVerifying] = useState(false);

  async function verifyNow() {
    setVerifying(true);
    try {
      const res = await fetch("/api/governance/verify-ledger", {
        method: "POST",
        headers: jsonHeaders(),
        body: "{}",
      });
      if (res.ok) {
        setVerifyState((await res.json()) as VerifyResponse);
      }
    } finally {
      setVerifying(false);
    }
  }

  async function runSearch(e: FormEvent) {
    e.preventDefault();
    const res = await fetch(`/api/search?q=${encodeURIComponent(query)}`);
    if (res.ok) {
      const data = (await res.json()) as { hits?: GovernanceAuditPageProps["search_hits"] };
      setHits(Array.isArray(data.hits) ? data.hits : []);
    } else {
      router.get("/governance", query ? { q: query } : {});
    }
  }

  return (
    <ControlShell shared={props} activeRoute="governance">
      <div className="space-y-5">
        <div className="flex flex-wrap items-center justify-between gap-3">
          <div>
            <h1 className="text-xl font-bold text-white">Governance, Policy & Tamper-Evident Audit</h1>
            <p className="text-xs text-slate-400">
              MoDB `_modb_audit` hash chain, Dana privacy policy enforcement, and BM25+ full-text control-plane search.
            </p>
          </div>
          <button
            type="button"
            disabled={verifying}
            onClick={() => void verifyNow()}
            className="rounded-lg bg-emerald-500 px-3.5 py-2 text-xs font-semibold text-slate-950 hover:bg-emerald-400"
          >
            {verifying ? "Verifying..." : "Verify Ledger Now"}
          </button>
        </div>

        <div className="grid gap-3 sm:grid-cols-3">
          <div className="rounded-xl border border-slate-800 bg-[#121a24] p-4">
            <div className="text-[11px] uppercase tracking-wider text-slate-400">Ledger Integrity</div>
            <div className="mt-1 font-mono text-lg font-bold text-emerald-300">
              {verifyState.verified ? "VERIFIED" : "UNVERIFIED"}
            </div>
          </div>
          <div className="rounded-xl border border-slate-800 bg-[#121a24] p-4">
            <div className="text-[11px] uppercase tracking-wider text-slate-400">Audit Entries</div>
            <div className="mt-1 font-mono text-lg font-bold text-white">{verifyState.entry_count}</div>
          </div>
          <div className="rounded-xl border border-slate-800 bg-[#121a24] p-4">
            <div className="text-[11px] uppercase tracking-wider text-slate-400">Tip SHA-256</div>
            <div className="mt-1 truncate font-mono text-xs text-sky-300" title={verifyState.tip_hash}>
              {verifyState.tip_hash || "genesis"}
            </div>
          </div>
        </div>

        <section className="rounded-2xl border border-slate-800 bg-[#121a24] p-4">
          <form onSubmit={(e) => void runSearch(e)} className="flex flex-wrap gap-2">
            <input
              type="search"
              value={query}
              onChange={(e) => setQuery(e.target.value)}
              placeholder="Search assets, schemas, redacted logs, runs (BM25+)..."
              className="min-w-0 flex-1 rounded-lg border border-slate-700 bg-slate-950 px-3 py-2 text-xs text-white"
            />
            <button
              type="submit"
              className="rounded-lg bg-sky-500 px-4 py-2 text-xs font-semibold text-slate-950 hover:bg-sky-400"
            >
              Search
            </button>
          </form>

          {hits.length > 0 ? (
            <div className="mt-3 space-y-2">
              {hits.map((h) => (
                <div key={h.doc_id} className="rounded-lg border border-slate-800 bg-[#0e151e] p-2.5 text-xs">
                  <div className="flex items-center justify-between font-mono">
                    <span className="font-semibold text-sky-300">
                      [{h.kind}] {h.title}
                    </span>
                    <span className="text-slate-400">score {h.score.toFixed(2)}</span>
                  </div>
                  <div className="mt-0.5 font-mono text-[11px] text-slate-400">
                    matched: {h.matched_terms.join(", ")}
                  </div>
                </div>
              ))}
            </div>
          ) : null}
        </section>

        <div className="grid gap-4 lg:grid-cols-2">
          <section className="rounded-2xl border border-slate-800 bg-[#121a24] p-4">
            <h2 className="text-sm font-semibold text-white">Active Dana Privacy Policy (`dana.policy`)</h2>
            <pre className="mt-3 overflow-x-auto rounded-xl bg-slate-950 p-3 font-mono text-xs text-emerald-200">
              {props.policy_text}
            </pre>
          </section>

          <section className="rounded-2xl border border-slate-800 bg-[#121a24] p-4">
            <h2 className="text-sm font-semibold text-white">Doctor Diagnostics</h2>
            <pre className="mt-3 overflow-x-auto rounded-xl bg-slate-950 p-3 font-mono text-xs text-sky-200">
              {JSON.stringify(props.doctor_json, null, 2)}
            </pre>
          </section>
        </div>

        <section className="rounded-2xl border border-slate-800 bg-[#121a24] p-4">
          <h2 className="text-sm font-semibold text-white">
            Recent Tamper-Evident Audit Feed ({props.audit_feed.length})
          </h2>
          <div className="mt-3 space-y-1.5">
            {props.audit_feed.map((ev) => (
              <div
                key={`${ev.seq}-${ev.at}`}
                className="flex flex-wrap items-center justify-between gap-2 rounded-lg border border-slate-800 bg-[#0e151e] px-3 py-2 text-xs"
              >
                <div className="font-mono">
                  <span className="text-sky-300">#{ev.seq} {ev.action}</span> ·{" "}
                  <span className="text-slate-300">{ev.principal}</span> ·{" "}
                  <span className="text-slate-400">{ev.summary}</span>
                </div>
                <span className="font-mono text-[11px] text-slate-500">{ev.at}</span>
              </div>
            ))}
          </div>
        </section>
      </div>
    </ControlShell>
  );
}
