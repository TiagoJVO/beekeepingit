// What PowerSync sends to whom, checked without a cluster (#1056, FR-TEN-2, FR-OF-1).
// Reads the chart's real sync config and runs it through PowerSync's own evaluator.
// Runs only inside the PowerSync image: use run.sh in this folder.
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { createRequire } from "node:module";
import { join } from "node:path";
import { test } from "node:test";
import {
  DEFAULT_TAG,
  parseSyncConfig,
  RequestJwtPayload,
  RequestParameters,
  versionedHydrationState,
} from "/app/packages/sync-rules/dist/index.js";

const { parse, stringify } = createRequire("/app/packages/sync-rules/package.json")("yaml");

const repo = join(import.meta.dirname, "../../..");
const read = (path) => readFileSync(join(repo, path), "utf8");
const chart = "infra/helm/beekeepingit";
const subchart = parse(read(`${chart}/charts/powersync/values.yaml`));
const realConfig = subchart.syncConfig;

const CLAIM = "auth.parameter('organization_id')";
const QUERY = new RegExp(
  "^SELECT [\\w\\s,*()]+ FROM (\\w+)\\.(\\w+) WHERE (organization_id|id) = " +
    CLAIM.replace(/[.()']/g, "\\$&") +
    "( AND deleted_at IS NULL)?$",
);
const A = "aaaaaaaa-0000-4000-8000-000000000001";
const B = "bbbbbbbb-0000-4000-8000-000000000002";
// Sent to the device, which declares no table for it: it reads its organization over REST.
const NOT_ON_DEVICE = ["organizations"];
// Every table the config reads, sorted. A new table is added here on purpose.
const SOURCES = [
  "activities.activities",
  "activities.audit_log",
  "activities.sync_conflict_log",
  "apiaries.apiaries",
  "apiaries.apiary_counters",
  "apiaries.audit_log",
  "apiaries.stock_declarations",
  "apiaries.sync_conflict_log",
  "journeys.audit_log",
  "journeys.journey_plan_items",
  "journeys.journeys",
  "journeys.sync_conflict_log",
  "organizations.organizations",
  "todos.todos",
];
// Columns the query computes from the row, checked on their own.
const COMPUTED = ["apiaries.location_lon", "apiaries.location_lat"];
// Sources with no tombstone to filter.
const NO_TOMBSTONE =
  /^(apiaries\.apiary_counters|organizations\.organizations|\w+\.(audit_log|sync_conflict_log))$/;

/** Every way `config` leaves the one form we allow. Empty when it is that form. */
function formViolations(config) {
  const found = [];
  const same = (actual, expected, what) => {
    try {
      assert.deepStrictEqual(actual, expected);
    } catch {
      found.push(`${what}: ${JSON.stringify(actual)}`);
    }
  };
  same(Object.keys(config ?? {}).sort(), ["config", "streams"], "top-level keys");
  same(config?.config, { edition: 3, timestamps_iso8601: false }, "config");
  same(Object.keys(config?.streams ?? {}), ["organization_data"], "streams");
  const stream = config?.streams?.organization_data ?? {};
  same(Object.keys(stream).sort(), ["auto_subscribe", "queries"], "keys of the stream");
  same(stream.auto_subscribe, true, "auto_subscribe");
  const queries = Array.isArray(stream.queries) ? stream.queries : [];
  if (queries.length === 0) found.push("no queries");
  for (const raw of queries) {
    const query = String(raw).replace(/\s+/g, " ").trim();
    const match = QUERY.exec(query);
    if (!match) {
      found.push(`not limited to the token's organization: ${query}`);
      continue;
    }
    const [, schema, table, column] = match;
    const wanted = `${schema}.${table}` === "organizations.organizations" ? "id" : "organization_id";
    if (column !== wanted) found.push(`filters on ${column}, not on ${wanted}: ${query}`);
  }
  return found;
}

function load(config) {
  const { config: parsed, errors } = parseSyncConfig(stringify(config, { lineWidth: 0 }), {
    defaultSchema: "public",
    throwOnError: false,
  });
  const fatal = errors.some((error) => error.type !== "warning");
  return {
    diagnostics: errors.map((error) => `${error.type}: ${error.message}`),
    rules: fatal ? null : parsed.hydrate({ hydrationState: versionedHydrationState(1) }),
  };
}

function bucketsFor(rules, claims) {
  const { querier, errors } = rules.getBucketParameterQuerier({
    globalParameters: new RequestParameters(new RequestJwtPayload(claims), {}),
    hasDefaultStreams: true, // what every installed app sends
    streams: {},
  });
  assert.deepEqual(errors, []);
  assert.equal(querier.hasDynamicBuckets, false);
  return querier.staticBuckets.map((bucket) => bucket.bucket);
}

function rowsFor(rules, source, record) {
  const [schema, name] = source.split(".");
  return rules.evaluateRow({
    sourceTable: { connectionTag: DEFAULT_TAG, schema, name },
    record: rules.applyRowContext({ deleted_at: null, location: null, ...record }),
  });
}

const sourcesOf = (rules) => rules.getSourceTables().map((table) => `${table.schema}.${table.name}`);
const rowOfA = (source, more = {}) =>
  source === "organizations.organizations"
    ? { id: A, ...more }
    : { id: "row-of-a", organization_id: A, ...more };

/** Every way a row or a token crosses organizations. Empty when none does. */
function tenancyProblems(rules) {
  const problems = [];
  const mine = bucketsFor(rules, { sub: "a", organization_id: A });
  const theirs = bucketsFor(rules, { sub: "b", organization_id: B });
  if (mine.length !== 1 || theirs.length !== 1 || mine[0] === theirs[0]) {
    problems.push(`buckets of A ${JSON.stringify(mine)}, of B ${JSON.stringify(theirs)}`);
  }
  for (const [who, claims] of [
    ["a token with no organization", { sub: "x" }],
    ["a token with a null organization", { sub: "x", organization_id: null }],
  ]) {
    const got = bucketsFor(rules, claims);
    if (got.length > 0) problems.push(`${who} gets ${JSON.stringify(got)}`);
  }
  for (const source of sourcesOf(rules)) {
    const buckets = rowsFor(rules, source, rowOfA(source)).map((row) => row.bucket);
    if (buckets.length === 0) problems.push(`${source}: A's row reaches nobody`);
    for (const bucket of buckets) {
      if (!mine.includes(bucket)) problems.push(`${source}: A's row is in ${bucket}, not A's bucket`);
      if (theirs.includes(bucket)) problems.push(`${source}: A's row reaches B`);
    }
  }
  return problems;
}

/** The device's synced tables and their columns, from the Dart schema. */
function deviceTables() {
  const dart = read("client/lib/core/sync/powersync_schema.dart").replace(/^\s*\/\/.*$/gm, "");
  const names = Object.fromEntries(
    [...dart.matchAll(/^const (\w+) = '(\w+)';$/gm)].map((match) => [match[1], match[2]]),
  );
  const tables = {};
  // `Table(`, not `Table.localOnly(`: local-only tables never sync.
  for (const [, constant, columns] of dart.matchAll(/\bTable\(\s*(\w+),\s*\[([^\]]*)\]/g)) {
    tables[names[constant]] = [...columns.matchAll(/Column\.\w+\(\s*'(\w+)'/g)].map(
      (match) => match[1],
    );
  }
  return tables;
}

const COUNTERS = "SELECT * FROM apiaries.apiary_counters";
const setCounters = (text) => (config) => {
  const queries = config.streams.organization_data.queries;
  const index = queries.findIndex((query) => query.includes("apiaries.apiary_counters"));
  assert.notEqual(index, -1);
  queries[index] = text;
};

test("the umbrella and the subchart run the same PowerSync version", () => {
  // run.sh takes the evaluator from the umbrella's image.
  assert.equal(parse(read(`${chart}/values.yaml`)).powersync.image.tag, subchart.image.tag);
});

test("no values file but the subchart's sets the sync config", () => {
  for (const file of [
    "values.yaml",
    "environments/dev.yaml",
    "environments/staging.yaml",
    "environments/prod.yaml",
  ]) {
    assert.equal(parse(read(`${chart}/${file}`))?.powersync?.syncConfig, undefined, file);
  }
});

test("the sync config has the one form we allow", () => {
  assert.deepEqual(formViolations(realConfig), []);
});

const mutations = {
  "a query with no organization filter": setCounters(COUNTERS),
  "an OR after the filter": setCounters(`${COUNTERS} WHERE organization_id = ${CLAIM} OR 1 = 1`),
  "a subscription parameter in place of the token's claim": setCounters(
    `${COUNTERS} WHERE organization_id = subscription.parameter('organization_id')`,
  ),
  "a connection parameter in place of the token's claim": setCounters(
    `${COUNTERS} WHERE organization_id = connection.parameter('organization_id')`,
  ),
  "the old request.jwt()": setCounters(
    `${COUNTERS} WHERE organization_id = request.jwt() ->> 'organization_id'`,
  ),
  "IN in place of =": setCounters(`${COUNTERS} WHERE organization_id IN ${CLAIM}`),
  "a filter on id where the table has organization_id": setCounters(
    `${COUNTERS} WHERE id = ${CLAIM}`,
  ),
  "a filter on another column": setCounters(`${COUNTERS} WHERE apiary_id = ${CLAIM}`),
  "an alias on a table": setCounters(`${COUNTERS} AS counters WHERE organization_id = ${CLAIM}`),
  "a second stream": (config) => {
    config.streams.everything = { auto_subscribe: true, query: "SELECT * FROM todos.todos" };
  },
  "a `with` block in the stream": (config) => {
    config.streams.organization_data.with = {
      mine: `SELECT id FROM todos.todos WHERE organization_id = ${CLAIM}`,
    };
  },
  "a top-level `with` block": (config) => {
    config.with = { mine: "SELECT id FROM todos.todos" };
  },
  "`query` beside `queries`": (config) => {
    config.streams.organization_data.query = "SELECT * FROM todos.todos";
  },
  accept_potentially_dangerous_queries: (config) => {
    config.streams.organization_data.accept_potentially_dangerous_queries = true;
  },
  "no auto_subscribe": (config) => {
    delete config.streams.organization_data.auto_subscribe;
  },
  "auto_subscribe off": (config) => {
    config.streams.organization_data.auto_subscribe = false;
  },
  "the old bucket_definitions beside the stream": (config) => {
    config.bucket_definitions = { by_organization: { data: ["SELECT * FROM todos.todos"] } };
  },
  "an older edition": (config) => {
    config.config.edition = 2;
  },
  "the edition's own timestamp text": (config) => {
    delete config.config.timestamps_iso8601;
  },
};

for (const [name, mutate] of Object.entries(mutations)) {
  test(`the form check refuses ${name}`, () => {
    const config = structuredClone(realConfig);
    mutate(config);
    assert.notDeepEqual(formViolations(config), []);
  });
}

test("PowerSync has nothing to say about the config, deprecations included", () => {
  assert.deepEqual(load(realConfig).diagnostics, []);
});

test("each organization's rows reach only its own tokens, in every table", () => {
  const { rules } = load(realConfig);
  assert.deepEqual(sourcesOf(rules).sort(), SOURCES);
  assert.deepEqual(tenancyProblems(rules), []);
});

test("the tenancy check notices a query with no organization filter", () => {
  const config = structuredClone(realConfig);
  setCounters(COUNTERS)(config);
  const { rules, diagnostics } = load(config);
  assert.deepEqual(diagnostics, [], "PowerSync itself does not warn about this, so we check");
  assert.notDeepEqual(tenancyProblems(rules), []);
});

test("a row deleted on the server leaves the device", () => {
  const { rules } = load(realConfig);
  for (const source of sourcesOf(rules).filter((name) => !NO_TOMBSTONE.test(name))) {
    const deleted = rowOfA(source, { deleted_at: "2026-01-01 00:00:00Z" });
    assert.deepEqual(rowsFor(rules, source, deleted), [], source);
  }
});

test("rows land in the device's tables, with every column the device declares", () => {
  const { rules } = load(realConfig);
  const tables = deviceTables();
  assert.ok(Object.keys(tables).length >= 9, "could not read powersync_schema.dart");
  const fed = new Set();
  for (const source of sourcesOf(rules)) {
    const table = rowsFor(rules, source, rowOfA(source))[0].table;
    if (NOT_ON_DEVICE.includes(table)) continue;
    assert.ok(table in tables, `${source} lands in ${table}, which the device does not declare`);
    fed.add(table);
    // A row that has every column the device declares must come out with every one of them.
    // Each column has its own value, so that a NULL or another column in its place shows.
    const full = {
      ...Object.fromEntries(tables[table].map((column) => [column, `value of ${column}`])),
      ...rowOfA(source),
    };
    const [sent] = rowsFor(rules, source, full);
    for (const column of tables[table]) {
      assert.ok(column in sent.data, `${source}: the device declares ${column} and never gets it`);
      if (COMPUTED.includes(`${table}.${column}`)) continue;
      assert.equal(sent.data[column], full[column], `${source}: ${column}`);
    }
  }
  assert.deepEqual([...fed].sort(), Object.keys(tables).sort(), "a device table that nothing feeds");
});

test("an apiary's location reaches the device as longitude and latitude", () => {
  const { rules } = load(realConfig);
  // EWKB, as PostGIS replicates a geography point: longitude -9.15, latitude 38.67.
  const location = "0101000020E6100000CDCCCCCCCC4C22C0F6285C8FC2554340";
  const source = "apiaries.apiaries";
  const [sent] = rowsFor(rules, source, rowOfA(source, { location }));
  assert.deepEqual([sent.data.location_lon, sent.data.location_lat], [-9.15, 38.67]);
});
