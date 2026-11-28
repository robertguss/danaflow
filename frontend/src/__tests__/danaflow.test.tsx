import { cleanup, fireEvent, render, screen, waitFor } from "@testing-library/react";
import { afterEach, describe, expect, it, vi } from "vitest";
import type { ReactNode } from "react";
import AssetDetail from "../pages/AssetDetail";
import AssetGraph from "../pages/AssetGraph";
import GovernanceAudit from "../pages/GovernanceAudit";
import Login from "../pages/Login";
import MetricsStudio from "../pages/MetricsStudio";
import RunsTimeline from "../pages/RunsTimeline";
import SchedulesSensors from "../pages/SchedulesSensors";
import type {
  AssetDetailPageProps,
  AssetGraphPageProps,
  GovernanceAuditPageProps,
  LoginPageProps,
  MetricsStudioPageProps,
  RunsTimelinePageProps,
  SchedulesSensorsPageProps,
  SharedProps,
} from "../arvo.gen";

vi.mock("@inertiajs/react", () => ({
  Link: ({ href, children, className }: { href: string; children: ReactNode; className?: string }) => (
    <a href={href} className={className}>
      {children}
    </a>
  ),
  router: {
    reload: vi.fn(),
    post: vi.fn(),
    get: vi.fn(),
  },
}));

const sharedBase: SharedProps = {
  app_name: "DanaFlow",
  auth_required: false,
  authenticated: true,
  env_name: "local",
  errors: {},
  flash: { alert: null, notice: null },
  mcp_url: "http://127.0.0.1:8095/mcp",
  project_name: "academy-lake",
  user: {
    display_name: "Local Operator",
    email: "local@danaflow.dev",
    id: "local",
    mode: "local",
    role: "admin",
  },
  version: "0.1.0",
};

const sampleAsset = {
  code_hash: "abc123",
  columns_json: "[]",
  deps: [],
  description: "Staged student enrollments",
  diagnostics: [],
  explain_text: "pushdown SQL ok",
  fp8: "1a2b3c4d",
  group: "staging",
  k_anonymity_cleared: true,
  key: "stg_enrollments",
  kind_tag: "sql",
  last_materialized_at: "2026-11-28T00:00:00Z",
  last_run_id: "run_000001",
  materialization: "table",
  owner: "data-eng",
  partitions: "term",
  plan_fingerprint: "1a2b3c4d5e6f",
  policy_ok: true,
  privacy_tags: ["pii", "ferpa"],
  pushdown_summary: "SQLite Virtual Env Table",
  schedule: "30 20 * * *",
  source_path: "sql/stg_enrollments.sql",
  staleness: "fresh",
  staleness_reason: "up to date",
  target_table: "stg_enrollments",
  updated_at: "2026-11-28T00:00:00Z",
};

const sampleWorld = {
  bindings_json: "[]",
  created_at: "2026-11-28T00:00:00Z",
  created_by: "local@danaflow.dev",
  diff_json: JSON.stringify([
    {
      asset_key: "stg_enrollments",
      before_rows: 45,
      after_rows: 52,
      delta_rows: 7,
      notes: "Stage table preview",
    },
  ]),
  env_name: "local",
  label: "Add GPA cohort",
  proposal_summary: null,
  run_id: "run_000002",
  status: "open",
  world_id: "wld_stage_1",
};

afterEach(() => {
  cleanup();
  vi.restoreAllMocks();
});

describe("DanaFlow Inertia pages", () => {
  it("renders AssetGraph, opens Connect AI MCP modal, and traces column lineage", async () => {
    const fetchMock = vi.fn().mockResolvedValue({
      ok: true,
      json: async () => ({
        blast_radius: {
          asset: "stg_enrollments",
          column: "gpa",
          impacted_assets: ["stg_enrollments", "retention_cohorts"],
          impacted_columns: ["stg_enrollments.gpa", "retention_cohorts.avg_gpa"],
        },
      }),
    });
    vi.stubGlobal("fetch", fetchMock);

    const props: AssetGraphPageProps = {
      ...sharedBase,
      active_envs: [],
      assets: [sampleAsset],
      columns_by_asset: {
        stg_enrollments: [{ name: "gpa", schema_name: "Stg", tags: ["ferpa"], ty: "Float" }],
      },
      edges: [],
      mermaid: "flowchart LR\n  stg_enrollments",
      open_worlds: [sampleWorld],
      recent_runs: [],
      virtual_env: "prod",
    };

    render(<AssetGraph {...props} />);
    expect(screen.getByText("academy-lake Control Plane")).toBeTruthy();

    fireEvent.click(screen.getByText("Connect AI"));
    expect(screen.getByText("Connect Coding Agents (MCP 2025-03-26)")).toBeTruthy();
    fireEvent.click(screen.getByText("Close"));

    fireEvent.click(screen.getByText("gpa [ferpa]"));
    await waitFor(() => {
      expect(screen.getByText(/Blast radius for stg_enrollments\.gpa/)).toBeTruthy();
    });
  });

  it("renders AssetDetail and selects missing partitions for backfill", async () => {
    const fetchMock = vi.fn().mockResolvedValue({ ok: true, json: async () => ({ runs: [] }) });
    vi.stubGlobal("fetch", fetchMock);

    const props: AssetDetailPageProps = {
      ...sharedBase,
      asset: sampleAsset,
      checks: [],
      columns: [{ name: "student_id", schema_name: "Stg", tags: ["pii"], ty: "Text" }],
      danabook_url: "http://127.0.0.1:8080/",
      edges: [],
      observations: [
        {
          advisory_alerts: [],
          artifacts: [],
          asset_key: "stg_enrollments",
          blocking_alerts: [],
          drift_psi_txt: "0.281",
          duration_ms: 42,
          key: "obs_1",
          null_rate_pct: 0,
          partition_key: null,
          quarantine_rows: 0,
          recorded_at: "2026-11-28T00:00:00Z",
          row_count: 120,
          run_id: "run_000001",
          schema_hash: "abc123",
          seq: 1,
        },
      ],
      partition_keys_defined: ["2026SP", "2026FA"],
      partitions: [
        {
          asset_key: "stg_enrollments",
          fingerprint: "1a2b",
          key: "p1",
          last_run_id: "r1",
          partition_key: "2026SP",
          row_count: 22,
          status: "materialized",
          updated_at: "2026-11-28T00:00:00Z",
        },
      ],
      recent_steps: [],
    };

    render(<AssetDetail {...props} />);
    expect(screen.getByText("PSI 0.281")).toBeTruthy();
    const dbLink = screen.getByText("Open in DanaBook") as HTMLAnchorElement;
    expect(dbLink.getAttribute("href")).toContain(
      "http://127.0.0.1:8080/explorer?asset=stg_enrollments",
    );
    expect(dbLink.getAttribute("href")).toContain("from=danaflow");
    fireEvent.click(screen.getByText("Select Missing"));
    fireEvent.click(screen.getByText("Backfill Selected (1)"));
    await waitFor(() => {
      expect(fetchMock).toHaveBeenCalledWith(
        "/api/backfill",
        expect.objectContaining({ method: "POST" }),
      );
    });
  });

  it("renders RunsTimeline, opens StageDiffDrawer, and triggers Promote to prod", async () => {
    const fetchMock = vi.fn().mockResolvedValue({
      ok: true,
      json: async () => ({
        diffs: [
          {
            asset_key: "stg_enrollments",
            before_rows: 45,
            after_rows: 60,
            delta_rows: 15,
            added_columns: ["risk_band"],
            removed_columns: ["legacy_flag"],
            fanout_warning: true,
            notes: ["row count surged +33% (45 -> 60)"],
          },
        ],
      }),
    });
    vi.stubGlobal("fetch", fetchMock);

    const props: RunsTimelinePageProps = {
      ...sharedBase,
      checks: [],
      runs: [
        {
          duration_ms: 120,
          env_name: "local",
          finished_at: "2026-11-28T00:00:01Z",
          id: "run_000002",
          mode: "stage",
          partition_key: null,
          pid_epoch: "1",
          selected_assets: ["stg_enrollments"],
          seq: 2,
          started_at: "2026-11-28T00:00:00Z",
          status: "succeeded",
          summary: "Stage preview",
          trigger: "ui",
          virtual_env: "prod",
          world_id: "wld_stage_1",
        },
      ],
      selected_run: null,
      steps: [],
      virtual_envs: [],
      worlds: [
        sampleWorld,
        {
          ...sampleWorld,
          world_id: "wld_landed_2",
          label: "Already landed world",
          status: "landed",
        },
      ],
    };

    render(<RunsTimeline {...props} />);
    fireEvent.click(screen.getByText("wld_stage_1"));
    await waitFor(() => {
      expect(screen.getByRole("dialog", { name: "Stage World Diff Inspector" })).toBeTruthy();
      expect(screen.getByText("FANOUT WARNING")).toBeTruthy();
      expect(screen.getByText("+risk_band")).toBeTruthy();
      expect(screen.getByText("-legacy_flag")).toBeTruthy();
      expect(screen.getByText("row count surged +33% (45 -> 60)")).toBeTruthy();
    });

    fireEvent.click(screen.getByText("Promote to prod"));
    await waitFor(() => {
      expect(fetchMock).toHaveBeenCalledWith(
        "/api/worlds/wld_stage_1/promote",
        expect.objectContaining({ method: "POST" }),
      );
    });

    fireEvent.click(screen.getByText("Close"));
    fireEvent.click(screen.getByText("wld_landed_2"));
    await waitFor(() => {
      const promoteBtn = screen.getByText("Promote to prod") as HTMLButtonElement;
      expect(promoteBtn.disabled).toBe(true);
    });
  });

  it("renders SchedulesSensors, GovernanceAudit, and Login cleanly", () => {
    const schedProps: SchedulesSensorsPageProps = {
      ...sharedBase,
      alerts: [],
      schedules: [
        {
          enabled: true,
          expr_or_kind: "30 20 * * *",
          key: "nightly_cohorts",
          kind: "cron",
          last_fired_at: null,
          last_status: "idle",
          name: "nightly_cohorts",
          next_fire_at: "2026-11-29T20:30:00Z",
          target_assets: ["retention_cohorts"],
          watermark: null,
        },
      ],
    };
    render(<SchedulesSensors {...schedProps} />);
    expect(screen.getByText("nightly_cohorts")).toBeTruthy();
    cleanup();

    const govProps: GovernanceAuditPageProps = {
      ...sharedBase,
      audit_feed: [],
      doctor_json: { ok: true },
      ledger_entries: 4,
      ledger_tip_hash: "deadbeef",
      ledger_verified: true,
      policy_text: "version 1\nmin_group_size 10",
      search_hits: [],
      search_query: "",
      virtual_envs: [],
    };
    render(<GovernanceAudit {...govProps} />);
    expect(screen.getByText("VERIFIED")).toBeTruthy();
    cleanup();

    const loginProps: LoginPageProps = {
      ...sharedBase,
      auth_required: true,
      default_email: "admin@danaflow.local",
    };
    render(<Login {...loginProps} />);
    expect(screen.getByText("Sign in")).toBeTruthy();
  });

  it("renders MetricsStudio, executes governed query with suppression banner & SVG chart, toggles SQL, and saves dashboard card", async () => {
    const fetchMock = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input);
      if (url === "/api/metrics/query" && init?.method === "POST") {
        return {
          ok: true,
          status: 200,
          json: async () => ({
            metric_key: "avg_gpa",
            label: "Average GPA",
            asset_key: "stg_enrollments",
            format: "decimal",
            relation: "prod.stg_enrollments",
            dialect: "postgres",
            dimensions: ["department"],
            min_group_size_enforced: 10,
            suppressed_groups: 2,
            privacy_tags: ["ferpa"],
            certified: true,
            compiled_sql:
              "SELECT department, AVG(gpa) AS metric_value, COUNT(*) AS group_size FROM prod.stg_enrollments GROUP BY department HAVING COUNT(*) >= 10 ORDER BY metric_value DESC LIMIT 100;",
            rows: [
              { department: "Biblical Studies", metric_value: 3.68, group_size: 14 },
              { department: "Systematic Theology", metric_value: 3.51, group_size: 12 },
            ],
          }),
        } as Response;
      }
      if (url === "/api/dashboards" && init?.method === "POST") {
        const body = JSON.parse(String(init.body ?? "{}")) as {
          title: string;
          metric_key: string;
          dimensions: string[];
          chart_type: string;
          limit: number;
        };
        return {
          ok: true,
          status: 201,
          json: async () => ({
            card: {
              id: "dash_000001_ab12ef",
              title: body.title,
              metric_key: body.metric_key,
              dimensions: body.dimensions,
              filters_json: "[]",
              chart_type: body.chart_type,
              limit: body.limit,
              created_by: "admin@danaflow.local",
              created_at: "2026-11-28T23:00:00Z",
            },
          }),
        } as Response;
      }
      return { ok: true, status: 200, json: async () => ({}) } as Response;
    });
    vi.stubGlobal("fetch", fetchMock);

    const metricsProps: MetricsStudioPageProps = {
      ...sharedBase,
      project_name: "academy-lake",
      active_env: "prod",
      policy_min_group_size: 10,
      danabook_url: "http://127.0.0.1:8080/",
      metrics: [
        {
          key: "avg_gpa",
          label: "Average GPA",
          asset: "stg_enrollments",
          measure: "avg",
          format: "decimal",
          dimensions: ["department", "term"],
          time_dimension: "term",
          min_group_size: 5,
          effective_min_group_size: 10,
          privacy_tags: ["ferpa"],
          certified: true,
        },
      ],
      dashboards: [],
      virtual_envs: [],
    };

    render(<MetricsStudio {...metricsProps} />);
    expect(screen.getByText("Governed Metrics & BI Studio")).toBeTruthy();

    fireEvent.click(screen.getByRole("button", { name: "Run Governed Query" }));

    await waitFor(() => {
      expect(screen.getByTestId("suppression-banner")).toBeTruthy();
    });
    expect(screen.getByTestId("suppression-banner").textContent).toContain("2 cohort(s) suppressed");
    expect(screen.getByRole("img", { name: /governed bar chart/i })).toBeTruthy();

    fireEvent.click(screen.getByRole("button", { name: "Show Compiled SQL" }));
    expect(screen.getByText(/SELECT department, AVG\(gpa\) AS metric_value/)).toBeTruthy();

    fireEvent.click(screen.getByRole("button", { name: "Line" }));
    expect(screen.getByRole("img", { name: /governed line chart/i })).toBeTruthy();
    fireEvent.click(screen.getByRole("button", { name: "KPI" }));
    expect(screen.getByText("Governance Summary")).toBeTruthy();
    fireEvent.click(screen.getByRole("button", { name: "Table" }));
    expect(screen.getByText("Biblical Studies")).toBeTruthy();
    fireEvent.click(screen.getByRole("button", { name: "Bar" }));

    fireEvent.change(screen.getByLabelText("Dashboard card title"), {
      target: { value: "Dean GPA Overview" },
    });
    fireEvent.click(screen.getByRole("button", { name: "Save Card" }));

    await waitFor(() => {
      expect(screen.getByText("Dean GPA Overview")).toBeTruthy();
    });
    expect(
      fetchMock.mock.calls.some(
        ([url, init]) => String(url) === "/api/dashboards" && (init as RequestInit)?.method === "POST",
      ),
    ).toBe(true);
  });
});
