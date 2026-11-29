import { cleanup, fireEvent, render, screen, waitFor } from "@testing-library/react";
import { afterEach, describe, expect, it, vi } from "vitest";
import type { ReactNode } from "react";
import AssetDetail from "../pages/AssetDetail";
import AssetGraph from "../pages/AssetGraph";
import ContractsStudio from "../pages/ContractsStudio";
import CopilotStudio from "../pages/CopilotStudio";
import GovernanceAudit from "../pages/GovernanceAudit";
import Login from "../pages/Login";
import MetricsStudio from "../pages/MetricsStudio";
import RunsTimeline from "../pages/RunsTimeline";
import SchedulesSensors from "../pages/SchedulesSensors";
import SourcesStudio from "../pages/SourcesStudio";
import type {
  AssetDetailPageProps,
  AssetGraphPageProps,
  ContractsStudioPageProps,
  CopilotStudioPageProps,
  GovernanceAuditPageProps,
  LoginPageProps,
  MetricsStudioPageProps,
  RunsTimelinePageProps,
  SchedulesSensorsPageProps,
  SharedProps,
  SourcesStudioPageProps,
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
    scopes: ["*"],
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
    expect(screen.getByText(/35 RBAC-governed tools/)).toBeTruthy();
    fireEvent.click(screen.getByText("Close"));

    fireEvent.click(screen.getByText("gpa [ferpa]"));
    await waitFor(() => {
      expect(screen.getByText(/Blast radius for stg_enrollments\.gpa/)).toBeTruthy();
    });
  });

  it("renders AssetDetail, selects missing partitions for backfill, and exports Parquet", async () => {
    const fetchMock = vi.fn().mockImplementation(async (url: string) => {
      if (url.includes("/export-parquet")) {
        return {
          ok: true,
          json: async () => ({
            ok: true,
            output: ".danaflow/exports/stg_enrollments.parquet",
            row_count: 120,
            size_bytes: 2048,
          }),
        };
      }
      return { ok: true, json: async () => ({ runs: [] }) };
    });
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
    expect(screen.getByRole("button", { name: "Open in DanaBook" })).toBeTruthy();
    const dbLink = screen.getByText("DanaBook Link ↗") as HTMLAnchorElement;
    expect(dbLink.getAttribute("href")).toContain(
      "http://127.0.0.1:8080/explorer?asset=stg_enrollments",
    );
    expect(dbLink.getAttribute("href")).toContain("from=danaflow");
    fireEvent.click(screen.getByText("Export Parquet"));
    await waitFor(() => {
      expect(
        screen.getByText(
          "Exported Parquet -> .danaflow/exports/stg_enrollments.parquet (120 rows, 2048 B)",
        ),
      ).toBeTruthy();
    });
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
      api_tokens: [
        {
          created_at: "2026-11-29T00:00:00Z",
          expires_at: null,
          id: "tok_seed1",
          last_used_at: null,
          name: "ci-runner",
          prefix: "df_live",
          revoked_at: null,
          role: "analyst",
          scopes: ["assets:read", "metrics:query"],
          user_id: "usr_admin",
        },
      ],
      audit_feed: [],
      bridge_proposals: [
        {
          asset_key: "cohort_summary",
          cell_id: "c_mart",
          description: "Cohort rollup from DanaBook",
          id: "prop_000001_ab",
          kind: "sql",
          notebook_id: "nb_demo",
          notebook_title: "Academy Exploration",
          proposed_at: "2026-11-29T00:00:00Z",
          proposed_by: "analyst@acme.io",
          review_note: null,
          reviewed_at: null,
          reviewed_by: null,
          schedule: "0 6 * * *",
          source_code: "SELECT term, COUNT(*) AS n FROM prod.stg_enrollments GROUP BY term;",
          source_danabook_url: "/notebooks/nb_demo",
          status: "pending",
          suggested_path: "assets/promoted/cohort_summary.sql",
          tags: ["aggregate"],
          title: "Cohort Summary",
          written_files_json: "[]",
        },
      ],
      doctor_json: { ok: true },
      ledger_entries: 4,
      ledger_tip_hash: "deadbeef",
      ledger_verified: true,
      policy_text: "version 1\nmin_group_size 10",
      role_policies: [
        {
          role: "viewer",
          min_group_size: 10,
          allow_tags: ["public"],
          allow_console_tags: ["public"],
          allow_export_paths: [],
          forbid_repl_sensitive: true,
          forbid_manual_declassify: true,
          scopes: ["assets:read"],
          dana_policy: "version 1\nmin_group_size 10\n",
        },
        {
          role: "analyst",
          min_group_size: 10,
          allow_tags: ["public", "aggregate"],
          allow_console_tags: ["public", "aggregate"],
          allow_export_paths: ["exports/**"],
          forbid_repl_sensitive: true,
          forbid_manual_declassify: true,
          scopes: ["assets:read", "metrics:query"],
          dana_policy: "version 1\nmin_group_size 10\nallow console tags [public, aggregate]\n",
        },
      ],
      search_hits: [],
      search_query: "",
      users: [
        {
          active: true,
          auth_provider: "local",
          created_at: "2026-11-29T00:00:00Z",
          display_name: "Admin User",
          email: "admin@danaflow.local",
          id: "usr_admin",
          last_login_at: null,
          role: "admin",
        },
      ],
      virtual_envs: [],
    };
    render(<GovernanceAudit {...govProps} />);
    expect(screen.getByText("VERIFIED")).toBeTruthy();
    expect(screen.getByText("Admin User")).toBeTruthy();
    expect(screen.getByText("ci-runner")).toBeTruthy();
    expect(screen.getByText("cohort_summary")).toBeTruthy();
    expect(screen.getByRole("button", { name: "Accept Promotion" })).toBeTruthy();
    fireEvent.click(screen.getByRole("button", { name: "analyst" }));
    expect(screen.getByText(/allow console tags \[public, aggregate\]/)).toBeTruthy();
    cleanup();

    const loginProps: LoginPageProps = {
      ...sharedBase,
      auth_required: true,
      default_email: "admin@danaflow.local",
      oidc_enabled: true,
      oidc_provider: "Google",
    };
    render(<Login {...loginProps} />);
    expect(screen.getByText("Sign in")).toBeTruthy();
    expect(screen.getByText("Sign in with Google")).toBeTruthy();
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

  it("renders SourcesStudio, triggers Sync Now, displays drift stats, and opens Quarantine Inspector", async () => {
    const fetchMock = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input);
      if (url === "/api/sources/raw_scholarships/sync" && init?.method === "POST") {
        return {
          ok: true,
          status: 200,
          json: async () => ({
            ok: true,
            source_key: "raw_scholarships",
            connector: "file",
            relation: "raw_scholarships",
            quarantine_relation: "raw_scholarships__quarantine",
            rows_loaded: 5,
            quarantine_rows: 1,
            state: {
              source_key: "raw_scholarships",
              connector: "file",
              target_relation: "raw_scholarships",
              quarantine_relation: "raw_scholarships__quarantine",
              watermark: null,
              schema_json: JSON.stringify({
                scholarship_id: "text",
                student_id: "text",
                term: "text",
                amount: "float",
              }),
              last_drift_events_json: JSON.stringify([
                {
                  kind: "type_mismatch",
                  column: "amount",
                  detail: "quarantined invalid float on 'amount'",
                },
              ]),
              last_rows_loaded: 5,
              last_quarantine_rows: 1,
              total_quarantine_rows: 1,
              last_sync_status: "succeeded",
              last_error: null,
              last_run_id: "sync_1",
              last_synced_at: "2026-11-29T01:05:00Z",
              updated_at: "2026-11-29T01:05:00Z",
            },
          }),
        } as Response;
      }
      if (url.startsWith("/api/sources/raw_scholarships/quarantine")) {
        return {
          ok: true,
          status: 200,
          json: async () => ({
            source_key: "raw_scholarships",
            quarantine_relation: "raw_scholarships__quarantine",
            dialect: "sqlite",
            rows: [
              {
                _df_source_key: "raw_scholarships",
                _df_run_id: "sync_1",
                _df_ingested_at: "2026-11-29T01:05:00Z",
                _df_quarantine_reason: "type_mismatch:amount:expected_float",
                _df_raw_payload: JSON.stringify({ scholarship_id: "S-999", amount: "TBD" }),
              },
            ],
          }),
        } as Response;
      }
      return { ok: true, status: 200, json: async () => ({}) } as Response;
    });
    vi.stubGlobal("fetch", fetchMock);

    const sourcesProps: SourcesStudioPageProps = {
      ...sharedBase,
      project_name: "academy-lake",
      active_env: "prod",
      sources: [
        {
          key: "raw_scholarships",
          connector: "file",
          description: "Scholarship awards CSV with schema drift quarantine",
          owner: "data-eng",
          group: "ingest",
          format: "csv",
          pagination: "none",
          write_mode: "replace",
          primary_key: null,
          cursor_field: null,
          drift_policy: "quarantine",
          target_table: "raw_scholarships",
          quarantine_table: "raw_scholarships__quarantine",
          schedule: null,
          tags: ["financial-aid"],
          declared_schema_json: JSON.stringify({
            scholarship_id: "text",
            student_id: "text",
            term: "text",
            amount: "float",
          }),
          state: null,
        },
      ],
    };

    render(<SourcesStudio {...sourcesProps} />);
    expect(screen.getByText(/Declarative Ingestion & Schema Drift Studio/)).toBeTruthy();
    expect(screen.getByRole("heading", { name: "raw_scholarships" })).toBeTruthy();

    fireEvent.click(screen.getByRole("button", { name: "Sync Now" }));
    await waitFor(() => {
      expect(screen.getByText(/Synced raw_scholarships -> raw_scholarships: 5 loaded, 1 quarantined/)).toBeTruthy();
    });
    expect(screen.getByText("Recent Schema Drift Events")).toBeTruthy();

    fireEvent.click(screen.getByRole("button", { name: "Inspect Quarantine" }));
    await waitFor(() => {
      expect(screen.getByTestId("quarantine-inspector")).toBeTruthy();
    });
    expect(screen.getByText("type_mismatch:amount:expected_float")).toBeTruthy();
    expect(screen.getByText(/\{"scholarship_id":"S-999","amount":"TBD"\}/)).toBeTruthy();
  });

  it("runs PR Data Impact & Metric Diff from RunsTimeline, renders breaking/FERPA deltas, and toggles Markdown", async () => {
    const fetchMock = vi.fn().mockResolvedValue({
      ok: true,
      json: async () => ({
        project_name: "academy-lake",
        base_env: "prod",
        head_env: "pr_42",
        run_id: "run_000009",
        world_id: "wld_pr_42",
        status: "fail",
        exit_code: 1,
        changed_files: ["sql/stg_enrollments.sql"],
        selected_assets: ["stg_enrollments", "retention_cohorts"],
        asset_diffs: [
          {
            asset_key: "stg_enrollments",
            mode: "table",
            before_rows: 36,
            after_rows: 36,
            delta_rows: 0,
            before_columns: ["student_id", "course_id", "gpa"],
            after_columns: ["student_id", "risk_band", "gpa"],
            added_columns: ["risk_band"],
            removed_columns: ["course_id"],
            fanout_warning: false,
            notes: ["course_id dropped"],
          },
        ],
        metric_diffs: [
          {
            metric_key: "avg_gpa",
            label: "Average GPA",
            asset_key: "stg_enrollments",
            format: "decimal",
            base_value: 3.1,
            head_value: 3.25,
            delta: 0.15,
            delta_pct: 4.8387,
            base_group_size: 36,
            head_group_size: 8,
            base_suppressed_groups: 0,
            head_suppressed_groups: 1,
            min_group_size_enforced: 10,
            ferpa_regression: true,
            status: "ferpa_regression",
            note: "suppressed below k-anonymity floor",
          },
        ],
        breaking_changes: [
          "Breaking schema removal on asset 'stg_enrollments': removed column(s) [course_id]",
          "FERPA k-anonymity regression on metric 'avg_gpa': suppressed groups 0 -> 1 (min k=10)",
        ],
        warnings: [],
        failed_steps: [],
        quarantine_total: 0,
        ledger_verified: true,
        ledger_tip_hash: "blake3_deadbeef1234567890abcdef",
        ledger_entries: 18,
        markdown: "## DanaFlow PR Impact\n- `avg_gpa`: +0.15\n- Proof: `blake3_deadbeef1234567890abcdef`",
      }),
    });
    vi.stubGlobal("fetch", fetchMock);

    const props: RunsTimelinePageProps = {
      ...sharedBase,
      checks: [],
      runs: [],
      selected_run: null,
      steps: [],
      virtual_envs: [],
      worlds: [],
    };

    render(<RunsTimeline {...props} />);
    fireEvent.change(screen.getByLabelText("Head PR Env"), { target: { value: "pr_42" } });
    fireEvent.change(screen.getByLabelText("Selectors"), { target: { value: "stg_enrollments+" } });
    fireEvent.click(screen.getByLabelText("Fail on breaking changes"));
    fireEvent.click(screen.getByRole("button", { name: "Run PR Impact Diff" }));

    await waitFor(() => {
      expect(screen.getByTestId("ci-diff-report")).toBeTruthy();
    });

    expect(fetchMock).toHaveBeenCalledWith(
      "/api/ci-diff",
      expect.objectContaining({
        method: "POST",
        body: JSON.stringify({
          base_env: "prod",
          head_env: "pr_42",
          selectors: ["stg_enrollments+"],
          all_metrics: true,
          fail_on_breaking: true,
        }),
      }),
    );

    expect(screen.getByText(/FAIL · prod → pr_42 \(exit 1\)/)).toBeTruthy();
    expect(screen.getByText("+risk_band")).toBeTruthy();
    expect(screen.getByText("-course_id")).toBeTruthy();
    expect(screen.getByText("FERPA REGRESSION")).toBeTruthy();
    expect(screen.getByText(/blake3_deadbeef1/)).toBeTruthy();

    fireEvent.click(screen.getByRole("button", { name: "Show Markdown Preview" }));
    expect(screen.getByTestId("ci-diff-markdown").textContent).toContain("## DanaFlow PR Impact");
  });

  it("renders ContractsStudio, verifies breach with blast radius, exports ODCS YAML, and rolls back", async () => {
    const fetchMock = vi.fn(async (url: string) => {
      if (url === "/api/contracts/verify") {
        return {
          ok: true,
          json: async () => ({
            project_name: "academy-lake",
            virtual_env: "prod",
            total: 1,
            passed: 0,
            warned: 0,
            stale: 0,
            breached: 1,
            exit_code: 1,
            ledger_verified: true,
            ledger_tip_hash: "blake3_contracts_1234",
            ledger_entries: 22,
            contracts: [
              {
                contract_key: "stg_enrollments_sla",
                asset_key: "stg_enrollments",
                status: "breached",
                freshness_ok: true,
                age_seconds: 120,
                freshness_sla_sec: 86400,
                row_count: 28,
                checks_passed: 5,
                checks_failed: 1,
                violations: [
                  {
                    rule: "range",
                    target: "gpa",
                    severity: "block",
                    failed_rows: 3,
                    message: "Column 'gpa' has 3 row(s) outside range 0.0..4.0",
                  },
                ],
                blast_radius: {
                  asset_key: "stg_enrollments",
                  downstream_assets: ["retention_cohorts", "board_kpis"],
                  impacted_metrics: ["avg_gpa"],
                  impacted_dashboards: ["Dean GPA Card (avg_gpa)"],
                  impacted_consumers: ["ir-team", "board-reporting"],
                  privacy_tags: ["ferpa", "tier-1"],
                  total_impacted_objects: 4,
                },
                last_verified_at: "2026-11-29T02:00:00Z",
                last_run_id: "run_000001",
              },
            ],
          }),
        };
      }
      if (url === "/api/contracts?format=odcs") {
        return {
          ok: true,
          text: async () => "apiVersion: v3.0.0\nkind: DataContract\nid: \"stg_enrollments_sla\"\n",
        };
      }
      return {
        ok: true,
        json: async () => ({ ok: true }),
      };
    });
    vi.stubGlobal("fetch", fetchMock);

    const props: ContractsStudioPageProps = {
      ...sharedBase,
      active_env: "prod",
      ledger_verified: true,
      ledger_tip_hash: "blake3_contracts_1234",
      ledger_entries: 20,
      virtual_envs: [
        {
          active: true,
          bindings_json: "[]",
          created_at: "2026-11-29T01:55:00Z",
          created_by: "local@danaflow.dev",
          env_name: "prod",
          key: "prod::000002",
          promoted_from: "stage",
          version: 2,
          world_id: "w_2",
        },
        {
          active: false,
          bindings_json: "[]",
          created_at: "2026-11-29T01:50:00Z",
          created_by: "local@danaflow.dev",
          env_name: "prod",
          key: "prod::000001",
          promoted_from: null,
          version: 1,
          world_id: null,
        },
      ],
      contracts: [
        {
          key: "stg_enrollments_sla",
          asset: "stg_enrollments",
          description: "Synthetic enrollment contract",
          owner: "data-eng",
          consumers: ["ir-team", "board-reporting"],
          severity: "block",
          freshness_sla: "24h",
          freshness_sla_sec: 86400,
          min_rows: 20,
          max_rows: null,
          not_null: ["student_id", "gpa"],
          unique_keys: [["student_id", "course_id", "term"]],
          accepted_values_json: JSON.stringify({ status: ["completed", "withdrawn"] }),
          ranges_json: JSON.stringify({ gpa: "0.0..4.0" }),
          schema_json: JSON.stringify({ gpa: "float" }),
          tags: ["ferpa", "tier-1"],
          state: null,
          blast_radius: {
            asset_key: "stg_enrollments",
            downstream_assets: ["retention_cohorts", "board_kpis"],
            impacted_metrics: ["avg_gpa"],
            impacted_dashboards: ["Dean GPA Card (avg_gpa)"],
            impacted_consumers: ["ir-team", "board-reporting"],
            privacy_tags: ["ferpa", "tier-1"],
            total_impacted_objects: 4,
          },
        },
      ],
    };

    render(<ContractsStudio {...props} />);
    expect(screen.getByText(/Data Contracts, Freshness SLAs & Blast-Radius Center/)).toBeTruthy();
    expect(screen.getByText("Downstream Blast Radius (4 impacted object(s))")).toBeTruthy();

    fireEvent.click(screen.getByRole("button", { name: "Verify All Contracts" }));
    await waitFor(() => {
      expect(screen.getByTestId("violations-stg_enrollments_sla")).toBeTruthy();
    });
    expect(screen.getByText(/Column 'gpa' has 3 row\(s\) outside range 0\.0\.\.4\.0/)).toBeTruthy();

    fireEvent.click(screen.getByRole("button", { name: "Rollback to v1" }));
    await waitFor(() => {
      expect(fetchMock).toHaveBeenCalledWith(
        "/api/virtual-envs/rollback",
        expect.objectContaining({
          method: "POST",
          body: JSON.stringify({ env_name: "prod", version: 1 }),
        }),
      );
    });

    fireEvent.click(screen.getByRole("button", { name: "Export ODCS v3 YAML" }));
    await waitFor(() => {
      expect(screen.getByTestId("odcs-yaml-preview").textContent).toContain("apiVersion: v3.0.0");
    });
  });

  it("renders CopilotStudio, asks governed metric questions with FERPA notice & SQL, triages incidents, and clears history", async () => {
    let curHistory = [
      {
        id: "cop_000001",
        mode: "ask",
        question: "Initial count?",
        answer: "28 rows",
        planner_mode: "deterministic",
        metric_key: "enrollment_count",
        result_json: "{}",
        actions_json: "[]",
        virtual_env: "prod",
        created_by: "local@danaflow.dev",
        created_at: "2026-11-29T12:00:00Z",
      },
    ];

    const fetchMock = vi.fn(async (url: string) => {
      if (url === "/api/copilot/ask") {
        curHistory = [
          {
            id: "cop_000002",
            mode: "ask",
            question: "Average GPA by department for 2026SP",
            answer: "Average GPA (avg_gpa) returned 1 row(s); top result department=Systematic Theology: 3.65",
            planner_mode: "deterministic",
            metric_key: "avg_gpa",
            result_json: "{}",
            actions_json: "[]",
            virtual_env: "prod",
            created_by: "local@danaflow.dev",
            created_at: "2026-11-29T12:05:00Z",
          },
          ...curHistory,
        ];
        return {
          ok: true,
          json: async () => ({
            question: "Average GPA by department for 2026SP",
            answer: "Average GPA (avg_gpa) returned 1 row(s); top result department=Systematic Theology: 3.65",
            planner_mode: "deterministic",
            confidence: "high",
            intent: {
              metric_key: "avg_gpa",
              dimensions: ["department"],
              chart_type: "bar",
              explanation: "Matched avg_gpa",
            },
            query_result: {
              metric_key: "avg_gpa",
              label: "Average GPA",
              asset_key: "stg_enrollments",
              format: "decimal",
              relation: "stg_enrollments",
              dialect: "sqlite",
              dimensions: ["department"],
              min_group_size_enforced: 10,
              suppressed_groups: 2,
              privacy_tags: ["ferpa"],
              certified: true,
              compiled_sql: "SELECT department, AVG(gpa) AS metric_value, COUNT(*) AS group_size FROM stg_enrollments WHERE term = '2026SP' GROUP BY department HAVING COUNT(*) >= 10;",
              rows: [{ department: "Systematic Theology", metric_value: 3.65, group_size: 12 }],
            },
            privacy_notice: "FERPA k-anonymity k>=10 enforced (2 small group(s) suppressed).",
            suggested_actions: [
              {
                id: "pin_avg_gpa",
                kind: "pin_dashboard",
                title: "Pin 'Average GPA' to Dashboard",
                description: "Save card",
                risk: "safe",
                method: "POST",
                endpoint: "/api/dashboards",
                payload_json: "{\"title\":\"Average GPA\",\"metric_key\":\"avg_gpa\"}",
                cli_command: "danaflow query avg_gpa",
              },
            ],
            ledger_verified: true,
            ledger_tip_hash: "abc123",
            message_id: "cop_000002",
          }),
        };
      }
      if (url === "/api/copilot/triage") {
        return {
          ok: true,
          json: async () => ({
            target_kind: "contract",
            target_key: "stg_enrollments_sla",
            severity: "critical",
            health_status: "degraded",
            root_cause: "Contract violation on [stg_enrollments_sla]: Column 'gpa' exceeds range 0.0..4.0",
            summary: "[CRITICAL] Contract breach",
            failed_run_id: null,
            failed_steps: [],
            breached_contracts: ["stg_enrollments_sla"],
            quarantined_sources: ["raw_scholarships"],
            drift_psi_signals: [],
            evidence: [
              {
                kind: "contract_breached",
                source: "stg_enrollments_sla",
                severity: "critical",
                summary: "Column 'gpa' has 5 row(s) outside range 0.0..4.0",
              },
            ],
            blast_radius: {
              asset_key: "stg_enrollments",
              downstream_assets: ["retention_cohorts"],
              impacted_metrics: ["avg_gpa"],
              impacted_dashboards: [],
              impacted_consumers: ["ir-team"],
              privacy_tags: ["ferpa"],
              total_impacted_objects: 2,
            },
            prior_green_snapshot: 1,
            active_env: "prod",
            recommended_actions: [
              {
                id: "rollback_prod_v1",
                kind: "rollback_env",
                title: "Rollback 'prod' to Last Green v1",
                description: "Restore snapshot v1",
                risk: "low",
                method: "POST",
                endpoint: "/api/virtual-envs/rollback",
                payload_json: "{\"env_name\":\"prod\",\"version\":1}",
                cli_command: "danaflow rollback --version 1 --env prod",
              },
            ],
            ledger_verified: true,
            ledger_tip_hash: "abc123",
            generated_at: "2026-11-29T12:06:00Z",
            message_id: "cop_000003",
          }),
        };
      }
      if (url === "/api/copilot/history") {
        return { ok: true, json: async () => ({ history: curHistory }) };
      }
      if (url === "/api/copilot/clear") {
        curHistory = [];
        return { ok: true, json: async () => ({ ok: true, deleted: 2 }) };
      }
      return { ok: true, json: async () => ({ ok: true }) };
    });
    vi.stubGlobal("fetch", fetchMock);

    const props: CopilotStudioPageProps = {
      ...sharedBase,
      active_env: "prod",
      llm_configured: false,
      failed_runs: 0,
      breached_contracts: 1,
      quarantined_sources: 1,
      ledger_verified: true,
      ledger_tip_hash: "abc12345",
      metrics: [
        {
          key: "avg_gpa",
          label: "Average GPA",
          asset: "stg_enrollments",
          format: "decimal",
          dimensions: ["department", "term"],
          time_dimension: "term",
          min_group_size: 10,
        },
      ],
      history: curHistory,
    };

    render(<CopilotStudio {...props} />);
    expect(screen.getByText(/Governed AI Analyst & Autonomous Incident Copilot/)).toBeTruthy();

    fireEvent.change(screen.getByLabelText("Ask a governed question"), {
      target: { value: "Average GPA by department for 2026SP" },
    });
    fireEvent.click(screen.getByRole("button", { name: "Ask DanaFlow" }));

    await waitFor(() => {
      expect(screen.getByTestId("copilot-ask-result")).toBeTruthy();
    });
    expect(screen.getByTestId("copilot-privacy-notice").textContent).toContain("k>=10 enforced");
    expect(screen.getByText("Systematic Theology")).toBeTruthy();

    fireEvent.click(screen.getByRole("button", { name: "Show Governed SQL" }));
    expect(screen.getByTestId("copilot-compiled-sql").textContent).toContain("HAVING COUNT(*) >= 10");

    fireEvent.click(screen.getByRole("button", { name: "Run Auto-Triage" }));
    await waitFor(() => {
      expect(screen.getByTestId("copilot-triage-dossier")).toBeTruthy();
    });
    expect(screen.getByText(/retention_cohorts/)).toBeTruthy();

    fireEvent.click(screen.getByRole("button", { name: "Run Action" }));
    await waitFor(() => {
      expect(fetchMock).toHaveBeenCalledWith(
        "/api/virtual-envs/rollback",
        expect.objectContaining({ method: "POST" }),
      );
    });

    fireEvent.click(screen.getByRole("button", { name: "Clear History" }));
    await waitFor(() => {
      expect(screen.getByText("No copilot interactions persisted yet.")).toBeTruthy();
    });
  });
});
