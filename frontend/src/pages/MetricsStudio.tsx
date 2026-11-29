import { router } from "@inertiajs/react";
import { useEffect, useMemo, useState } from "react";
import type {
  DashboardCardRecord,
  MetricCatalogView,
  MetricsStudioPageProps,
} from "../arvo.gen";
import ControlShell from "../components/ControlShell";
import OpenInDanaBookButton from "../components/OpenInDanaBookButton";
import { jsonHeaders } from "../lib/csrf";

type ChartMode = "bar" | "line" | "kpi" | "table";
type FilterOp = "=" | "!=" | ">" | ">=" | "<" | "<=" | "in";

interface FilterDraft {
  id: number;
  column: string;
  op: FilterOp;
  value: string;
}

interface MetricQueryResult {
  metric_key: string;
  label: string;
  asset_key: string;
  format: string;
  relation: string;
  dialect: string;
  dimensions: string[];
  min_group_size_enforced: number;
  suppressed_groups: number;
  privacy_tags: string[];
  certified: boolean;
  compiled_sql: string;
  rows: Record<string, string | number | boolean | null>[];
}

const FILTER_OPS: FilterOp[] = ["=", "!=", ">", ">=", "<", "<=", "in"];
const CHART_MODES: { id: ChartMode; label: string }[] = [
  { id: "bar", label: "Bar" },
  { id: "line", label: "Line" },
  { id: "kpi", label: "KPI" },
  { id: "table", label: "Table" },
];

function formatMetricValue(raw: string | number | boolean | null | undefined, fmt: string): string {
  if (raw === null || raw === undefined || raw === "") {
    return "—";
  }
  const num = typeof raw === "number" ? raw : Number(raw);
  if (Number.isNaN(num)) {
    return String(raw);
  }
  switch (fmt) {
    case "percent":
      return `${num.toFixed(2)}%`;
    case "currency":
      return `$${num.toLocaleString(undefined, { minimumFractionDigits: 2, maximumFractionDigits: 2 })}`;
    case "integer":
      return Math.round(num).toLocaleString();
    case "decimal":
      return num.toLocaleString(undefined, { minimumFractionDigits: 2, maximumFractionDigits: 2 });
    default:
      return Number.isInteger(num) ? num.toLocaleString() : num.toFixed(2);
  }
}

function rowDimLabel(row: Record<string, string | number | boolean | null>, dims: string[]): string {
  if (dims.length === 0) {
    return "Overall";
  }
  return dims.map((d) => String(row[d] ?? "(null)")).join(" / ");
}

function numericVal(raw: string | number | boolean | null | undefined): number {
  if (typeof raw === "number") {
    return Number.isFinite(raw) ? raw : 0;
  }
  const parsed = Number(raw);
  return Number.isFinite(parsed) ? parsed : 0;
}

function parseSavedFilters(filtersJson: string, baseId: number): FilterDraft[] {
  try {
    const parsed = JSON.parse(filtersJson || "[]");
    if (!Array.isArray(parsed)) {
      return [];
    }
    return parsed
      .filter((item): item is Record<string, unknown> => Boolean(item && typeof item === "object"))
      .map((item, idx) => {
        const rawOp = String(item.op ?? "=");
        const op = FILTER_OPS.includes(rawOp as FilterOp) ? (rawOp as FilterOp) : "=";
        return {
          id: baseId + idx,
          column: String(item.column ?? ""),
          op,
          value: String(item.value ?? ""),
        };
      })
      .filter((f) => f.column.trim().length > 0);
  } catch {
    return [];
  }
}

function MetricBarChart({ result }: { result: MetricQueryResult }) {
  const rows = result.rows;
  if (rows.length === 0) {
    return (
      <div className="rounded-xl border border-dashed border-slate-700 bg-slate-950/60 p-8 text-center text-xs text-slate-400">
        No rows returned (either dataset is empty or all cohorts fell below minimum k={result.min_group_size_enforced}).
      </div>
    );
  }

  const maxAbs = Math.max(1e-9, ...rows.map((r) => Math.abs(numericVal(r.metric_value))));
  const rowHeight = 36;
  const topPad = 14;
  const labelWidth = 170;
  const chartWidth = 390;
  const valueWidth = 120;
  const svgWidth = labelWidth + chartWidth + valueWidth;
  const svgHeight = topPad + rows.length * rowHeight + 12;

  return (
    <div className="overflow-x-auto">
      <svg
        role="img"
        aria-label={`${result.label} governed bar chart`}
        viewBox={`0 0 ${svgWidth} ${svgHeight}`}
        className="w-full max-w-full"
      >
        {rows.map((row, idx) => {
          const y = topPad + idx * rowHeight;
          const label = rowDimLabel(row, result.dimensions);
          const shortLabel = label.length > 22 ? `${label.slice(0, 21)}…` : label;
          const val = numericVal(row.metric_value);
          const barW = Math.max(4, (Math.abs(val) / maxAbs) * chartWidth);
          const groupN = numericVal(row.group_size);
          return (
            <g key={`${label}-${idx}`} transform={`translate(0, ${y})`}>
              <title>{`${label}: ${formatMetricValue(row.metric_value, result.format)} (n=${groupN})`}</title>
              <text
                x={labelWidth - 10}
                y={18}
                textAnchor="end"
                className="fill-slate-300 font-mono text-[11px]"
              >
                {shortLabel}
              </text>
              <rect
                x={labelWidth}
                y={4}
                width={chartWidth}
                height={20}
                rx={4}
                className="fill-slate-900"
              />
              <rect
                x={labelWidth}
                y={4}
                width={barW}
                height={20}
                rx={4}
                className={val >= 0 ? "fill-sky-500/85" : "fill-rose-500/85"}
              />
              <text
                x={labelWidth + chartWidth + 10}
                y={18}
                className="fill-slate-100 font-mono text-[11px] font-semibold"
              >
                {`${formatMetricValue(row.metric_value, result.format)} (n=${groupN})`}
              </text>
            </g>
          );
        })}
      </svg>
    </div>
  );
}

function MetricLineChart({ result }: { result: MetricQueryResult }) {
  const rows = result.rows;
  if (rows.length === 0) {
    return (
      <div className="rounded-xl border border-dashed border-slate-700 bg-slate-950/60 p-8 text-center text-xs text-slate-400">
        No rows returned (either dataset is empty or all cohorts fell below minimum k={result.min_group_size_enforced}).
      </div>
    );
  }

  const width = 660;
  const height = 240;
  const padL = 56;
  const padR = 24;
  const padT = 22;
  const padB = 46;
  const plotW = width - padL - padR;
  const plotH = height - padT - padB;

  const vals = rows.map((r) => numericVal(r.metric_value));
  const rawMin = Math.min(...vals, 0);
  const rawMax = Math.max(...vals, 1e-9);
  const span = Math.max(1e-9, rawMax - rawMin);

  const points = rows.map((r, idx) => {
    const x = rows.length === 1 ? padL + plotW / 2 : padL + (idx / (rows.length - 1)) * plotW;
    const v = numericVal(r.metric_value);
    const y = padT + plotH - ((v - rawMin) / span) * plotH;
    return { x, y, v, label: rowDimLabel(r, result.dimensions), raw: r.metric_value, n: numericVal(r.group_size) };
  });

  const polylinePts = points.map((p) => `${p.x.toFixed(1)},${p.y.toFixed(1)}`).join(" ");
  const baselineY = padT + plotH;
  const areaPath =
    points.length > 0
      ? `M ${points[0].x.toFixed(1)} ${baselineY} L ${points
          .map((p) => `${p.x.toFixed(1)} ${p.y.toFixed(1)}`)
          .join(" L ")} L ${points[points.length - 1].x.toFixed(1)} ${baselineY} Z`
      : "";

  return (
    <div className="overflow-x-auto">
      <svg
        role="img"
        aria-label={`${result.label} governed line chart`}
        viewBox={`0 0 ${width} ${height}`}
        className="w-full max-w-full"
      >
        {[0, 0.5, 1].map((frac) => {
          const gy = padT + plotH * (1 - frac);
          const gv = rawMin + span * frac;
          return (
            <g key={frac}>
              <line x1={padL} y1={gy} x2={width - padR} y2={gy} className="stroke-slate-800" strokeDasharray="3 3" />
              <text x={padL - 8} y={gy + 4} textAnchor="end" className="fill-slate-500 font-mono text-[10px]">
                {formatMetricValue(gv, result.format)}
              </text>
            </g>
          );
        })}
        {areaPath ? <path d={areaPath} className="fill-sky-500/15" /> : null}
        {points.length > 1 ? (
          <polyline fill="none" stroke="#38bdf8" strokeWidth="2.5" points={polylinePts} />
        ) : null}
        {points.map((p, idx) => {
          const shortLbl = p.label.length > 14 ? `${p.label.slice(0, 13)}…` : p.label;
          return (
            <g key={`${p.label}-${idx}`}>
              <title>{`${p.label}: ${formatMetricValue(p.raw, result.format)} (n=${p.n})`}</title>
              <circle cx={p.x} cy={p.y} r={4.5} className="fill-sky-300 stroke-[#0b1118]" strokeWidth="2" />
              <text x={p.x} y={p.y - 10} textAnchor="middle" className="fill-slate-200 font-mono text-[10px]">
                {formatMetricValue(p.raw, result.format)}
              </text>
              <text x={p.x} y={height - 16} textAnchor="middle" className="fill-slate-400 font-mono text-[10px]">
                {shortLbl}
              </text>
            </g>
          );
        })}
      </svg>
    </div>
  );
}

function MetricKpiView({ result }: { result: MetricQueryResult }) {
  const lead = result.rows[0];
  const totalSample = result.rows.reduce((acc, r) => acc + numericVal(r.group_size), 0);
  return (
    <div className="grid gap-4 sm:grid-cols-3">
      <div className="rounded-xl border border-slate-800 bg-[#0e151e] p-4 sm:col-span-2">
        <div className="text-xs font-medium text-slate-400">{result.label}</div>
        <div className="mt-2 font-mono text-4xl font-bold tabular-nums text-white">
          {lead ? formatMetricValue(lead.metric_value, result.format) : "Suppressed"}
        </div>
        <div className="mt-2 text-xs text-slate-400">
          {lead ? `${rowDimLabel(lead, result.dimensions)} · cohort size ${numericVal(lead.group_size)}` : "No visible cohort"}
        </div>
      </div>
      <div className="rounded-xl border border-slate-800 bg-[#0e151e] p-4 text-xs">
        <div className="text-slate-400">Governance Summary</div>
        <div className="mt-2 font-mono text-lg font-semibold text-emerald-300">
          k &ge; {result.min_group_size_enforced}
        </div>
        <div className="mt-1 text-slate-400">Visible cohorts: {result.rows.length}</div>
        <div className="text-slate-400">Total records shown: {totalSample}</div>
      </div>
    </div>
  );
}

function MetricTableView({ result }: { result: MetricQueryResult }) {
  return (
    <div className="overflow-x-auto rounded-xl border border-slate-800">
      <table className="min-w-full divide-y divide-slate-800 text-left text-xs">
        <thead className="bg-slate-950/70 text-[11px] uppercase tracking-wider text-slate-400">
          <tr>
            {result.dimensions.map((d) => (
              <th key={d} className="px-3 py-2 font-mono">
                {d}
              </th>
            ))}
            <th className="px-3 py-2 text-right font-mono">metric_value</th>
            <th className="px-3 py-2 text-right font-mono">group_size</th>
          </tr>
        </thead>
        <tbody className="divide-y divide-slate-800/80 bg-[#0e151e] text-slate-200">
          {result.rows.length === 0 ? (
            <tr>
              <td colSpan={result.dimensions.length + 2} className="px-3 py-5 text-center text-slate-400">
                No visible rows (all groups suppressed or empty dataset).
              </td>
            </tr>
          ) : (
            result.rows.map((row, idx) => (
              <tr key={idx} className="hover:bg-slate-900/50">
                {result.dimensions.map((d) => (
                  <td key={d} className="px-3 py-2 font-mono">
                    {String(row[d] ?? "(null)")}
                  </td>
                ))}
                <td className="px-3 py-2 text-right font-mono font-semibold text-sky-300 tabular-nums">
                  {formatMetricValue(row.metric_value, result.format)}
                </td>
                <td className="px-3 py-2 text-right font-mono text-slate-400 tabular-nums">
                  {String(row.group_size ?? 0)}
                </td>
              </tr>
            ))
          )}
        </tbody>
      </table>
    </div>
  );
}

export default function MetricsStudio(props: MetricsStudioPageProps) {
  const [search, setSearch] = useState("");
  const [selectedKey, setSelectedKey] = useState<string>(props.metrics[0]?.key ?? "");
  const [selectedDims, setSelectedDims] = useState<string[]>(() =>
    props.metrics[0]?.dimensions[0] ? [props.metrics[0].dimensions[0]] : [],
  );
  const [filters, setFilters] = useState<FilterDraft[]>([]);
  const [chartType, setChartType] = useState<ChartMode>("bar");
  const [limit, setLimit] = useState<number>(100);
  const [virtualEnv, setVirtualEnv] = useState<string>(props.active_env || "prod");
  const [nextFilterId, setNextFilterId] = useState<number>(1);

  const [result, setResult] = useState<MetricQueryResult | null>(null);
  const [loading, setLoading] = useState<boolean>(false);
  const [errorMsg, setErrorMsg] = useState<string | null>(null);
  const [showSql, setShowSql] = useState<boolean>(false);

  const [dashboards, setDashboards] = useState<DashboardCardRecord[]>(props.dashboards);
  const [cardTitle, setCardTitle] = useState<string>("");
  const [savingCard, setSavingCard] = useState<boolean>(false);
  const [deletingId, setDeletingId] = useState<string | null>(null);

  useEffect(() => {
    setDashboards(props.dashboards);
  }, [props.dashboards]);

  const selectedMetric: MetricCatalogView | undefined = useMemo(
    () => props.metrics.find((m) => m.key === selectedKey) ?? props.metrics[0],
    [props.metrics, selectedKey],
  );

  const venvOptions = useMemo(() => {
    const names = [props.active_env || "prod", ...props.virtual_envs.map((v) => v.env_name)];
    return Array.from(new Set(names.filter((n) => n.trim().length > 0)));
  }, [props.active_env, props.virtual_envs]);

  const filterColumns = useMemo(() => {
    if (!selectedMetric) {
      return [];
    }
    const cols = [...selectedMetric.dimensions];
    if (selectedMetric.time_dimension && !cols.includes(selectedMetric.time_dimension)) {
      cols.push(selectedMetric.time_dimension);
    }
    return cols;
  }, [selectedMetric]);

  const filteredCatalog = useMemo(() => {
    const q = search.trim().toLowerCase();
    if (!q) {
      return props.metrics;
    }
    return props.metrics.filter(
      (m) =>
        m.key.toLowerCase().includes(q) ||
        m.label.toLowerCase().includes(q) ||
        m.asset.toLowerCase().includes(q),
    );
  }, [props.metrics, search]);

  const danabookHref =
    props.danabook_url && selectedMetric
      ? `${props.danabook_url.replace(/\/+$/, "")}/explorer?asset=${encodeURIComponent(selectedMetric.asset)}&metric=${encodeURIComponent(selectedMetric.key)}&from=danaflow`
      : null;

  async function runQuery(opts?: {
    metricKey?: string;
    dims?: string[];
    flts?: FilterDraft[];
    lim?: number;
    venv?: string;
  }) {
    const mk = opts?.metricKey ?? selectedMetric?.key ?? "";
    if (!mk) {
      return;
    }
    setLoading(true);
    setErrorMsg(null);
    try {
      const activeFlts = (opts?.flts ?? filters).filter((f) => f.column.trim() && f.value.trim());
      const res = await fetch("/api/metrics/query", {
        method: "POST",
        headers: jsonHeaders(),
        body: JSON.stringify({
          metric_key: mk,
          dimensions: opts?.dims ?? selectedDims,
          filters: activeFlts.map((f) => ({ column: f.column, op: f.op, value: f.value })),
          limit: opts?.lim ?? limit,
          virtual_env: opts?.venv ?? virtualEnv,
        }),
      });
      const payload = (await res.json()) as MetricQueryResult & { error?: string; reason?: string };
      if (!res.ok) {
        setErrorMsg(payload.error || payload.reason || `Query failed (${res.status})`);
        return;
      }
      setResult(payload);
    } catch (err) {
      setErrorMsg(err instanceof Error ? err.message : "Failed executing governed metric query");
    } finally {
      setLoading(false);
    }
  }

  function selectMetric(metric: MetricCatalogView) {
    const defaultDims = metric.dimensions[0] ? [metric.dimensions[0]] : [];
    setSelectedKey(metric.key);
    setSelectedDims(defaultDims);
    setFilters([]);
    setResult(null);
    setErrorMsg(null);
    void runQuery({ metricKey: metric.key, dims: defaultDims, flts: [], lim: limit, venv: virtualEnv });
  }

  function toggleDimension(dim: string) {
    setSelectedDims((prev) => (prev.includes(dim) ? prev.filter((d) => d !== dim) : [...prev, dim]));
  }

  function addFilter() {
    if (filterColumns.length === 0) {
      return;
    }
    const id = nextFilterId;
    setNextFilterId((n) => n + 1);
    setFilters((prev) => [...prev, { id, column: filterColumns[0], op: "=", value: "" }]);
  }

  async function saveCard() {
    if (!selectedMetric || !cardTitle.trim()) {
      return;
    }
    setSavingCard(true);
    setErrorMsg(null);
    try {
      const activeFlts = filters.filter((f) => f.column.trim() && f.value.trim());
      const res = await fetch("/api/dashboards", {
        method: "POST",
        headers: jsonHeaders(),
        body: JSON.stringify({
          title: cardTitle.trim(),
          metric_key: selectedMetric.key,
          dimensions: selectedDims,
          filters: activeFlts.map((f) => ({ column: f.column, op: f.op, value: f.value })),
          chart_type: chartType,
          limit,
        }),
      });
      const data = (await res.json()) as { card?: DashboardCardRecord; error?: string; reason?: string };
      if (!res.ok || !data.card) {
        setErrorMsg(data.error || data.reason || `Failed saving card (${res.status})`);
        return;
      }
      setDashboards((prev) => [data.card!, ...prev]);
      setCardTitle("");
      try {
        router.reload({ only: ["dashboards"] });
      } catch {
        // Standalone test render without active Inertia router
      }
    } catch (err) {
      setErrorMsg(err instanceof Error ? err.message : "Failed saving dashboard card");
    } finally {
      setSavingCard(false);
    }
  }

  async function deleteCard(id: string) {
    setDeletingId(id);
    setErrorMsg(null);
    try {
      const res = await fetch(`/api/dashboards/${encodeURIComponent(id)}/delete`, {
        method: "POST",
        headers: jsonHeaders(),
        body: JSON.stringify({}),
      });
      if (!res.ok) {
        setErrorMsg(`Failed deleting card (${res.status})`);
        return;
      }
      setDashboards((prev) => prev.filter((c) => c.id !== id));
      try {
        router.reload({ only: ["dashboards"] });
      } catch {
        // Standalone test render without active Inertia router
      }
    } finally {
      setDeletingId(null);
    }
  }

  function loadAndRunCard(card: DashboardCardRecord) {
    const parsedFilters = parseSavedFilters(card.filters_json, nextFilterId);
    if (parsedFilters.length > 0) {
      setNextFilterId((n) => n + parsedFilters.length);
    }
    const mode = CHART_MODES.some((m) => m.id === card.chart_type) ? (card.chart_type as ChartMode) : "bar";
    setSelectedKey(card.metric_key);
    setSelectedDims(card.dimensions);
    setFilters(parsedFilters);
    setChartType(mode);
    setLimit(card.limit);
    void runQuery({
      metricKey: card.metric_key,
      dims: card.dimensions,
      flts: parsedFilters,
      lim: card.limit,
      venv: virtualEnv,
    });
  }

  return (
    <ControlShell shared={props} activeRoute="metrics" virtualEnv={virtualEnv}>
      <div className="space-y-5">
        <div className="flex flex-wrap items-center justify-between gap-3">
          <div>
            <h1 className="text-xl font-bold text-white">Governed Metrics &amp; BI Studio</h1>
            <p className="text-xs text-slate-400">
              Certified semantic metrics with compile-time allowlists, Virtual Environment isolation, and FERPA/k-anonymity suppression (policy k &ge; {props.policy_min_group_size}).
            </p>
          </div>
          <div className="flex flex-wrap items-center gap-2">
            <OpenInDanaBookButton metricKey={selectedMetric?.key} />
            {danabookHref ? (
              <a
                href={danabookHref}
                target="_blank"
                rel="noreferrer"
                className="rounded-lg border border-sky-700/70 bg-sky-950/50 px-3 py-1.5 text-xs font-medium text-sky-300 hover:bg-sky-900/50"
              >
                DanaBook Link &rarr;
              </a>
            ) : null}
          </div>
        </div>

        {props.metrics.length === 0 ? (
          <div className="rounded-2xl border border-slate-800 bg-[#121a24] p-6 text-sm text-slate-300">
            <div className="font-semibold text-white">No governed metrics defined yet</div>
            <p className="mt-1 text-xs text-slate-400">
              Add a <code className="text-sky-300">[metric.*]</code> section to <code className="text-sky-300">danaflow.toml</code> to unlock interactive zero-cost BI charts and certified MCP metric queries.
            </p>
          </div>
        ) : (
          <div className="grid gap-5 lg:grid-cols-[290px,1fr]">
            {/* Metric Catalog Sidebar */}
            <aside className="rounded-2xl border border-slate-800 bg-[#121a24] p-4">
              <div className="flex items-center justify-between">
                <h2 className="text-sm font-semibold text-white">Metric Catalog ({props.metrics.length})</h2>
              </div>
              <input
                type="search"
                aria-label="Search metrics"
                value={search}
                onChange={(e) => setSearch(e.target.value)}
                placeholder="Search metrics..."
                className="mt-3 w-full rounded-lg border border-slate-700 bg-[#0e151e] px-2.5 py-1.5 text-xs text-slate-100 placeholder:text-slate-500 focus:border-sky-500 focus:outline-none"
              />
              <div className="mt-3 space-y-2">
                {filteredCatalog.map((m) => {
                  const active = m.key === selectedMetric?.key;
                  return (
                    <button
                      key={m.key}
                      type="button"
                      onClick={() => selectMetric(m)}
                      className={`w-full rounded-xl border p-3 text-left transition ${
                        active
                          ? "border-sky-500/70 bg-sky-950/40"
                          : "border-slate-800 bg-[#0e151e] hover:border-slate-700"
                      }`}
                    >
                      <div className="flex items-center justify-between gap-2">
                        <span className="text-xs font-semibold text-white">{m.label}</span>
                        {m.certified ? (
                          <span className="rounded bg-emerald-950/70 px-1.5 py-0.5 text-[10px] font-medium text-emerald-300 border border-emerald-700/60">
                            Certified
                          </span>
                        ) : null}
                      </div>
                      <div className="mt-0.5 font-mono text-[11px] text-sky-300">{m.key}</div>
                      <div className="mt-1.5 flex flex-wrap gap-1 text-[10px]">
                        <span className="rounded bg-slate-800 px-1.5 py-0.5 text-slate-300">
                          {m.asset} &middot; {m.measure}
                        </span>
                        {m.effective_min_group_size > 0 ? (
                          <span className="rounded bg-amber-950/60 border border-amber-700/50 px-1.5 py-0.5 font-mono text-amber-300">
                            k &ge; {m.effective_min_group_size}
                          </span>
                        ) : null}
                        {m.privacy_tags.map((t) => (
                          <span
                            key={t}
                            className="rounded bg-rose-950/60 border border-rose-700/50 px-1.5 py-0.5 font-mono text-rose-300"
                          >
                            {t}
                          </span>
                        ))}
                      </div>
                    </button>
                  );
                })}
              </div>
            </aside>

            {/* Query Builder + Visualization + Saved Cards */}
            <div className="space-y-5">
              <section className="rounded-2xl border border-slate-800 bg-[#121a24] p-4 space-y-4">
                <div className="grid gap-3 md:grid-cols-4">
                  <label className="block text-xs">
                    <span className="text-slate-400">Active Metric</span>
                    <select
                      aria-label="Metric"
                      value={selectedMetric?.key ?? ""}
                      onChange={(e) => {
                        const found = props.metrics.find((m) => m.key === e.target.value);
                        if (found) {
                          selectMetric(found);
                        }
                      }}
                      className="mt-1 w-full rounded-lg border border-slate-700 bg-[#0e151e] px-2.5 py-1.5 text-xs text-slate-100"
                    >
                      {props.metrics.map((m) => (
                        <option key={m.key} value={m.key}>
                          {m.label} ({m.key})
                        </option>
                      ))}
                    </select>
                  </label>

                  <label className="block text-xs">
                    <span className="text-slate-400">Virtual Environment</span>
                    <select
                      aria-label="Virtual Environment"
                      value={virtualEnv}
                      onChange={(e) => setVirtualEnv(e.target.value)}
                      className="mt-1 w-full rounded-lg border border-slate-700 bg-[#0e151e] px-2.5 py-1.5 font-mono text-xs text-slate-100"
                    >
                      {venvOptions.map((v) => (
                        <option key={v} value={v}>
                          {v}
                        </option>
                      ))}
                    </select>
                  </label>

                  <label className="block text-xs">
                    <span className="text-slate-400">Row Limit</span>
                    <input
                      type="number"
                      aria-label="Row Limit"
                      min={1}
                      max={500}
                      value={limit}
                      onChange={(e) => setLimit(Math.max(1, Math.min(500, Number(e.target.value) || 100)))}
                      className="mt-1 w-full rounded-lg border border-slate-700 bg-[#0e151e] px-2.5 py-1.5 font-mono text-xs text-slate-100"
                    />
                  </label>

                  <div className="text-xs">
                    <span className="text-slate-400">Chart Mode</span>
                    <div className="mt-1 flex rounded-lg border border-slate-700 bg-[#0e151e] p-0.5">
                      {CHART_MODES.map((mode) => (
                        <button
                          key={mode.id}
                          type="button"
                          aria-pressed={chartType === mode.id}
                          onClick={() => setChartType(mode.id)}
                          className={`flex-1 rounded-md px-2 py-1 text-[11px] font-medium ${
                            chartType === mode.id
                              ? "bg-sky-600 text-white"
                              : "text-slate-400 hover:text-slate-200"
                          }`}
                        >
                          {mode.label}
                        </button>
                      ))}
                    </div>
                  </div>
                </div>

                {/* Dimensions */}
                <div className="text-xs">
                  <span className="text-slate-400">Group By Dimensions (allowlisted)</span>
                  <div className="mt-1.5 flex flex-wrap gap-1.5">
                    {selectedMetric && selectedMetric.dimensions.length > 0 ? (
                      selectedMetric.dimensions.map((d) => {
                        const active = selectedDims.includes(d);
                        return (
                          <button
                            key={d}
                            type="button"
                            aria-pressed={active}
                            onClick={() => toggleDimension(d)}
                            className={`rounded-lg border px-2.5 py-1 font-mono text-xs ${
                              active
                                ? "border-sky-500 bg-sky-950/60 text-sky-200"
                                : "border-slate-700 bg-[#0e151e] text-slate-400 hover:text-slate-200"
                            }`}
                          >
                            {d}
                          </button>
                        );
                      })
                    ) : (
                      <span className="text-slate-500">Aggregate total only</span>
                    )}
                  </div>
                </div>

                {/* Filters */}
                <div className="space-y-2 text-xs">
                  <div className="flex items-center justify-between">
                    <span className="text-slate-400">Filters</span>
                    <button
                      type="button"
                      disabled={filterColumns.length === 0}
                      onClick={addFilter}
                      className="rounded-lg border border-slate-700 px-2 py-1 text-[11px] font-medium text-slate-200 hover:bg-slate-800 disabled:opacity-40"
                    >
                      + Add Filter
                    </button>
                  </div>
                  {filters.map((flt) => (
                    <div key={flt.id} className="grid gap-2 sm:grid-cols-[1fr,100px,1fr,auto]">
                      <select
                        aria-label="Filter column"
                        value={flt.column}
                        onChange={(e) =>
                          setFilters((prev) =>
                            prev.map((x) => (x.id === flt.id ? { ...x, column: e.target.value } : x)),
                          )
                        }
                        className="rounded-lg border border-slate-700 bg-[#0e151e] px-2 py-1 font-mono text-xs text-slate-100"
                      >
                        {filterColumns.map((col) => (
                          <option key={col} value={col}>
                            {col}
                          </option>
                        ))}
                      </select>
                      <select
                        aria-label="Filter operator"
                        value={flt.op}
                        onChange={(e) =>
                          setFilters((prev) =>
                            prev.map((x) => (x.id === flt.id ? { ...x, op: e.target.value as FilterOp } : x)),
                          )
                        }
                        className="rounded-lg border border-slate-700 bg-[#0e151e] px-2 py-1 font-mono text-xs text-slate-100"
                      >
                        {FILTER_OPS.map((op) => (
                          <option key={op} value={op}>
                            {op}
                          </option>
                        ))}
                      </select>
                      <input
                        type="text"
                        aria-label="Filter value"
                        value={flt.value}
                        placeholder="Value..."
                        onChange={(e) =>
                          setFilters((prev) =>
                            prev.map((x) => (x.id === flt.id ? { ...x, value: e.target.value } : x)),
                          )
                        }
                        className="rounded-lg border border-slate-700 bg-[#0e151e] px-2 py-1 font-mono text-xs text-slate-100"
                      />
                      <button
                        type="button"
                        onClick={() => setFilters((prev) => prev.filter((x) => x.id !== flt.id))}
                        className="rounded-lg border border-slate-700 px-2 py-1 text-slate-400 hover:text-rose-300"
                      >
                        Remove
                      </button>
                    </div>
                  ))}
                </div>

                {/* Action Row & Save Card */}
                <div className="flex flex-wrap items-center justify-between gap-3 border-t border-slate-800 pt-3">
                  <button
                    type="button"
                    disabled={loading}
                    onClick={() => void runQuery()}
                    className="rounded-xl bg-sky-600 px-4 py-2 text-xs font-semibold text-white hover:bg-sky-500 disabled:opacity-50"
                  >
                    {loading ? "Running..." : "Run Governed Query"}
                  </button>

                  <div className="flex flex-wrap items-center gap-2">
                    <input
                      type="text"
                      aria-label="Dashboard card title"
                      value={cardTitle}
                      onChange={(e) => setCardTitle(e.target.value)}
                      placeholder="Card title to save..."
                      className="rounded-lg border border-slate-700 bg-[#0e151e] px-2.5 py-1.5 text-xs text-slate-100 placeholder:text-slate-500"
                    />
                    <button
                      type="button"
                      disabled={savingCard || !cardTitle.trim()}
                      onClick={() => void saveCard()}
                      className="rounded-xl border border-emerald-700/80 bg-emerald-950/60 px-3 py-1.5 text-xs font-medium text-emerald-300 hover:bg-emerald-900/60 disabled:opacity-40"
                    >
                      {savingCard ? "Saving..." : "Save Card"}
                    </button>
                  </div>
                </div>
              </section>

              {errorMsg ? (
                <div role="alert" className="rounded-xl border border-rose-700/70 bg-rose-950/50 p-3 text-xs text-rose-200">
                  {errorMsg}
                </div>
              ) : null}

              {/* Governance Banner & Results Canvas */}
              {result ? (
                <section className="rounded-2xl border border-slate-800 bg-[#121a24] p-4 space-y-4">
                  <div className="flex flex-wrap items-center justify-between gap-2">
                    <div>
                      <h2 className="text-sm font-semibold text-white">
                        {result.label}{" "}
                        <span className="font-mono text-xs text-slate-400">({result.relation})</span>
                      </h2>
                      <div className="mt-0.5 text-[11px] text-slate-400">
                        Dialect: <span className="font-mono text-slate-200">{result.dialect}</span> &middot;{" "}
                        {result.min_group_size_enforced > 0
                          ? `Enforced HAVING COUNT(*) >= ${result.min_group_size_enforced}`
                          : "No group size threshold"}
                      </div>
                    </div>
                    <button
                      type="button"
                      onClick={() => setShowSql((v) => !v)}
                      className="rounded-lg border border-slate-700 px-2.5 py-1 text-xs text-slate-300 hover:bg-slate-800"
                    >
                      {showSql ? "Hide Compiled SQL" : "Show Compiled SQL"}
                    </button>
                  </div>

                  {result.suppressed_groups > 0 ? (
                    <div
                      role="status"
                      data-testid="suppression-banner"
                      className="rounded-xl border border-amber-600/60 bg-amber-950/40 px-3.5 py-2.5 text-xs text-amber-200"
                    >
                      <strong>FERPA / k-Anonymity Suppression Active:</strong>{" "}
                      {result.suppressed_groups} cohort(s) suppressed (&lt; {result.min_group_size_enforced} rows per group).
                    </div>
                  ) : null}

                  {showSql ? (
                    <pre className="overflow-x-auto rounded-xl border border-slate-800 bg-slate-950/90 p-3 font-mono text-xs text-sky-300">
                      {result.compiled_sql}
                    </pre>
                  ) : null}

                  <div>
                    {chartType === "bar" ? <MetricBarChart result={result} /> : null}
                    {chartType === "line" ? <MetricLineChart result={result} /> : null}
                    {chartType === "kpi" ? <MetricKpiView result={result} /> : null}
                    {chartType === "table" ? <MetricTableView result={result} /> : null}
                  </div>
                </section>
              ) : null}

              {/* Saved Governed Dashboard Cards */}
              <section className="rounded-2xl border border-slate-800 bg-[#121a24] p-4">
                <h2 className="text-sm font-semibold text-white">
                  Saved Governed Dashboard Cards ({dashboards.length})
                </h2>
                <div className="mt-3 grid gap-3 md:grid-cols-2">
                  {dashboards.length === 0 ? (
                    <div className="text-xs text-slate-400">
                      No saved dashboard cards yet. Run a metric query above and click Save Card.
                    </div>
                  ) : (
                    dashboards.map((card) => (
                      <div key={card.id} className="rounded-xl border border-slate-800 bg-[#0e151e] p-3.5 text-xs">
                        <div className="flex items-start justify-between gap-2">
                          <div>
                            <div className="font-semibold text-white">{card.title}</div>
                            <div className="mt-0.5 font-mono text-[11px] text-sky-300">
                              {card.metric_key} &middot; {card.chart_type}
                            </div>
                          </div>
                          <span className="rounded bg-slate-800 px-1.5 py-0.5 font-mono text-[10px] text-slate-300">
                            limit {card.limit}
                          </span>
                        </div>
                        <div className="mt-2 flex flex-wrap gap-1 text-[10px]">
                          {card.dimensions.length > 0 ? (
                            card.dimensions.map((d) => (
                              <span key={d} className="rounded bg-slate-900 border border-slate-800 px-1.5 py-0.5 font-mono text-slate-300">
                                by {d}
                              </span>
                            ))
                          ) : (
                            <span className="text-slate-500">Overall total</span>
                          )}
                        </div>
                        <div className="mt-3 flex items-center gap-2">
                          <button
                            type="button"
                            onClick={() => loadAndRunCard(card)}
                            className="rounded-lg border border-sky-700/70 bg-sky-950/40 px-2.5 py-1 text-[11px] font-medium text-sky-300 hover:bg-sky-900/50"
                          >
                            Load &amp; Run
                          </button>
                          <button
                            type="button"
                            disabled={deletingId === card.id}
                            onClick={() => void deleteCard(card.id)}
                            className="rounded-lg border border-slate-700 px-2.5 py-1 text-[11px] text-slate-400 hover:text-rose-300 disabled:opacity-50"
                          >
                            {deletingId === card.id ? "Deleting..." : "Delete"}
                          </button>
                        </div>
                      </div>
                    ))
                  )}
                </div>
              </section>
            </div>
          </div>
        )}
      </div>
    </ControlShell>
  );
}
