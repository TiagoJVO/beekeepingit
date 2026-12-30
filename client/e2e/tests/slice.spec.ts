import { execFileSync } from "node:child_process";
import { randomUUID } from "node:crypto";
import { readFileSync } from "node:fs";
import type { BrowserContext, Locator, Page } from "@playwright/test";
import { parse, stringify } from "yaml";
import { test, expect } from "./fixtures";
import {
  APP_ORIGIN_RE,
  AUTH_ORIGIN_RE,
  apiJson,
  apiariesTab,
  downloadSync,
  enableSemantics,
  gotoAppRoot,
  readIdTokenClaims,
  scrollFlutterViewTo,
  submitIdpCredentials,
  waitForUrlCommitted,
  redeemRefreshToken,
  submitAuthentikForm,
  type RefreshCredential,
} from "./helpers";

/**
 * The M0 walking-skeleton end-to-end test (#23 §7.3):
 *   log in (OIDC, provider-agnostic) → create an apiary (with free-text
 *   notes, FR-AP-8) → go offline → edit it → verify the edit is local-only →
 *   reconnect → assert it synced to the server → reload and assert the local
 *   state converged.
 *
 * The PWA is Flutter Web. Flutter only exposes an accessibility DOM (which
 * Playwright can query) once semantics are enabled, so `enableSemantics`
 * clicks Flutter's a11y placeholder first. If canvas semantics prove brittle,
 * the documented fallback is Flutter `integration_test` (design §7.3).
 */

const TEST_USER = process.env.E2E_USER ?? "test.beekeeper@beekeepingit.local";
const TEST_PASS = process.env.E2E_PASS ?? "dev-password123";
const apiaryName = `Encosta Nova ${Date.now()}`;
// Free-text notes on the same apiary (FR-AP-8, #196), asserted server-side
// after sync AND on the fresh client below. The fresh-client assertion is the
// regression guard for the sync config column list dropping `notes` (the
// explicit `apiaries.apiaries` SELECT in
// infra/helm/beekeepingit/charts/powersync/values.yaml) — nothing else
// catches that: the column just stays NULL on a fresh device while the
// server has content.
const apiaryNotes = "South slope, morning sun; check the water trough";

// Self-hosted PowerSync keeps the operation that holds a deleted row's data until `compact` runs.
// This runs the chart's nightly job by hand (#506, NFR-CMP-1, FR-TEN-2).
test("compaction erases a deleted row from PowerSync's storage (#506)", async ({ page }) => {
  const namespace = process.env.E2E_KUBE_NAMESPACE;
  test.skip(!namespace, "E2E_KUBE_NAMESPACE not set — no cluster to run the job in");
  test.setTimeout(900_000);
  const ns = namespace!;

  let token = "";
  page.on("request", (req) => {
    const auth = req.headers()["authorization"];
    if (auth?.startsWith("Bearer ") && req.url().includes("/v1/")) {
      token = auth.slice("Bearer ".length);
    }
  });
  await login(page);
  await expect.poll(() => token, { timeout: 30_000 }).not.toBe("");

  const createTodo = async (title: string) => {
    const id = randomUUID();
    const res = await apiJson(page, token, "POST", "/todos", { id, title, priority: "low" });
    expect(res.status).toBe(201);
    return id;
  };
  const marker = `compaction-marker-${randomUUID()}`;
  const inBuckets = () =>
    Number(
      psql(
        ns,
        "powersync_storage",
        `SELECT count(*) FROM powersync.bucket_data WHERE data LIKE '%${marker}%'`,
      ),
    );
  // Every table. Some keep the row as bytes, which a dump writes in hex.
  const anywhere = () => {
    const dump = inPrimary(ns, "pg_dump", "-U", "postgres", "--data-only", "powersync_storage");
    return dump.includes(marker) || dump.includes(Buffer.from(marker).toString("hex"));
  };

  const id = await createTodo(marker);
  await expect.poll(inBuckets, { timeout: 90_000 }).toBeGreaterThan(0);
  const deleted = await apiJson(page, token, "DELETE", `/todos/${id}`);
  expect(deleted.status).toBe(204);
  // The job only compacts what a checkpoint covers.
  await expect
    .poll(
      () =>
        psql(
          ns,
          "powersync_storage",
          "SELECT count(*) FROM powersync.bucket_data d JOIN powersync.sync_rules r " +
            "ON r.id = d.group_id AND r.state = 'ACTIVE' " +
            `WHERE d.row_id = '${id}' AND d.op = 'REMOVE' AND d.op_id <= r.last_checkpoint`,
        ),
      { timeout: 90_000 },
    )
    .not.toBe("0");
  // Deleted, and its data still there.
  expect(inBuckets()).toBeGreaterThan(0);
  expect(anywhere()).toBe(true);

  const job = `compaction-e2e-${Date.now()}`;
  kubectl(ns, "create", "job", job, "--from=cronjob/beekeepingit-powersync-compact");
  try {
    const ended = "jsonpath={.status.conditions[?(@.status=='True')].type}";
    // `kubectl wait` for "complete" would wait on after a failure.
    await expect
      .poll(() => kubectl(ns, "get", "job", job, "-o", ended), { timeout: 300_000 })
      .toMatch(/Complete|Failed/);
    expect(kubectl(ns, "get", "job", job, "-o", ended)).toContain("Complete");
    const log = kubectl(ns, "logs", `job/${job}`, "-c", "compact");
    expect(log).toContain("Successfully compacted storage");
    // It exits 0 and logs success even when it skips.
    expect(log).not.toContain("Skipping compacting");
  } catch (error) {
    console.log(kubectl(ns, "logs", `job/${job}`, "--all-containers", "--tail=200"));
    throw error;
  }
  expect(inBuckets()).toBe(0);

  // A delete in the app keeps the row in its table (a tombstone), and PowerSync keeps its copy of
  // the table's rows. Once the row is gone from the database, as a purge does, nothing is left.
  psql(ns, "beekeepingit", `DELETE FROM todos.todos WHERE id = '${id}'`);
  await expect.poll(anywhere, { timeout: 90_000 }).toBe(false);

  // Sync still works.
  const later = `After compaction ${Date.now()}`;
  await createTodo(later);
  await expect(async () => {
    const titles = (await downloadSync(page, token)).rows.map((row) => row.columns.title);
    expect(titles).toContain(later);
    expect(titles).not.toContain(marker);
  }).toPass({ timeout: 90_000, intervals: [2_000] });
});

// Test-data teardown (#162): the create test leaves an apiary behind server-side.
// Harmless against an ephemeral per-run cluster (CI deletes the whole namespace/
// cluster afterwards, see helm-e2e.yml's "Tear down the cluster" step), but the
// list would otherwise grow across runs against any longer-lived environment —
// so delete it explicitly rather than relying on cluster ephemerality alone.
// The main test captures the bearer token it observes and the server-assigned id
// (both only obtainable from a real authenticated run); afterAll then deletes by
// id via the same REST API the app uses (see the afterAll block below for why
// that's a throwaway browser page, not Playwright's `request` fixture).
let cleanupToken = "";
let createdApiaryId: string | null = null;

const escapeRe = (s: string) => s.replace(/[.*+?^${}()|[\]\\]/g, "\\$&");
// The apiaries list row for `name`, as a Flutter semantics button. Scoped by the
// unique name because download sync legitimately fills the list with the org's
// other apiaries (several of which also read "12 hives").
const apiaryRow = (page: Page, name: string) =>
  page.getByRole("button", { name: new RegExp(escapeRe(name)) });

// The read-only apiary detail screen's hive-count badge (FR-AP-7, #32). After
// editing from the detail screen, the form's save returns here (not to the
// list), so this is where the fresh count shows. `getByText` is unambiguous on
// the detail screen — no list rows are mounted alongside it.
const apiaryDetailHiveCount = (page: Page) => page.getByText(/\d+ hives|No hives/);

// The Flutter-semantics bootstrap (enableSemantics), cold-stack navigation
// (gotoAppRoot), and provider-agnostic IdP form driving now live in
// ./helpers.ts (#361), shared with the verification-flow spec.
async function login(page: Page) {
  await submitIdpCredentials(page, TEST_USER, TEST_PASS);

  // Back on the PWA. After login the app now lands on the Home (Início) tab
  // (D-35, #658, amending D-29's Tasks landing), not the apiaries list. The
  // OIDC callback is a full page load that re-bootstraps Flutter + the token
  // exchange, so allow generously for a cold stack rather than the default 30s
  // navigation budget.
  await page.waitForURL(/\/home/, { timeout: 60_000 });
  await enableSemantics(page);
  await expect(page.getByRole("heading", { name: "Home" })).toBeVisible({ timeout: 30_000 });
}

// After login the app lands on the Home tab (D-35, #658). Flows that operate
// on the apiaries list switch to the Apiaries tab first. The shell shows a
// NavigationBar below BrandDimens.breakpointExpanded (840) and a NavigationRail
// at or above it (#650), which is what this suite's 1280x720 viewport gets.
async function goToApiariesTab(page: Page) {
  await apiariesTab(page).click();
  await page.waitForURL(/\/apiaries/, { timeout: 30_000 });
  await expect(page.getByRole("heading", { name: "Apiaries" })).toBeVisible({
    timeout: 30_000,
  });
}

/**
 * Sets the apiary form's (now mandatory) location — #341, FR-AP-7.
 *
 * Two things about the current form make this non-obvious:
 *
 * 1. The picker is **collapsed by default** (apiary_form_screen.dart's
 *    `_mapPickerExpanded`) to keep a fresh create form dense — not to protect
 *    Save, which is pinned outside the scroll view — so the map and its
 *    controls don't exist until "Set on map" is tapped.
 *
 * 2. The map surface is a `Semantics(label: …)` wrapper around `FlutterMap`
 *    (`_LocationPicker`), and it is NOT reachable via `getByLabel`. Dumping
 *    the semantics tree shows that wrapper merges with everything under it
 *    into a single **leaf** node (childCount 0) whose label is the picker
 *    label AND the Esri attribution, concatenated. Flutter web renders a
 *    tappable leaf as `role="button"` and writes the label as DOM **text**
 *    (`SemanticButton` → `LabelRepresentation.domText`), never as an
 *    `aria-label` attribute — `aria-label` is only used for nodes that have
 *    children. So `getByLabel("Map: tap to place the apiary's pin")` matches
 *    nothing and waits out the whole test budget (the failure this replaced).
 *    Match the role plus a regex on the accessible name instead — regex, not
 *    an exact string, because of the concatenated attribution.
 *
 * The map tap is the interaction we want to exercise (it's what the widget
 * tests drive), and Playwright dispatches real mouse events at the point, so
 * flutter_map's own tap recognizer resolves the LatLng exactly as a user tap
 * would. Headless canvas gesture handling is the one part of this flow that
 * can't be verified off CI (no Docker/k3d locally), so "Use current location"
 * — the form's other location affordance, and the one the widget tests'
 * `_setLocationViaCurrentLocation` helper uses — backs it up; playwright
 * .config.ts grants the geolocation permission and pins a fixed coordinate so
 * that path needs no prompt. Either way we assert the location really is set
 * before returning, since `_save` silently refuses (showing
 * `apiaryLocationRequired`) without one and every later step would then fail
 * for a confusing reason.
 */
/**
 * Brings a control inside the apiary form's scroll view into the viewport.
 *
 * Thin wrapper over the shared [scrollFlutterViewTo] (which carries the full
 * rationale for why a Flutter-web semantics click cannot reach an off-screen
 * target, and what its silent no-op costs). It exists only to keep the
 * form-specific reason for the wheel point in one place: the wheel is pointed
 * at the middle of the FORM, not at the target — the target may be off-screen,
 * and a wheel over the 220px map picker would be swallowed by flutter_map's
 * own gesture handling instead of scrolling the form.
 *
 * Added after #629 put every field's label on its own row above the box: that
 * made the form materially taller, and "Use current location" — below the
 * 220px map picker — fell off the bottom on this viewport.
 */
async function scrollFormTo(page: Page, target: Locator) {
  const viewport = page.viewportSize();
  if (!viewport) return;
  await scrollFlutterViewTo(page, target, {
    x: viewport.width / 2,
    y: viewport.height / 2,
  });
}

async function setApiaryLocation(page: Page) {
  await page.getByText("Set on map", { exact: true }).click();
  // Flutter also mirrors the status text into a transient
  // <flt-announcement-polite aria-live="polite"> node, so a bare
  // getByText(/Location set:/) resolves to two elements and trips Playwright's
  // strict mode. The real semantics label is a <span>; the announcer is not,
  // so scoping to span picks the durable one (.first() guards against nesting).
  const locationSet = page
    .locator("span")
    .filter({ hasText: /Location set:/ })
    .first();

  const mapSurface = page.getByRole("button", {
    name: /Map: tap to place the apiary/,
  });
  await scrollFormTo(page, mapSurface);
  await mapSurface.click({ position: { x: 120, y: 110 }, timeout: 20_000 }).catch(() => {});
  // flutter_map debounces a plain tap behind its double-tap-disambiguation
  // timer before invoking MapOptions.onTap, so give the status line a moment
  // to flip before deciding the tap didn't take.
  await locationSet.waitFor({ state: "visible", timeout: 5_000 }).catch(() => {});
  if (!(await locationSet.isVisible().catch(() => false))) {
    const useCurrent = page.getByText("Use current location", { exact: true });
    await scrollFormTo(page, useCurrent);
    await useCurrent.click();
  }
  await expect(locationSet).toBeVisible({ timeout: 20_000 });

  // Deliberately leave the picker EXPANDED. This used to collapse it via
  // "Hide map" purely to get Save back above the fold: Save was the last child
  // of the form's scroll view, and a Flutter-web semantics click does NOT
  // scroll the Flutter scrollable to reach an off-screen target (the DOM
  // semantics node is an absolutely-positioned mirror, so
  // scrollIntoViewIfNeeded moves the page, not the form) — the symptom was a
  // silent no-op: Save clicked, no validation error, still parked on
  // "Add apiary". Since location became mandatory (#341) every creation has to
  // expand the picker, so that workaround was hiding a real defect. Save now
  // lives in a pinned action bar outside the scroll view (FR-UX-1, D-18), and
  // saving with the map still open is exactly what this test must guard.
  await expect(page.getByText("Save", { exact: true })).toBeVisible();
}

test("login → create → offline edit → sync", async ({ page, context, browser }) => {
  // Capture the OIDC access token from the app's own requests (the provider
  // disallows direct grant, so we don't mint one out-of-band). Also stashed at
  // module scope so afterAll can delete the apiary this test creates (#162).
  let capturedToken = "";
  page.on("request", (req) => {
    const auth = req.headers()["authorization"];
    if (auth?.startsWith("Bearer ") && req.url().includes("/v1/")) {
      capturedToken = auth.slice("Bearer ".length);
      cleanupToken = capturedToken;
    }
  });

  await login(page);

  // ── Real email_verified claim (#361, NFR-SEC-1) ───────────────────────
  // The seed user is blueprint-seeded VERIFIED (attributes.email_verified:
  // true), and the provider's email scope now maps the GENUINE attribute
  // instead of the built-in's hardcoded constant — so the id_token the app
  // just persisted must say so. This is the live-cluster proof the custom
  // scope mapping applied and evaluates correctly (a broken blueprint
  // expression would silently drop the claim → false → the invitation
  // accept-on-login gate would be dead again); the unverified counterpart is
  // verification.spec.ts.
  const claims = await readIdTokenClaims(page);
  expect(claims.email).toBe(TEST_USER);
  expect(claims.email_verified).toBe(true);

  // ── No platform authority on a FIELD-APP token (#465, NFR-SEC-1) ──────
  // The seed user IS in the `platform-operator` group, and their ADMIN-app
  // token therefore carries `platform_operator: true` (admin-token.spec.ts).
  // The claim mapping is attached ONLY to the admin provider, so the PWA
  // token this login just persisted must NOT carry it at all — a long-lived,
  // offline-cached credential on a beekeeper's phone must never be able to
  // assert cross-tenant platform authority (#466 authorizes on this claim).
  // The live counterpart to scripts/check-platform-operator-mapping.sh:
  // attaching the mapping to the PWA provider fails the static guard AND
  // this assertion.
  expect(
    claims.platform_operator,
    "the PWA (field-app) token must never carry the platform_operator claim",
  ).toBeUndefined();

  // ── Create an apiary ──────────────────────────────────────────────────
  // The apiaries tab's quick actions are now consolidated behind a single
  // expandable "Actions" FAB (#347, FR-UX-1/FR-UX-2) rather than a
  // standalone "Add apiary" FAB — tap it to reveal the speed-dial options
  // (ActionsSpeedDial, core/widgets/actions_speed_dial.dart), then pick
  // "Add apiary" from the expanded list. Its accessible name stays
  // "Actions" (l10n.actionsMenuLabel) whether collapsed or expanded — only
  // its `expanded` semantics flag and icon change — so a single locator
  // works for the tap.
  //
  // The app landed on the Home tab (D-35, #658); this create → edit → sync
  // flow is apiaries-centric, so switch to the Apiaries tab first.
  await goToApiariesTab(page);
  await page.getByRole("button", { name: "Actions" }).click();
  await page.getByRole("button", { name: "Add apiary" }).click();
  await enableSemantics(page);
  await page.getByLabel("Name").click();
  await page.keyboard.type(apiaryName);
  // The create form no longer has a hive/counter field (#346, D-20): counters
  // are set on the detail screen after creation, not here.
  await page.getByLabel("Notes").click();
  // Same Flutter-web dropped-keystroke workaround as the hive-count edit
  // below: observed in CI dropping a variable-length prefix ("South " gone
  // on one run, just "S" on a retry) when typing starts right after focus.
  // The no-op clear settles the input connection before the real content.
  await page.keyboard.press("Control+A");
  await page.keyboard.press("Delete");
  await page.keyboard.press("Backspace");
  await page.keyboard.type(apiaryNotes, { delay: 80 });
  // Location is now MANDATORY (#341, FR-AP-7): the form can't be saved without
  // one.
  await setApiaryLocation(page);
  await page.getByText("Save", { exact: true }).click();

  await expect(page.getByText(apiaryName)).toBeVisible();

  // ── Go offline and edit ───────────────────────────────────────────────
  // Counters are now edited on the detail screen (#346, D-20), not the form:
  // tapping the list row opens the detail screen, whose hive counter card is
  // tappable and opens an inline value editor. The apiary was created with no
  // counter, so the card reads "No hives" until we set it.
  await context.setOffline(true);
  await page.getByText(apiaryName).click();
  await enableSemantics(page);
  // Open the hive counter's inline editor by tapping its card.
  await page.getByText("No hives").click();
  await enableSemantics(page);
  // `exact` matters here: Playwright's getByLabel is substring + case-
  // insensitive by default, and the counter CARD next to the editor reads
  // "No hives" — which contains "hives". The card happens to expose its text
  // as DOM text rather than an aria-label (merged leaf → domText), so it isn't
  // actually a label match today, but pinning the exact accessible name keeps
  // this from turning into a strict-mode violation on any future card that
  // does carry an aria-label. The editor's own field is the only aria-label
  // "Hives" (InputDecoration.labelText → the semantics label Flutter web puts
  // on the <input>).
  const hives = page.getByLabel("Hives", { exact: true });
  await hives.click();
  // Clear the field reliably before typing (Flutter web can drop the first
  // keystroke after a select-all), then type digit-by-digit.
  await page.keyboard.press("Control+A");
  await page.keyboard.press("Delete");
  await page.keyboard.press("Backspace");
  await page.keyboard.type("12", { delay: 80 });
  await page.getByText("Save", { exact: true }).click();

  // The edit is applied locally while offline (local-first, FR-OF-1). The
  // inline editor closes and the hive-count badge on the same detail screen
  // now reads the fresh value — no navigation, so this stays valid while
  // still offline.
  await expect(apiaryDetailHiveCount(page)).toContainText("12 hives");

  // Editing a counter never touches the apiary's notes (a counter write is
  // its own `apiary_counter` op, #346) — the create's notes are still shown
  // on the detail screen.
  await expect(page.getByText(apiaryNotes)).toBeVisible();

  // ── Reconnect → the queued change syncs ───────────────────────────────
  await context.setOffline(false);

  // Return to the list (shell Back is labeled "Back"). In-app navigation
  // (History API), NOT a page reload: this keeps the same in-memory session and
  // PowerSync connection, so the assertions below isolate reconnect-sync from
  // session restore. Reload-based session persistence is exercised on its own
  // by the dedicated reload test below (#236) — no need to couple the two here.
  await page.getByRole("button", { name: "Back" }).click();
  await enableSemantics(page);

  // NOTHING nudges the sync from here on: reconnect alone must flush the queue.
  // This used to tap the app's "Sync now" override first, because the
  // connection-quality gate (#55, FR-OF-3) only re-probed on its exponential
  // backoff and never on connectivity-return, so a queued write could sit
  // unflushed for up to the ~2-min max backoff. #240 made the gate listen for
  // the browser's `online` event and cut a pending backoff short, which is
  // exactly the user-visible behavior this test should be proving — so the
  // nudge is gone and the poll below is now a real assertion about
  // reconnect-driven sync rather than about the manual override (which has its
  // own coverage in the unit tests).

  // Assert server-side: the edit reached the apiaries service. Runs a fetch
  // inside the page; works from any screen. Generous in case the flush takes a
  // moment to land server-side after the reconnect.
  await expect
    .poll(async () => (await serverApiary(page, capturedToken, apiaryName))?.hive_count ?? null, {
      timeout: 60_000,
    })
    .toBe(12);

  // One more read now that the row is known to be there: the create's notes
  // reached the server too (the upload half of FR-AP-8 — the download half is
  // the fresh-client assertion below). Also stash the server-assigned id for
  // afterAll's cleanup (#162) — it only exists once the create has actually
  // synced, which the poll above just confirmed.
  const serverRow = await serverApiary(page, capturedToken, apiaryName);
  expect(serverRow?.notes).toBe(apiaryNotes);
  createdApiaryId = serverRow?.id ?? null;

  // ── Local state converged on the list (#23 AC) ────────────────────────
  // Back on the list (from the Back above), the row read from local SQLite
  // shows the synced value.
  await expect(apiaryRow(page, apiaryName)).toContainText("12 hives");

  // ── A second, fresh client converges via download sync ────────────────
  // Guards the server→client half of sync: a brand-new context has an empty
  // local SQLite, so it can only show this apiary if PowerSync *downloaded* it
  // from the server (not local persistence). This is what catches a broken
  // download stream — e.g. the gateway/endpoint bugs that let a stale-local
  // read still pass (#23). This is the stronger convergence guarantee — it
  // does a fresh login, so it doesn't depend on reload session-persistence.
  //
  // 60s (not 30s): a fresh client's FIRST full-bucket download is gated by the
  // same connection-quality probe/backoff (#55, FR-OF-3) as the reconnect poll
  // above, and under CI load it legitimately needs more than 30s sometimes —
  // the trace of the flaky run shows the apiary DID arrive with "12 hives",
  // just past the old 30s deadline (slow, not hung). Only the wait is
  // extended; the "12 hives" content assertion is unchanged.
  const fresh = await browser.newContext();
  try {
    const p2 = await fresh.newPage();
    await login(p2);
    // The fresh client also lands on the Home tab (D-35, #658); switch to the
    // Apiaries tab before asserting the downloaded apiary row.
    await goToApiariesTab(p2);
    await expect(apiaryRow(p2, apiaryName)).toBeVisible({ timeout: 60_000 });
    await expect(apiaryRow(p2, apiaryName)).toContainText("12 hives");

    // The notes replicated too (FR-AP-8, #196): a fresh local DB can only
    // show them if the sync-rules `apiaries.apiaries` column list includes
    // `notes` (values.yaml — see apiaryNotes above). The list row doesn't
    // render notes, so open the detail screen, which does.
    await apiaryRow(p2, apiaryName).click();
    await enableSemantics(p2);
    await expect(p2.getByText(apiaryNotes)).toBeVisible({ timeout: 15_000 });
  } finally {
    await fresh.close();
  }
});

// A page reload keeps the user logged in (auth.md §7: "app open, online →
// silently refresh the access token") and the local state converges on reload.
// This works because the client requests the `offline_access` scope
// (auth_controller.dart login()/_exchangeCallback()), so the provider issues a
// refresh token that build() persists and restores from after the reload's full
// page load. Fixed in #236 (previously a full reload logged the session out
// because that scope was omitted). This is the guard for the reload-persistence
// AC — it must stay green.
test("reload keeps the session and converges (#236: offline_access → refresh token persisted)", async ({
  page,
}) => {
  await login(page);
  await page.reload();
  await enableSemantics(page);
  // Should still be authenticated — the reload restores the D-35/#658 landing
  // (the Home tab), not bounce to /login.
  await expect(page.getByRole("heading", { name: "Home" })).toBeVisible();
});

// The live guard for BOTH halves of #237 — it was `test.fixme`'d while the
// provider dead-ended Sign out on Authentik's "You've logged out of
// BeekeepingIT" interstitial, and un-skipped (and extended) when the blueprint
// started (a) allow-listing `post_logout_redirect_uri` as a logout-typed
// redirect URI, so the browser comes straight back, and (b) binding a
// `user_logout` stage into the provider invalidation flow, so the SSO session
// behind it actually ends (infra/helm/beekeepingit/charts/authentik/files/
// beekeepingit.blueprint.yaml, auth.md §8.18).
//
// (b) is the half a reload can never prove: a reload only shows that no LOCAL
// credential survived. The provider session lives in a cookie on the auth
// host, so the only way to observe it is to START A NEW SIGN-IN and see
// whether the IdP asks for a password or hands the app a session back with no
// challenge at all. That is the last block below, and it is the reason this
// test exists on top of auth_controller_test.dart's request-shape unit tests
// (which stub the network and can only assert what the client SENDS).
test("logout revokes the session — no local credential survives, and the IdP asks again (#24, #237)", async ({
  page,
}) => {
  // The most faithful check of the real OIDC end-session round trip
  // (auth_controller_test.dart's unit tests stub the network; this exercises
  // the actual front-channel RP-initiated logout against the live provider,
  // which clears local state, redirects to end_session_endpoint with the
  // id_token_hint, then back to the app's post_logout_redirect_uri).
  await login(page);
  const credential = await readRefreshCredential(page);

  // Logout moved off the apiaries list's app bar to the Account screen (app-
  // shell IA rework, #197/#172): open Account from the shell header (its
  // account button's accessible name is the "Account settings" tooltip), then
  // sign out from there.
  await page.getByRole("button", { name: "Account settings" }).click();
  await enableSemantics(page);

  // Sign out is the LAST child of the Account screen's `SingleChildScrollView`
  // and sits below the fold at this suite's 1280x720 viewport, so it must be
  // scrolled to with the wheel before it can be clicked (#836 — see
  // `scrollFlutterViewTo`; clicking its off-screen semantics mirror is a
  // silent no-op, which is precisely what made this test look like a 60s app
  // stall). Then assert the click actually took: leaving `/account` is the
  // first observable effect of `AuthController.logout()`, and pinning it here
  // makes a future silent no-op fail AT the click instead of one wait later.
  const signOut = page.getByRole("button", { name: "Sign out" });
  await scrollFlutterViewTo(page, signOut);
  await signOut.click();
  await expect
    .poll(() => page.url(), {
      timeout: 30_000,
      message:
        "Sign out was clicked but the app never left /account — the click did not reach " +
        "the widget (#836), or logout() did not run",
    })
    .not.toMatch(/\/account/);

  // The app-side session is cleared and (after the end-session round trip
  // returns to the app origin) the router sends us back to /login.
  //
  // Settled on **commit**, not on `load` (#836): one attempt of this test's CI
  // run failed here with `waiting for navigation until "load"` while its own
  // failure screenshot showed the app already on its login screen with a
  // freshly bootstrapped Flutter view — sign-out had fully worked and the wait
  // was what failed. See `waitForUrlCommitted`'s doc for why `load` is the
  // wrong condition for this app.
  await waitForUrlCommitted(page, /\/login/);
  await enableSemantics(page);
  await expect(page.getByRole("button", { name: /sign in/i })).toBeVisible();

  // A fresh reload must NOT silently restore the session (no refresh token
  // survives logout) — still on /login, not bounced back into the app.
  await page.reload();
  await enableSemantics(page);
  await expect(page.getByRole("button", { name: /sign in/i })).toBeVisible();
  expect(page.url()).toMatch(/\/login/);

  // #830: ending the SSO session does not kill the 30-day refresh token — the
  // app's own revocation has to. No record left pending means the app could
  // READ the provider's confirmation (the gateway's CORS headers on the revoke
  // route); the redemption attempt then proves it against the live provider.
  await expectNoPendingRevocation(page);
  expect(await redeemRefreshToken(page, credential)).toEqual({
    status: 400,
    error: "invalid_grant",
  });

  // (b) NFR-SEC-1: the SERVER-SIDE SSO session was ended too, not just the
  // local token cache. Start a new sign-in: with the provider session gone the
  // browser is held at the IdP's own credential form. If the session had
  // survived, this authorize request would be answered from the SSO cookie and
  // the browser would be back on the app origin, signed in, without ever
  // rendering a username field — which is exactly the re-entry defect #237
  // reported.
  await page.getByRole("button", { name: /sign in/i }).click();
  await page.waitForURL(AUTH_ORIGIN_RE, { timeout: 60_000 });
  await expect(page.getByLabel(/username|email/i).first()).toBeVisible({ timeout: 30_000 });
  expect(page.url()).not.toMatch(APP_ORIGIN_RE);

  // Signed in again in the same browser, sync runs: the header says Online only once connected
  // with no sync error left shown.
  await submitAuthentikForm(page, TEST_USER, TEST_PASS);
  await page.waitForURL(APP_ORIGIN_RE, { timeout: 60_000 });
  await expect(async () => {
    await enableSemantics(page);
    await expect(page.getByRole("button", { name: /Sync status: Online/ })).toBeVisible({
      timeout: 1_000,
    });
  }).toPass({ timeout: 60_000 });
});

// #830: with no connection the revocation cannot happen at sign-out, so the app
// must say so, stay usable, and finish the job when the connection returns.
test("signing out offline revokes the refresh token once back online (#830, NFR-SEC-1)", async ({
  page,
  context,
}) => {
  await login(page);
  const credential = await readRefreshCredential(page);

  await page.getByRole("button", { name: "Account settings" }).click();
  await enableSemantics(page);
  const signOut = page.getByRole("button", { name: "Sign out" });
  await scrollFlutterViewTo(page, signOut);

  await context.setOffline(true);
  await signOut.click();
  await expect.poll(() => page.url(), { timeout: 30_000 }).not.toMatch(/\/account/);
  // Still in the app — not on the browser's error page — and it says so.
  await expect(page.getByText(/couldn't be cancelled on the server yet/).first()).toBeVisible({
    timeout: 30_000,
  });
  expect(page.url()).toMatch(/\/login/);

  // Reconnecting is enough: no reload, no tap.
  await context.setOffline(false);
  await expectNoPendingRevocation(page);
  expect(await redeemRefreshToken(page, credential)).toEqual({
    status: 400,
    error: "invalid_grant",
  });
});

// #980: the incident runbook's script, run against this cluster for the signed-in person.
test("ending every session refuses the old refresh token and keeps unsent work (#980, NFR-SEC-1)", async ({
  page,
  context,
}) => {
  const namespace = process.env.E2E_KUBE_NAMESPACE;
  test.skip(!namespace, "E2E_KUBE_NAMESPACE not set — no cluster to run the script in");
  const name = `Incident ${Date.now()}`;

  await login(page);
  const credential = await readRefreshCredential(page);
  await goToApiariesTab(page);
  await page.getByRole("button", { name: "Actions" }).click();
  await page.getByRole("button", { name: "Add apiary" }).click();
  await enableSemantics(page);
  await page.getByLabel("Name").click();
  await page.keyboard.type(name, { delay: 80 });
  await setApiaryLocation(page);
  await context.setOffline(true);
  await page.getByText("Save", { exact: true }).click();
  await expect(page.getByText(name)).toBeVisible();

  execFileSync("kubectl", [
    ...["-n", namespace!, "exec", "deploy/authentik-server", "--"],
    ...["env", `END_SESSIONS_FOR=${TEST_USER}`, "ak", "shell", "-c"],
    readFileSync("../../infra/cluster/authentik-end-sessions.py", "utf8"),
  ]);

  // Access tokens already issued last up to 15 minutes; a reload asks for a new one now.
  await context.setOffline(false);
  expect(await redeemRefreshToken(page, credential)).toEqual({
    status: 400,
    error: "invalid_grant",
  });
  await page.reload();
  await waitForUrlCommitted(page, /\/login/);
  await enableSemantics(page);

  // The same person signs in again, and the change made offline arrives.
  let token = "";
  page.on("request", (req) => {
    const auth = req.headers()["authorization"];
    if (auth?.startsWith("Bearer ") && req.url().includes("/v1/")) {
      token = auth.slice("Bearer ".length);
    }
  });
  await page.getByRole("button", { name: /sign in/i }).click();
  await submitAuthentikForm(page, TEST_USER, TEST_PASS);
  await waitForUrlCommitted(page, APP_ORIGIN_RE);
  await expect.poll(() => token, { timeout: 60_000 }).not.toBe("");
  await expect
    .poll(async () => (await serverApiary(page, token, name))?.id ?? null, { timeout: 90_000 })
    .not.toBeNull();
});

const POWERSYNC = "deployment/beekeepingit-powersync";
const SYNC_CONFIG = "beekeepingit-powersync-config";

function kubectl(namespace: string, ...args: string[]): string {
  return execFileSync("kubectl", ["-n", namespace, ...args], { encoding: "utf8" });
}

/** The sync config of the Helm release, whatever an earlier attempt left in the cluster. */
function releasedSyncConfig(namespace: string): string {
  const manifest = execFileSync("helm", ["-n", namespace, "get", "manifest", "beekeepingit"], {
    encoding: "utf8",
    // The whole release, the Authentik blueprint and its fonts included.
    maxBuffer: 256 * 1024 * 1024,
  });
  const found = manifest
    .split(/^---$/m)
    .find((part) => /^kind: ConfigMap$/m.test(part) && part.includes(`name: ${SYNC_CONFIG}`));
  if (!found) throw new Error("the release has no PowerSync ConfigMap");
  return (parse(found) as { data: Record<string, string> }).data["sync-config.yaml"];
}

// Another config than the release's, for the test below to change to and back from: the
// released one without its last query.
function otherSyncConfig(released: string): string {
  const config = parse(released) as {
    streams: { organization_data: { queries: string[] } };
  };
  const { queries } = config.streams.organization_data;
  expect(queries.length).toBeGreaterThan(1);
  queries.pop();
  return stringify(config, { lineWidth: 0 });
}

const deployedSyncConfig = (namespace: string) =>
  kubectl(namespace, "get", "configmap", SYNC_CONFIG, "-o", "jsonpath={.data.sync-config\\.yaml}");

/** What a release with another sync config does to PowerSync: new file, then a rolling update. */
function deploySyncConfig(namespace: string, text: string) {
  kubectl(
    namespace,
    ...["patch", "configmap", SYNC_CONFIG, "--type", "merge"],
    ...["-p", JSON.stringify({ data: { "sync-config.yaml": text } })],
  );
  kubectl(namespace, "rollout", "restart", POWERSYNC);
  kubectl(namespace, "rollout", "status", POWERSYNC, "--timeout=180s");
}

/** Runs a command in the primary database pod. */
function inPrimary(namespace: string, ...command: string[]): string {
  const pod = kubectl(
    namespace,
    ...["get", "pod", "-l", "cnpg.io/cluster=beekeepingit-postgres,cnpg.io/instanceRole=primary"],
    ...["-o", "jsonpath={.items[0].metadata.name}"],
  );
  return execFileSync(
    "kubectl",
    ["-n", namespace, "exec", pod, "-c", "postgres", "--", ...command],
    {
      encoding: "utf8",
      // A dump of PowerSync's storage.
      maxBuffer: 256 * 1024 * 1024,
    },
  );
}

const psql = (namespace: string, database: string, statement: string) =>
  inPrimary(
    namespace,
    ...["psql", "-U", "postgres", "-d", database, "-tAX", "-v", "ON_ERROR_STOP=1", "-c", statement],
  ).trim();

/** One line per replication slot of PowerSync, on the primary database. */
function powersyncSlots(namespace: string): string[] {
  return psql(
    namespace,
    "postgres",
    "SELECT slot_name, active, wal_status FROM pg_replication_slots " +
      "WHERE slot_name LIKE 'powersync\\_%'",
  )
    .split("\n")
    .filter(Boolean);
}

function printSyncDiagnostics(namespace: string) {
  try {
    console.log(
      kubectl(
        namespace,
        ...["logs", "-l", "app.kubernetes.io/name=powersync"],
        ...["--all-containers", "--prefix", "--tail=300"],
      ),
    );
    console.log("replication slots:", powersyncSlots(namespace));
  } catch (error) {
    console.log("no PowerSync diagnostics:", error);
  }
}

/** Makes an apiary in the app and saves it with the browser offline, which it then stays. */
async function createApiaryOffline(page: Page, name: string) {
  await goToApiariesTab(page);
  await page.getByRole("button", { name: "Actions" }).click();
  await page.getByRole("button", { name: "Add apiary" }).click();
  await enableSemantics(page);
  await page.getByLabel("Name").click();
  await page.keyboard.type(name, { delay: 80 });
  await setApiaryLocation(page);
  await page.context().setOffline(true);
  await page.getByText("Save", { exact: true }).click();
  await expect(apiaryRow(page, name)).toBeVisible();
}

// A change to the sync config makes PowerSync copy everything again and every device download
// everything again (sync.md §3.6). This crosses two such changes with the real service and the
// real app: away from the released config, then back to it while two devices each hold an apiary
// they could not send (#1056, FR-OF-1, FR-TEN-2).
test("a sync config change keeps unsent work (#1056, FR-OF-1)", async ({
  page,
  context,
  browser,
}) => {
  const namespace = process.env.E2E_KUBE_NAMESPACE;
  test.skip(!namespace, "E2E_KUBE_NAMESPACE not set — no cluster to change the sync config in");
  test.setTimeout(600_000);
  const ns = namespace!;
  const run = Date.now();
  const names = {
    before: `Before ${run}`,
    open: `Unsent open ${run}`,
    away: `Unsent away ${run}`,
    after: `After ${run}`,
  };
  const released = releasedSyncConfig(ns);
  const other = otherSyncConfig(released);
  // An attempt that could not restore leaves another config behind.
  if (deployedSyncConfig(ns).trim() !== released.trim()) deploySyncConfig(ns, released);

  // The `open` device is this test's own page.
  let token = "";
  page.on("request", (req) => {
    const auth = req.headers()["authorization"];
    if (auth?.startsWith("Bearer ") && req.url().includes("/v1/")) {
      token = auth.slice("Bearer ".length);
    }
  });
  await login(page);
  await expect.poll(() => token, { timeout: 30_000 }).not.toBe("");

  // A third browser, never offline, for the server's side.
  const probe = await browser.newContext();
  const api = await probe.newPage();
  await gotoAppRoot(api);
  const org = (await apiJson(api, token, "GET", "/organizations/me")).json.id as string;
  const made: string[] = [];
  const createOnServer = async (name: string) => {
    const id = randomUUID();
    const res = await apiJson(api, token, "POST", "/apiaries", {
      id,
      name,
      location: { type: "Point", coordinates: [-8.0, 39.5] },
    });
    expect(res.status).toBe(201);
    made.push(id);
    return id;
  };
  const bucketNames = async () => (await downloadSync(api, token)).buckets;
  // A bucket's name carries the version of the config that made it, so once none of the earlier
  // names is served, the other config is the one PowerSync serves.
  const servedFrom = (earlier: string[]) =>
    expect(async () => {
      const buckets = await bucketNames();
      expect(buckets.length).toBeGreaterThan(0);
      expect(buckets.filter((name) => earlier.includes(name))).toEqual([]);
    }).toPass({ timeout: 150_000, intervals: [2_000] });

  let away: BrowserContext | undefined;
  let otherBuckets: string[] | undefined;
  try {
    // ── 1. To the other config ──
    const releasedBuckets = await bucketNames();
    deploySyncConfig(ns, other);
    await servedFrom(releasedBuckets);
    otherBuckets = await bucketNames();

    // ── 2. Two devices sync under it ──
    const beforeId = await createOnServer(names.before);
    away = await browser.newContext();
    const awayPage = await away.newPage();
    await login(awayPage);
    for (const device of [page, awayPage]) {
      await goToApiariesTab(device);
      await expect(apiaryRow(device, names.before)).toBeVisible({ timeout: 120_000 });
    }
    const underOther = (await downloadSync(api, token)).rows.find((row) => row.id === beforeId);
    expect(underOther).toBeDefined();

    // ── 3. Each makes an apiary that it cannot send ──
    // `open` keeps its page open through the change. Playwright's setOffline does not reach
    // PowerSync's shared worker, so its uploads are blocked while its download stream may
    // stay up.
    await createApiaryOffline(page, names.open);
    // `away` closes its page: nothing of the app runs while the config changes.
    await createApiaryOffline(awayPage, names.away);
    await awayPage.close();

    // ── 4. Back to the released config ──
    deploySyncConfig(ns, released);
    await expect(apiaryRow(page, names.open)).toBeVisible();
    await servedFrom(otherBuckets);
    // A slot that stays behind keeps WAL up to its limit.
    await expect.poll(() => powersyncSlots(ns).length, { timeout: 120_000 }).toBe(1);
    await createOnServer(names.after);
    // Once the server's newest row is served, an apiary sent before it would be served too.
    await expect(async () => {
      const served = (await downloadSync(api, token)).rows.map((row) => row.columns.name);
      expect(served).toContain(names.after);
      expect(served).not.toContain(names.open);
      expect(served).not.toContain(names.away);
    }).toPass({ timeout: 90_000, intervals: [2_000] });
    await expect(apiaryRow(page, names.open)).toBeVisible();

    // ── 5. Both come back online ──
    await context.setOffline(false);
    await away.setOffline(false);
    const awayAgain = await away.newPage();
    await gotoAppRoot(awayAgain);
    await enableSemantics(awayAgain);
    await expect(awayAgain.getByRole("heading", { name: "Home" })).toBeVisible({ timeout: 60_000 });

    // ── 6. Each apiary is applied once, and what PowerSync sends is unchanged ──
    await expect(async () => {
      const { buckets, rows } = await downloadSync(api, token);
      expect(buckets.filter((name) => otherBuckets?.includes(name))).toEqual([]);

      for (const name of [names.open, names.away]) {
        // By id: a row that changed after the copy is in the stream once per change.
        const ids = new Set(
          rows
            .filter((row) => row.table === "apiaries" && row.columns.name === name)
            .map((row) => row.id),
        );
        expect(ids.size, name).toBe(1);
        const [id] = ids;
        // The history of every schema still lands in the one audit_log table.
        const creates = new Set(
          rows
            .filter(
              (row) =>
                row.table === "audit_log" &&
                row.columns.entity_type === "apiary" &&
                row.columns.entity_id === id &&
                row.columns.change_type === "create",
            )
            .map((row) => row.id),
        );
        expect(creates.size, `creates of ${name}`).toBe(1);
        made.push(id);
      }

      // A row that nobody changed reads the same under both configs, timestamps included.
      const before = rows.find((row) => row.id === beforeId);
      expect(before).toEqual(underOther);
      expect(String(before?.columns.created_at)).toMatch(
        /^\d{4}-\d\d-\d\d \d\d:\d\d:\d\d(\.\d+)?Z$/,
      );

      const foreign = rows
        .filter(
          (row) => (row.table === "organizations" ? row.id : row.columns.organization_id) !== org,
        )
        .map((row) => `${row.table}/${row.id}`);
      expect(foreign, "rows of another organization").toEqual([]);
    }).toPass({ timeout: 120_000, intervals: [2_000] });

    for (const device of [page, awayAgain]) {
      await goToApiariesTab(device);
      for (const name of Object.values(names)) {
        await expect(apiaryRow(device, name)).toBeVisible({ timeout: 120_000 });
      }
    }
  } catch (error) {
    // Before the restore below replaces the pod and its log.
    printSyncDiagnostics(ns);
    throw error;
  } finally {
    // Leave the cluster as the release made it, for the steps after this one and for a retry.
    try {
      if (deployedSyncConfig(ns).trim() !== released.trim()) deploySyncConfig(ns, released);
    } catch (error) {
      console.log("the released sync config is not restored:", error);
    }
    // A retry must not start while the other config is still served.
    if (otherBuckets) {
      await servedFrom(otherBuckets).catch((error) =>
        console.log("the other sync config is still served:", error),
      );
    }
    await context.setOffline(false).catch(() => {});
    await away?.close().catch(() => {});
    for (const id of new Set(made)) {
      await apiJson(api, token, "DELETE", `/apiaries/${id}`).catch(() => {});
    }
    await probe.close();
  }
});

async function readRefreshCredential(page: Page): Promise<RefreshCredential> {
  const claims = await readIdTokenClaims(page);
  const token = await page.evaluate(() => window.localStorage.getItem("bk.refresh_token"));
  if (!token) throw new Error("signed in, but no refresh token was stored");
  return {
    token,
    // The provider's token endpoint is a sibling of its per-application issuer.
    tokenEndpoint: new URL("../token/", String(claims.iss)).toString(),
    clientId: String(claims.aud),
  };
}

async function expectNoPendingRevocation(page: Page) {
  await expect
    .poll(() => page.evaluate(() => window.localStorage.getItem("bk.pending_revocations")), {
      timeout: 30_000,
      message: "the app never got the provider's confirmation that the refresh token was revoked",
    })
    .toBeNull();
}

// The server's view of the (uniquely-named) apiary, via the same list
// endpoint the app uses. Runs the request INSIDE the page: same-origin (no
// CORS) and it uses the browser's host-resolver rule, unlike Playwright's
// Node-side request context.
async function serverApiary(
  page: Page,
  token: string,
  name: string,
): Promise<{ id: string; hive_count: number; notes: string | null } | null> {
  const apiURL = process.env.E2E_API_URL ?? "";
  return page.evaluate(
    async ({ apiURL, token, name }) => {
      const res = await fetch(`${apiURL}/v1/apiaries`, {
        headers: token ? { Authorization: `Bearer ${token}` } : {},
      });
      if (!res.ok) return null;
      const body = await res.json();
      const found = (body.data ?? []).find((a: { name: string }) => a.name === name);
      if (!found) return null;
      // `notes` is omitempty server-side (api/apiaries.go) — normalize an
      // absent field to null so callers get one shape.
      return {
        id: found.id as string,
        hive_count: found.hive_count as number,
        notes: (found.notes as string | undefined) ?? null,
      };
    },
    { apiURL, token, name },
  );
}

// Test-data teardown (#162): delete the apiary the create test left on the
// server. Deliberately NOT Playwright's `request` fixture — that issues a
// plain Node-side HTTP request, which doesn't get the browser launch's
// `--host-resolver-rules` (playwright.config.ts's hostMap) that's the whole
// reason the dev hostnames resolve without editing the runner's /etc/hosts.
// A throwaway browser page does inherit it (same as serverApiary above), so
// the DELETE runs the same way that GET does.
// Best-effort: if the create test never got far enough to populate
// `createdApiaryId` (e.g. it failed before syncing), there's nothing to
// clean up. Runs even if a test failed, so a red run still doesn't leak data.
test.afterAll(async ({ browser }) => {
  if (!createdApiaryId || !cleanupToken) return;
  const apiURL = process.env.E2E_API_URL ?? "";
  const id = createdApiaryId;
  const token = cleanupToken;
  const context = await browser.newContext();
  try {
    const page = await context.newPage();
    await page.goto("/");
    const status = await page.evaluate(
      async ({ apiURL, token, id }) => {
        const res = await fetch(`${apiURL}/v1/apiaries/${id}`, {
          method: "DELETE",
          headers: { Authorization: `Bearer ${token}` },
        });
        return res.status;
      },
      { apiURL, token, id },
    );
    if (status >= 400 && status !== 404) {
      // Non-fatal: don't fail an otherwise-green run over cleanup.
      console.warn(`afterAll cleanup: DELETE /v1/apiaries/${id} -> ${status}`);
    }
  } finally {
    await context.close();
  }
});
