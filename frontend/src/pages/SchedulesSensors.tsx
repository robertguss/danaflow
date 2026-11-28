import { router } from "@inertiajs/react";
import { useState } from "react";
import type { SchedulesSensorsPageProps } from "../arvo.gen";
import ControlShell from "../components/ControlShell";
import { jsonHeaders } from "../lib/csrf";

export default function SchedulesSensors(props: SchedulesSensorsPageProps) {
  const [busyKey, setBusyKey] = useState<string | null>(null);

  async function toggleSchedule(key: string, nextEnabled: boolean) {
    setBusyKey(key);
    try {
      const res = await fetch(`/api/schedules/${encodeURIComponent(key)}/toggle`, {
        method: "POST",
        headers: jsonHeaders(),
        body: JSON.stringify({ enabled: nextEnabled }),
      });
      if (res.ok) {
        router.reload();
      }
    } finally {
      setBusyKey(null);
    }
  }

  return (
    <ControlShell shared={props} activeRoute="schedules">
      <div className="space-y-5">
        <div>
          <h1 className="text-xl font-bold text-white">Cron Schedules, Sensors & Alert Receipts</h1>
          <p className="text-xs text-slate-400">
            Pure-Mo cron ticks, webhook sensors, and scrubbed Slack Block Kit failure notifications.
          </p>
        </div>

        <section className="rounded-2xl border border-slate-800 bg-[#121a24] p-4">
          <h2 className="text-sm font-semibold text-white">
            Configured Schedules & Sensors ({props.schedules.length})
          </h2>
          <div className="mt-3 grid gap-3 md:grid-cols-2">
            {props.schedules.length === 0 ? (
              <div className="text-xs text-slate-400">No schedules or sensors defined in manifest.</div>
            ) : (
              props.schedules.map((s) => (
                <div key={s.key} className="rounded-xl border border-slate-800 bg-[#0e151e] p-3.5 text-xs">
                  <div className="flex items-start justify-between gap-3">
                    <div>
                      <div className="font-mono font-semibold text-white">{s.name}</div>
                      <div className="mt-0.5 font-mono text-[11px] text-sky-300">
                        {s.kind}: {s.expr_or_kind}
                      </div>
                    </div>
                    <button
                      type="button"
                      disabled={busyKey === s.key}
                      onClick={() => void toggleSchedule(s.key, !s.enabled)}
                      className={`rounded-lg border px-2.5 py-1 text-xs font-medium ${
                        s.enabled
                          ? "border-emerald-700 bg-emerald-950/60 text-emerald-300"
                          : "border-slate-700 bg-slate-900 text-slate-400"
                      }`}
                    >
                      {s.enabled ? "Enabled" : "Paused"}
                    </button>
                  </div>
                  <div className="mt-2 font-mono text-[11px] text-slate-400">
                    Targets: {s.target_assets.join(", ") || "all"}
                  </div>
                  {s.kind === "webhook" ? (
                    <pre className="mt-2 overflow-x-auto rounded bg-slate-950 p-2 font-mono text-[10px] text-slate-300">
                      {`curl -X POST http://127.0.0.1:8095/webhooks/sensor/${s.name} -H 'Content-Type: application/json' -d '{}'`}
                    </pre>
                  ) : null}
                </div>
              ))
            )}
          </div>
        </section>

        <section className="rounded-2xl border border-slate-800 bg-[#121a24] p-4">
          <h2 className="text-sm font-semibold text-white">
            Alert Delivery Receipts ({props.alerts.length})
          </h2>
          <div className="mt-3 space-y-2">
            {props.alerts.length === 0 ? (
              <div className="text-xs text-slate-400">No failure alerts fired.</div>
            ) : (
              props.alerts.map((a) => (
                <div key={a.id} className="rounded-xl border border-slate-800 bg-[#0e151e] p-3 text-xs">
                  <div className="flex items-center justify-between font-mono">
                    <span className="text-white">
                      [{a.severity}] {a.asset_key} · run {a.run_id}
                    </span>
                    <span className={a.ok ? "text-emerald-300" : "text-rose-300"}>
                      HTTP {a.status_code}
                    </span>
                  </div>
                  <p className="mt-1 text-slate-300">{a.summary}</p>
                </div>
              ))
            )}
          </div>
        </section>
      </div>
    </ControlShell>
  );
}
