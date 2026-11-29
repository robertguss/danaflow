import { router } from "@inertiajs/react";
import { useState, type FormEvent } from "react";
import type { LoginPageProps } from "../arvo.gen";

export default function Login(props: LoginPageProps) {
  const [email, setEmail] = useState(props.default_email || "admin@danaflow.local");
  const [password, setPassword] = useState("");
  const [submitting, setSubmitting] = useState(false);

  function submitLogin(e: FormEvent) {
    e.preventDefault();
    setSubmitting(true);
    router.post(
      "/login",
      { email, password },
      {
        onFinish: () => setSubmitting(false),
      },
    );
  }

  return (
    <div className="flex min-h-screen items-center justify-center bg-[#0b1118] px-4 py-12 text-slate-100">
      <div className="w-full max-w-md rounded-2xl border border-slate-800 bg-[#121a24] p-6 shadow-2xl">
        <div className="flex items-center gap-2.5">
          <span className="flex h-9 w-9 items-center justify-center rounded-lg bg-gradient-to-br from-sky-400 to-emerald-400 text-xs font-black text-slate-950">
            DF
          </span>
          <div>
            <h1 className="text-base font-bold text-white">{props.app_name || "DanaFlow"} Control Plane</h1>
            <p className="text-xs text-slate-400">
              {props.auth_required ? "Production authentication required" : "Sign in to workspace"}
            </p>
          </div>
        </div>

        {props.flash.alert ? (
          <div className="mt-4 rounded-lg border border-rose-700/60 bg-rose-950/50 px-3 py-2 text-xs text-rose-200">
            {props.flash.alert}
          </div>
        ) : null}

        <form onSubmit={submitLogin} className="mt-5 space-y-4">
          <label className="block">
            <span className="text-xs font-medium text-slate-300">Email</span>
            <input
              type="email"
              required
              value={email}
              onChange={(e) => setEmail(e.target.value)}
              className="mt-1 w-full rounded-lg border border-slate-700 bg-slate-950 px-3 py-2 text-sm text-white"
            />
          </label>
          <label className="block">
            <span className="text-xs font-medium text-slate-300">Password</span>
            <input
              type="password"
              required
              value={password}
              onChange={(e) => setPassword(e.target.value)}
              className="mt-1 w-full rounded-lg border border-slate-700 bg-slate-950 px-3 py-2 text-sm text-white"
            />
          </label>
          <button
            type="submit"
            disabled={submitting}
            className="w-full rounded-lg bg-sky-500 px-4 py-2 text-sm font-semibold text-slate-950 hover:bg-sky-400 disabled:opacity-50"
          >
            {submitting ? "Signing in..." : "Sign in"}
          </button>
        </form>

        {props.oidc_enabled ? (
          <div className="mt-4 border-t border-slate-800 pt-4">
            <a
              href="/auth/oidc/login"
              className="flex w-full items-center justify-center rounded-lg border border-emerald-600/60 bg-emerald-950/50 px-4 py-2 text-sm font-semibold text-emerald-200 hover:bg-emerald-900/60"
            >
              Sign in with {props.oidc_provider || "SSO"}
            </a>
          </div>
        ) : null}
      </div>
    </div>
  );
}
