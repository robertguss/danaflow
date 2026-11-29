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

interface RolePolicyView {
  role: string;
  min_group_size: number;
  allow_tags: string[];
  allow_console_tags: string[];
  allow_export_paths: string[];
  forbid_repl_sensitive: boolean;
  forbid_manual_declassify: boolean;
  scopes: string[];
  dana_policy: string;
}

const ROLE_OPTIONS = ["viewer", "analyst", "operator", "admin"] as const;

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

  const [users, setUsers] = useState(props.users ?? []);
  const [tokens, setTokens] = useState(props.api_tokens ?? []);
  const rolePolicies = Array.isArray(props.role_policies) ? (props.role_policies as RolePolicyView[]) : [];
  const [selectedRole, setSelectedRole] = useState<string>(rolePolicies[0]?.role || "viewer");
  const isAdmin = props.user?.role === "admin";
  const isOperator = props.user?.role === "operator" || isAdmin;
  const [proposals, setProposals] = useState(props.bridge_proposals ?? []);

  async function reviewProposal(id: string, decision: "accept" | "reject") {
    setGovErr(null);
    setGovMsg(null);
    const res = await fetch(`/api/bridge/proposals/${encodeURIComponent(id)}/${decision}`, {
      method: "POST",
      headers: jsonHeaders(),
      body: JSON.stringify({}),
    });
    const data = (await res.json()) as {
      proposal?: GovernanceAuditPageProps["bridge_proposals"][number];
      reason?: string;
    };
    if (!res.ok || !data.proposal) {
      setGovErr(data.reason || `Failed to ${decision} proposal`);
      return;
    }
    setProposals((prev) => prev.map((p) => (p.id === id ? data.proposal! : p)));
    setGovMsg(
      decision === "accept"
        ? `Accepted promotion '${data.proposal.asset_key}' and synced manifest`
        : `Rejected promotion '${data.proposal.asset_key}'`
    );
  }

  const [newEmail, setNewEmail] = useState("");
  const [newName, setNewName] = useState("");
  const [newUserRole, setNewUserRole] = useState("analyst");
  const [newPassword, setNewPassword] = useState("");
  const [govMsg, setGovMsg] = useState<string | null>(null);
  const [govErr, setGovErr] = useState<string | null>(null);

  const [tokName, setTokName] = useState("");
  const [tokPrefix, setTokPrefix] = useState<"df_live" | "df_agent">("df_live");
  const [tokRole, setTokRole] = useState(props.user?.role || "analyst");
  const [mintedPlaintext, setMintedPlaintext] = useState<string | null>(null);

  async function createUser(e: FormEvent) {
    e.preventDefault();
    setGovErr(null);
    setGovMsg(null);
    const res = await fetch("/api/governance/users", {
      method: "POST",
      headers: jsonHeaders(),
      body: JSON.stringify({
        email: newEmail,
        display_name: newName || newEmail,
        role: newUserRole,
        password: newPassword,
      }),
    });
    const data = (await res.json()) as { user?: GovernanceAuditPageProps["users"][number]; reason?: string };
    if (!res.ok || !data.user) {
      setGovErr(data.reason || "Failed to create user");
      return;
    }
    setUsers((prev) => [...prev, data.user!]);
    setNewEmail("");
    setNewName("");
    setNewPassword("");
    setGovMsg(`Created ${data.user.role} user ${data.user.email}`);
  }

  async function changeUserRole(id: string, role: string) {
    setGovErr(null);
    const res = await fetch(`/api/governance/users/${encodeURIComponent(id)}/role`, {
      method: "POST",
      headers: jsonHeaders(),
      body: JSON.stringify({ role }),
    });
    const data = (await res.json()) as { user?: GovernanceAuditPageProps["users"][number]; reason?: string };
    if (!res.ok || !data.user) {
      setGovErr(data.reason || "Failed to update role");
      return;
    }
    setUsers((prev) => prev.map((u) => (u.id === id ? data.user! : u)));
  }

  async function toggleUserActive(id: string, active: boolean) {
    setGovErr(null);
    const res = await fetch(`/api/governance/users/${encodeURIComponent(id)}/status`, {
      method: "POST",
      headers: jsonHeaders(),
      body: JSON.stringify({ active }),
    });
    const data = (await res.json()) as { user?: GovernanceAuditPageProps["users"][number]; reason?: string };
    if (!res.ok || !data.user) {
      setGovErr(data.reason || "Failed to update user status");
      return;
    }
    setUsers((prev) => prev.map((u) => (u.id === id ? data.user! : u)));
  }

  async function mintToken(e: FormEvent) {
    e.preventDefault();
    setGovErr(null);
    setMintedPlaintext(null);
    const res = await fetch("/api/governance/tokens", {
      method: "POST",
      headers: jsonHeaders(),
      body: JSON.stringify({ name: tokName, prefix: tokPrefix, role: tokRole }),
    });
    const data = (await res.json()) as {
      token?: GovernanceAuditPageProps["api_tokens"][number];
      plaintext_token?: string;
      reason?: string;
    };
    if (!res.ok || !data.token) {
      setGovErr(data.reason || "Failed to mint API token");
      return;
    }
    setTokens((prev) => [data.token!, ...prev]);
    setMintedPlaintext(data.plaintext_token || null);
    setTokName("");
  }

  async function revokeToken(id: string) {
    setGovErr(null);
    const res = await fetch(`/api/governance/tokens/${encodeURIComponent(id)}/revoke`, {
      method: "POST",
      headers: jsonHeaders(),
      body: "{}",
    });
    const data = (await res.json()) as { token?: GovernanceAuditPageProps["api_tokens"][number]; reason?: string };
    if (!res.ok || !data.token) {
      setGovErr(data.reason || "Failed to revoke token");
      return;
    }
    setTokens((prev) => prev.map((t) => (t.id === id ? data.token! : t)));
  }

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

        {govErr ? (
          <div className="rounded-xl border border-rose-700/60 bg-rose-950/50 px-4 py-2 text-xs text-rose-200">
            {govErr}
          </div>
        ) : null}
        {govMsg ? (
          <div className="rounded-xl border border-emerald-700/60 bg-emerald-950/50 px-4 py-2 text-xs text-emerald-200">
            {govMsg}
          </div>
        ) : null}

        <section className="rounded-2xl border border-slate-800 bg-[#121a24] p-4">
          <div className="flex flex-wrap items-center justify-between gap-2">
            <div>
              <h2 className="text-sm font-semibold text-white">
                Role Privacy Ceilings (`Arvo.Dana.Policy`)
              </h2>
              <p className="text-xs text-slate-400">
                Inspect rendered `dana.policy` rules, `min_group_size`, and permitted scopes for each RBAC tier.
              </p>
            </div>
            <div className="flex flex-wrap gap-1.5">
              {ROLE_OPTIONS.map((r) => (
                <button
                  key={r}
                  type="button"
                  onClick={() => setSelectedRole(r)}
                  className={`rounded-lg px-2.5 py-1 text-xs font-semibold ${
                    selectedRole === r
                      ? "bg-indigo-500 text-white"
                      : "border border-slate-700 bg-slate-900 text-slate-300 hover:bg-slate-800"
                  }`}
                >
                  {r}
                </button>
              ))}
            </div>
          </div>
          {(() => {
            const rp = rolePolicies.find((x) => x.role === selectedRole) || rolePolicies[0];
            if (!rp) return null;
            return (
              <div className="mt-3 grid gap-3 lg:grid-cols-2">
                <div className="space-y-2 rounded-xl border border-slate-800 bg-[#0e151e] p-3 text-xs">
                  <div className="text-slate-300">
                    Role: <span className="font-mono font-semibold text-indigo-300">{rp.role}</span> ·
                    min_group_size: <span className="font-mono text-emerald-300">{rp.min_group_size}</span>
                  </div>
                  <div className="text-slate-400">
                    Allowed tags:{" "}
                    <span className="font-mono text-slate-200">{rp.allow_tags.join(", ") || "none"}</span>
                  </div>
                  <div className="text-slate-400">
                    Scopes:{" "}
                    <span className="font-mono text-sky-300">{rp.scopes.join(", ")}</span>
                  </div>
                </div>
                <pre className="overflow-x-auto rounded-xl bg-slate-950 p-3 font-mono text-xs text-indigo-200">
                  {rp.dana_policy}
                </pre>
              </div>
            );
          })()}
        </section>

        <div className="grid gap-4 lg:grid-cols-2">
          <section className="rounded-2xl border border-slate-800 bg-[#121a24] p-4">
            <h2 className="text-sm font-semibold text-white">RBAC Users ({users.length})</h2>
            <p className="text-xs text-slate-400">
              Manage local and OIDC/SSO operator accounts (`viewer`, `analyst`, `operator`, `admin`).
            </p>
            {isAdmin ? (
              <form onSubmit={(e) => void createUser(e)} className="mt-3 grid gap-2 sm:grid-cols-2">
                <input
                  type="email"
                  required
                  value={newEmail}
                  onChange={(e) => setNewEmail(e.target.value)}
                  placeholder="user@acme.io"
                  className="rounded-lg border border-slate-700 bg-slate-950 px-2.5 py-1.5 text-xs text-white"
                />
                <input
                  type="text"
                  value={newName}
                  onChange={(e) => setNewName(e.target.value)}
                  placeholder="Display name"
                  className="rounded-lg border border-slate-700 bg-slate-950 px-2.5 py-1.5 text-xs text-white"
                />
                <select
                  value={newUserRole}
                  onChange={(e) => setNewUserRole(e.target.value)}
                  aria-label="New user role"
                  className="rounded-lg border border-slate-700 bg-slate-950 px-2.5 py-1.5 text-xs text-white"
                >
                  {ROLE_OPTIONS.map((r) => (
                    <option key={r} value={r}>
                      {r}
                    </option>
                  ))}
                </select>
                <div className="flex gap-2">
                  <input
                    type="password"
                    value={newPassword}
                    onChange={(e) => setNewPassword(e.target.value)}
                    placeholder="Password (blank for SSO)"
                    className="min-w-0 flex-1 rounded-lg border border-slate-700 bg-slate-950 px-2.5 py-1.5 text-xs text-white"
                  />
                  <button
                    type="submit"
                    className="rounded-lg bg-sky-500 px-3 py-1.5 text-xs font-semibold text-slate-950 hover:bg-sky-400"
                  >
                    Add User
                  </button>
                </div>
              </form>
            ) : null}
            <div className="mt-3 space-y-2">
              {users.map((u) => (
                <div
                  key={u.id}
                  className="flex flex-wrap items-center justify-between gap-2 rounded-lg border border-slate-800 bg-[#0e151e] px-3 py-2 text-xs"
                >
                  <div>
                    <div className="font-semibold text-white">
                      {u.display_name}{" "}
                      <span className="font-mono text-[11px] text-slate-400">({u.email})</span>
                    </div>
                    <div className="font-mono text-[11px] text-slate-500">
                      provider:{u.auth_provider} · {u.active ? "active" : "disabled"}
                    </div>
                  </div>
                  {isAdmin ? (
                    <div className="flex items-center gap-1.5">
                      <select
                        value={u.role}
                        aria-label={`Role for ${u.email}`}
                        onChange={(e) => void changeUserRole(u.id, e.target.value)}
                        className="rounded border border-slate-700 bg-slate-950 px-2 py-1 text-[11px] text-slate-200"
                      >
                        {ROLE_OPTIONS.map((r) => (
                          <option key={r} value={r}>
                            {r}
                          </option>
                        ))}
                      </select>
                      <button
                        type="button"
                        onClick={() => void toggleUserActive(u.id, !u.active)}
                        className="rounded border border-slate-700 px-2 py-1 text-[11px] text-slate-300 hover:bg-slate-800"
                      >
                        {u.active ? "Disable" : "Enable"}
                      </button>
                    </div>
                  ) : (
                    <span className="rounded border border-indigo-700/60 bg-indigo-950/50 px-2 py-0.5 font-mono text-[11px] text-indigo-200">
                      {u.role}
                    </span>
                  )}
                </div>
              ))}
            </div>
          </section>

          <section className="rounded-2xl border border-slate-800 bg-[#121a24] p-4">
            <h2 className="text-sm font-semibold text-white">Scoped API Tokens ({tokens.length})</h2>
            <p className="text-xs text-slate-400">
              Mint revocable <code className="font-mono text-sky-300">df_live_*</code> CI or{" "}
              <code className="font-mono text-sky-300">df_agent_*</code> MCP tokens backed by{" "}
              <code className="font-mono">Arvo.ApiTokens</code>.
            </p>
            <form onSubmit={(e) => void mintToken(e)} className="mt-3 grid gap-2 sm:grid-cols-3">
              <input
                type="text"
                required
                value={tokName}
                onChange={(e) => setTokName(e.target.value)}
                placeholder="Token name (e.g. cursor-agent)"
                className="rounded-lg border border-slate-700 bg-slate-950 px-2.5 py-1.5 text-xs text-white"
              />
              <select
                value={tokPrefix}
                onChange={(e) => setTokPrefix(e.target.value as "df_live" | "df_agent")}
                aria-label="Token prefix"
                className="rounded-lg border border-slate-700 bg-slate-950 px-2.5 py-1.5 text-xs text-white"
              >
                <option value="df_live">df_live</option>
                <option value="df_agent">df_agent</option>
              </select>
              <div className="flex gap-2">
                <select
                  value={tokRole}
                  onChange={(e) => setTokRole(e.target.value)}
                  aria-label="Token role"
                  className="min-w-0 flex-1 rounded-lg border border-slate-700 bg-slate-950 px-2.5 py-1.5 text-xs text-white"
                >
                  {ROLE_OPTIONS.map((r) => (
                    <option key={r} value={r}>
                      {r}
                    </option>
                  ))}
                </select>
                <button
                  type="submit"
                  className="rounded-lg bg-emerald-500 px-3 py-1.5 text-xs font-semibold text-slate-950 hover:bg-emerald-400"
                >
                  Mint
                </button>
              </div>
            </form>
            {mintedPlaintext ? (
              <div className="mt-3 rounded-xl border border-amber-600/60 bg-amber-950/40 p-3 text-xs text-amber-100">
                <div className="font-semibold">Copy your API token now (shown once):</div>
                <pre className="mt-1 overflow-x-auto font-mono text-[11px] text-amber-300">
                  {mintedPlaintext}
                </pre>
              </div>
            ) : null}
            <div className="mt-3 space-y-2">
              {tokens.map((t) => (
                <div
                  key={t.id}
                  className="flex flex-wrap items-center justify-between gap-2 rounded-lg border border-slate-800 bg-[#0e151e] px-3 py-2 text-xs"
                >
                  <div>
                    <div className="font-semibold text-white">
                      {t.name}{" "}
                      <span className="font-mono text-[11px] text-sky-300">
                        {t.prefix}_{t.id}
                      </span>
                    </div>
                    <div className="font-mono text-[11px] text-slate-400">
                      role:{t.role} · scopes:{t.scopes.join(", ")}
                    </div>
                  </div>
                  {t.revoked_at ? (
                    <span className="rounded border border-rose-800/60 bg-rose-950/50 px-2 py-0.5 font-mono text-[11px] text-rose-300">
                      revoked
                    </span>
                  ) : (
                    <button
                      type="button"
                      onClick={() => void revokeToken(t.id)}
                      className="rounded border border-rose-700/60 px-2.5 py-1 text-[11px] font-medium text-rose-300 hover:bg-rose-950/50"
                    >
                      Revoke
                    </button>
                  )}
                </div>
              ))}
            </div>
          </section>
        </div>

        <section className="rounded-2xl border border-slate-800 bg-[#121a24] p-4">
          <h2 className="text-sm font-semibold text-white">
            Pending Notebook Promotions ({proposals.filter((p) => p.status === "pending").length} pending ·{" "}
            {proposals.length} total)
          </h2>
          <p className="text-xs text-slate-400">
            Review cell transforms staged from DanaBook before writing <code className="font-mono">assets/promoted/</code> +{" "}
            <code className="font-mono">danaflow.promoted.toml</code>.
          </p>
          {proposals.length === 0 ? (
            <p className="mt-2 text-xs text-slate-500">No notebook promotion proposals staged yet.</p>
          ) : (
            <div className="mt-3 space-y-3">
              {proposals.map((prop) => (
                <div
                  key={prop.id}
                  className="rounded-xl border border-slate-800 bg-[#0e151e] p-3 text-xs"
                >
                  <div className="flex flex-wrap items-center justify-between gap-2">
                    <div>
                      <span className="font-mono font-semibold text-white">{prop.asset_key}</span>{" "}
                      <span className="rounded border border-slate-700 px-1.5 py-0.5 font-mono text-[10px] text-slate-300">
                        {prop.kind}
                      </span>{" "}
                      <span
                        className={`rounded px-1.5 py-0.5 font-mono text-[10px] font-semibold ${
                          prop.status === "pending"
                            ? "bg-amber-950/70 text-amber-300"
                            : prop.status === "accepted"
                              ? "bg-emerald-950/70 text-emerald-300"
                              : "bg-rose-950/70 text-rose-300"
                        }`}
                      >
                        {prop.status}
                      </span>
                      <div className="mt-0.5 text-[11px] text-slate-400">
                        {prop.description || prop.title} · from notebook{" "}
                        <span className="font-mono text-sky-300">
                          {prop.notebook_title || prop.notebook_id}:{prop.cell_id}
                        </span>{" "}
                        by {prop.proposed_by}
                      </div>
                    </div>
                    {prop.status === "pending" && isOperator ? (
                      <div className="flex items-center gap-2">
                        <button
                          type="button"
                          onClick={() => void reviewProposal(prop.id, "accept")}
                          className="rounded-lg bg-emerald-500 px-3 py-1 text-xs font-semibold text-slate-950 hover:bg-emerald-400"
                        >
                          Accept Promotion
                        </button>
                        <button
                          type="button"
                          onClick={() => void reviewProposal(prop.id, "reject")}
                          className="rounded-lg border border-rose-700/60 px-3 py-1 text-xs font-medium text-rose-300 hover:bg-rose-950/50"
                        >
                          Reject
                        </button>
                      </div>
                    ) : null}
                  </div>
                  <pre className="mt-2 overflow-x-auto rounded-lg border border-slate-800 bg-slate-950 p-2.5 font-mono text-[11px] text-sky-200">
                    {prop.source_code}
                  </pre>
                </div>
              ))}
            </div>
          )}
        </section>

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
