interface SparklineCardProps {
  title: string;
  subtitle?: string;
  points: number[];
  unit?: string;
  accent?: "sky" | "emerald" | "amber" | "rose";
  latestBadge?: string | null;
}

const ACCENT_STROKE: Record<NonNullable<SparklineCardProps["accent"]>, string> = {
  sky: "#38bdf8",
  emerald: "#10b981",
  amber: "#f59e0b",
  rose: "#f43f5e",
};

export default function SparklineCard({
  title,
  subtitle,
  points,
  unit = "",
  accent = "sky",
  latestBadge,
}: SparklineCardProps) {
  const clean = points.length > 0 ? points : [0];
  const minVal = Math.min(...clean);
  const maxVal = Math.max(...clean);
  const latest = clean[clean.length - 1];
  const sorted = [...clean].sort((a, b) => a - b);
  const median = sorted[Math.floor(sorted.length / 2)];
  const span = Math.max(maxVal - minVal, 1);

  const width = 220;
  const height = 56;
  const coords = clean.map((v, i) => {
    const x = clean.length === 1 ? width / 2 : (i / (clean.length - 1)) * (width - 8) + 4;
    const y = height - 6 - ((v - minVal) / span) * (height - 14);
    return `${x.toFixed(1)},${y.toFixed(1)}`;
  });

  const stroke = ACCENT_STROKE[accent];

  return (
    <div className="rounded-xl border border-slate-800 bg-[#121a24] p-4">
      <div className="flex items-start justify-between gap-2">
        <div>
          <div className="text-xs font-semibold text-slate-200">{title}</div>
          {subtitle ? <div className="text-[11px] text-slate-400">{subtitle}</div> : null}
        </div>
        {latestBadge ? (
          <span className="rounded-md border border-slate-700 bg-slate-900 px-2 py-0.5 font-mono text-[11px] text-slate-200">
            {latestBadge}
          </span>
        ) : null}
      </div>

      <div className="mt-3 flex items-end justify-between gap-3">
        <div>
          <div className="font-mono text-xl font-bold text-white">
            {latest}
            {unit}
          </div>
          <div className="mt-0.5 font-mono text-[10px] text-slate-400">
            median {median}
            {unit} · min {minVal} · max {maxVal}
          </div>
        </div>
        <svg viewBox={`0 0 ${width} ${height}`} className="h-14 w-44 shrink-0 overflow-visible">
          <polyline
            fill="none"
            stroke={stroke}
            strokeWidth="2.2"
            strokeLinecap="round"
            strokeLinejoin="round"
            points={coords.join(" ")}
          />
        </svg>
      </div>
    </div>
  );
}
