import { randomUUID } from "node:crypto";
import { readFileSync } from "node:fs";
import { resolve } from "node:path";
import { test, expect } from "./fixtures";
import { apiJson, loginAndCaptureToken } from "./helpers";
import { inPrimary, kubectl, psql, psqlScript } from "./cluster";

/**
 * Deleting an organization on the live cluster (#506, FR-TEN-2, FR-HIS-1, D-3): its last member
 * leaves through the API, the chart's nightly purge and compaction jobs run by hand, and nothing
 * of it is left in any schema or in PowerSync's storage, while another organization is untouched.
 *
 * It deletes the seed user's organization, so helm-e2e.yml runs it on its own, after every spec
 * that needs that organization.
 */

const TEST_USER = process.env.E2E_USER ?? "test.beekeeper@beekeepingit.local";
const TEST_PASS = process.env.E2E_PASS ?? "dev-password123";
/** The schemas with organization data, each with the same fixture as its Go purge test. */
const SERVICES = ["organizations", "apiaries", "activities", "journeys", "todos"];

test("the last member's leave erases the organization everywhere (#506)", async ({ browser }) => {
  const namespace = process.env.E2E_KUBE_NAMESPACE;
  test.skip(!process.env.E2E_PURGE || !namespace, "E2E_PURGE and E2E_KUBE_NAMESPACE not set");
  test.setTimeout(900_000);
  const ns = namespace!;
  const app = (statement: string) => psql(ns, "beekeepingit", statement);
  const storage = (statement: string) => psql(ns, "powersync_storage", statement);

  const { context, page, token } = await loginAndCaptureToken(browser, TEST_USER, TEST_PASS);
  const api = (method: string, path: string, body?: unknown) =>
    apiJson(page, token, method, path, body);
  // Without a token, as the daily maintenance check asks.
  const overdue = () =>
    page.evaluate(async () => (await fetch("/v1/organizations/purge-status")).json());

  const mine = await api("GET", "/organizations/me");
  expect(mine.status).toBe(200);
  const gone = mine.json.id as string;
  const me = (await api("GET", "/profile")).json.id as string;
  const kept = randomUUID();
  app(
    `UPDATE organizations.memberships SET status = 'removed' ` +
      `WHERE organization_id = '${gone}' AND user_id <> '${me}'`,
  );
  for (const org of [gone, kept]) {
    for (const service of SERVICES) {
      const fixture = resolve(__dirname, `../../../services/${service}/testdata/purge_fixture.sql`);
      psqlScript(ns, readFileSync(fixture, "utf8").replaceAll("{{org}}", org));
    }
  }

  // Every table with an organization_id, from the catalog, so that a new one is covered.
  const tables = app(
    `SELECT format('%I.%I', n.nspname, c.relname) FROM pg_class c
     JOIN pg_namespace n ON n.oid = c.relnamespace JOIN pg_attribute a ON a.attrelid = c.oid
     WHERE c.relkind IN ('r', 'p') AND NOT c.relispartition AND a.attname = 'organization_id'
       AND NOT a.attisdropped AND n.nspname NOT LIKE 'pg\\_%' ORDER BY 1`,
  ).split("\n");
  // table -> digest of the organization's rows there, "" for none.
  const rows = (org: string): Record<string, string> =>
    Object.fromEntries(
      app(
        tables
          .map(
            (table) =>
              `SELECT '${table}', coalesce(md5(string_agg(t::text, ',' ORDER BY t::text)), '') ` +
              `FROM ${table} t WHERE organization_id = '${org}'`,
          )
          .join(" UNION ALL "),
      )
        .split("\n")
        .map((line) => line.split("|")),
    );
  // identity's history holds no organization, and only a deletion writes a purge order.
  const holding = tables.filter(
    (table) => !["identity.audit_log", "organizations.pending_purges"].includes(table),
  );
  for (const org of [gone, kept]) {
    const found = rows(org);
    expect(holding.filter((table) => !found[table])).toEqual([]);
  }

  // A text of the organization's, in a row that PowerSync copies.
  const marker = `purge-marker-${randomUUID()}`;
  const markerId = randomUUID();
  const created = await api("POST", "/todos", { id: markerId, title: marker, priority: "low" });
  expect(created.status).toBe(201);
  await expect
    .poll(
      () => storage(`SELECT count(*) FROM powersync.bucket_data WHERE data LIKE '%${marker}%'`),
      {
        timeout: 90_000,
      },
    )
    .not.toBe("0");

  const left = await api("POST", `/organizations/${gone}/leave`, {
    expected_outcome: "delete_organization",
  });
  expect(left.status).toBe(204);
  expect((await api("GET", `/organizations/${gone}`)).status).toBe(404);
  const others = rows(kept);
  const orders = () =>
    app(
      `SELECT count(*) FROM organizations.pending_purges WHERE organization_id = '${gone}'`,
    ).trim();
  expect(orders()).toBe("1");

  const run = async (cronjob: string, outcome: "Complete" | "Failed") => {
    const job = `${cronjob.slice(-20)}-e2e-${Date.now()}`.replace(/^-+/, "");
    kubectl(ns, "create", "job", job, `--from=cronjob/${cronjob}`);
    const ended = () =>
      kubectl(
        ns,
        "get",
        "job",
        job,
        "-o",
        "jsonpath={.status.conditions[?(@.status=='True')].type}",
      );
    const logs = () =>
      kubectl(ns, "logs", `job/${job}`, "--all-containers", "--prefix", "--tail=100");
    // `kubectl wait` for one of the two would wait on after the other.
    await expect.poll(ended, { timeout: 300_000 }).toMatch(/Complete|Failed/);
    if (!ended().includes(outcome)) console.log(logs());
    expect(ended()).toContain(outcome);
  };

  // Younger than 15 minutes: the job succeeds and leaves it.
  await run("organization-purge", "Complete");
  expect(rows(gone)["todos.todos"]).not.toBe("");
  expect(orders()).toBe("1");
  expect(await overdue()).toEqual({ overdue: false });

  app(`UPDATE organizations.pending_purges SET deleted_at = now() - interval '40 hours'`);
  expect(await overdue()).toEqual({ overdue: true });

  // One service fails: the job fails and the order stays.
  app("REVOKE DELETE ON todos.todos FROM todos_migrator");
  try {
    await run("organization-purge", "Failed");
  } finally {
    app("GRANT DELETE ON todos.todos TO todos_migrator");
  }
  expect(rows(gone)["todos.todos"]).not.toBe("");
  expect(orders()).toBe("1");

  await run("organization-purge", "Complete");
  expect(Object.entries(rows(gone)).filter(([, digest]) => digest)).toEqual([]);
  expect(rows(kept)).toEqual(others);
  // The organizations' own rows go by id, not organization_id.
  expect(app(`SELECT id FROM organizations.organizations WHERE id IN ('${gone}', '${kept}')`)).toBe(
    kept,
  );
  expect(await overdue()).toEqual({ overdue: false });
  for (const service of [...SERVICES, "identity"]) {
    expect(() => app(`SET ROLE ${service}_svc; DELETE FROM ${service}.audit_log`)).toThrow(
      /permission denied/,
    );
  }

  // The night's second job: once it has run, PowerSync holds nothing of the deleted row either.
  await expect
    .poll(
      () =>
        storage(
          "SELECT count(*) FROM powersync.bucket_data d JOIN powersync.sync_rules r " +
            "ON r.id = d.group_id AND r.state = 'ACTIVE' " +
            `WHERE d.row_id = '${markerId}' AND d.op = 'REMOVE' AND d.op_id <= r.last_checkpoint`,
        ),
      { timeout: 90_000 },
    )
    .not.toBe("0");
  app("UPDATE organizations.nightly_runs SET finished_at = now() - interval '2 days'");
  await run("beekeepingit-powersync-compact", "Complete");
  expect(
    app(
      "SELECT finished_at > now() - interval '10 minutes' FROM organizations.nightly_runs " +
        "WHERE job = 'powersync-compact'",
    ),
  ).toBe("t");
  // Every table. Some keep the row as bytes, which a dump writes in hex.
  const anywhere = () => {
    const dump = inPrimary(ns, "pg_dump", "-U", "postgres", "--data-only", "powersync_storage");
    return dump.includes(marker) || dump.includes(Buffer.from(marker).toString("hex"));
  };
  await expect.poll(anywhere, { timeout: 90_000 }).toBe(false);
  // Nor does any operation's data still name the organization itself.
  await expect
    .poll(() => storage(`SELECT count(*) FROM powersync.bucket_data WHERE data LIKE '%${gone}%'`), {
      timeout: 90_000,
    })
    .toBe("0");

  await context.close();
});
