import type { BrowserContext, Page } from "@playwright/test";
import { test, expect } from "./fixtures";
import {
  apiJson,
  countMessagesTo,
  downloadSyncedRows,
  enableSemantics,
  expectLoginCompleted,
  gotoAppRoot,
  invitationStatus,
  loginAndCaptureToken,
  MAILPIT_URL,
  messageIdsTo,
  pollForVerificationLink,
  readIdTokenClaims,
  submitAuthentikForm,
  submitButton,
  submitIdpCredentials,
  waitForUrlCommitted,
} from "./helpers";
import { randomUUID } from "node:crypto";
import { readFileSync } from "node:fs";
import { join } from "node:path";

// Anchored to the origin — see helpers.ts's APP_ORIGIN_RE note for why the
// unanchored form is a trap (encoded redirect_uri substrings).
const AUTH_ORIGIN_RE = /^https:\/\/auth\.beekeepingit\.local/;
const APP_ORIGIN_RE = /^https:\/\/app\.beekeepingit\.local/;

/**
 * Self-service registration e2e (#366, FR-ONB-1/2/3, FR-AU-1, NFR-SEC-1,
 * NFR-TST-1). Proves, against the live stack, that:
 *
 *   1. a user with NO invitation can register with an email address and
 *      password through the IdP's enrollment flow, reached from the login
 *      screen's own "Create account" action (#366 AC 1; the entry point
 *      itself is #647 — see startSignUp),
 *   2. the registration is HELD unverified on the emailed one-time link — no
 *      session, no token, and a pending invitation for the address stays
 *      unclaimable the whole time (AC 2/3),
 *   3. an abandoned registration self-heals at login: a plain login attempt
 *      with the new credentials is held at the authentication flow's own
 *      email stage (the #361 gate) and re-sends a fresh link — it never
 *      yields a session while unverified,
 *   4. opening the emailed link completes enrollment end to end: the
 *      verified-stamp lands (`email_verified: true` in the real id_token),
 *      the preserved ?next returns the browser into the pending OAuth
 *      authorize, and the app's ordinary first-sign-in onboarding takes over
 *      (FR-ONB-1 profile → invitation auto-claim / org creation, AC 4),
 *   5. onboarding to a NEW organization works for a registered user, and the
 *      creator lands as `admin` (FR-ONB-2, D-3) — and, that being the one
 *      place this suite has two organizations, PowerSync sends neither of
 *      them the other's rows (FR-TEN-2, #897),
 *   6. registering with an EXISTING account's email address grants nothing:
 *      it creates a distinct, unlinked account (different `sub`) with no
 *      memberships, and the original account is untouched (AC 2's
 *      no-claim/no-merge reduction — account linking itself is #364),
 *   7. opening the emailed link where another account is signed in keeps that
 *      account, says which one it is, and lets the person sign out and into the
 *      new one (#1116).
 *
 * Same opt-in switch as verification.spec.ts: requires the Mailpit sink
 * (E2E_MAILPIT_URL, port-forwarded by helm-e2e.yml) and a blueprint-seeded
 * stack. All accounts it registers are created BY this spec with a per-run unique
 * suffix. It signs in as the seed admin, and leaves the seed users' state as it
 * was (slice.spec.ts and verification.spec.ts, which run after this file
 * alphabetically, depend on it).
 *
 * Test 3 is fully self-contained (registers its own "victim") so a CI retry
 * in a fresh worker — where this module's state from earlier tests is gone —
 * still tests what it claims to test.
 */

const ADMIN_USER = process.env.E2E_USER ?? "test.beekeeper@beekeepingit.local";
const ADMIN_PASS = process.env.E2E_PASS ?? "dev-password123";

// Per-worker unique suffix: usernames/emails must not collide with a previous
// attempt's accounts (usernames are unique at the IdP). A failed test retries
// in a fresh worker process, which re-evaluates this to a new value.
const RUN = `${Date.now()}`;
// >= 12 chars — the blueprint's enrollment password policy (length-only
// static rule). Dev/CI-grade, same posture as the seeded dev-password123.
const PASSWORD = "reg-password-123456";
const INVITEE_USERNAME = `reg.invitee.${RUN}`;
const INVITEE_EMAIL = `reg.invitee.${RUN}@beekeepingit.local`;
const FOUNDER_USERNAME = `reg.founder.${RUN}`;
const FOUNDER_EMAIL = `reg.founder.${RUN}@beekeepingit.local`;
const VICTIM_USERNAME = `reg.victim.${RUN}`;
const VICTIM_EMAIL = `reg.victim.${RUN}@beekeepingit.local`;
const SQUATTER_USERNAME = `reg.squatter.${RUN}`;
const SECOND_USERNAME = `reg.second.${RUN}`;
const SECOND_EMAIL = `reg.second.${RUN}@beekeepingit.local`;

// The dev/CI seed admin's pinned sub (blueprint `upn`) — registered users'
// subs must never collide with it.
const SEED_SUB = "11111111-1111-4111-8111-111111111111";
const UUID_V4 = /^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i;

/**
 * From the app's login screen, start registration through the screen's own
 * "Create account" action (#647, FR-ONB-1/FR-UX-1) and land on the IdP's
 * enrollment flow.
 *
 * This is the assertion #647 is really about, so it is made here rather than
 * only in widget tests. Until #647 the app had no such control: this helper
 * clicked "Sign in" and then hunted for the IdP login page's "Need an account?
 * Sign up." link, which is what the login copy told real users to do. That
 * link still exists (the identification stage renders it because the blueprint
 * sets its enrollment_flow) and is still the fall-back for a deployment that
 * configures no OIDC_REGISTRATION_URL — it is simply no longer the way in.
 *
 * What must NOT change is the ?next chain: the action builds the same OAuth
 * authorize request as "Sign in" and hands it to the enrollment flow as an
 * origin-relative ?next, which the flow preserves all the way through the
 * emailed link, so completing registration lands back IN THE APP (AC 4). The
 * assertions below pin exactly that — a "Create account" button that reached
 * the flow WITHOUT carrying the authorize request would still show the
 * enrollment form and then strand the user at the IdP.
 */
async function startSignUp(page: Page) {
  await gotoAppRoot(page);
  await enableSemantics(page);
  const createAccount = page.getByRole("button", { name: /create account/i });
  await createAccount.waitFor({ state: "visible", timeout: 60_000 });
  await createAccount.click();

  await page.waitForURL(
    (url) =>
      AUTH_ORIGIN_RE.test(url.origin) &&
      url.pathname.startsWith("/if/flow/beekeepingit-enrollment"),
    { timeout: 30_000 },
  );

  // The pending authorize request rode along, relative, under `next` — this is
  // what makes enrollment finish in the app instead of on the IdP's user page.
  const next = new URL(page.url()).searchParams.get("next");
  expect(next).toBeTruthy();
  expect(next!.startsWith("/")).toBe(true);
  const authorize = new URL(next!, page.url());
  expect(authorize.pathname).toContain("/authorize");
  expect(authorize.searchParams.get("response_type")).toBe("code");
  expect(authorize.searchParams.get("code_challenge_method")).toBe("S256");
  expect(authorize.searchParams.get("code_challenge")).toBeTruthy();
  expect(authorize.searchParams.get("state")).toBeTruthy();
}

/**
 * Fills and submits the enrollment prompt (username/email/password/repeat).
 * Fields are located by the placeholders the blueprint declares — stable,
 * and unlike labels they carry no required-marker decoration.
 */
async function submitEnrollmentForm(page: Page, username: string, email: string) {
  const usernameField = page.getByPlaceholder("Username", { exact: true });
  await usernameField.waitFor({ state: "visible", timeout: 30_000 });
  await usernameField.fill(username);
  await page.getByPlaceholder("Email", { exact: true }).fill(email);
  await page.getByPlaceholder("Password", { exact: true }).fill(PASSWORD);
  await page.getByPlaceholder("Password (repeat)", { exact: true }).fill(PASSWORD);
  await submitButton(page).first().click();
}

/**
 * Asserts the enrollment was accepted and is now HELD at the email stage:
 * still on the auth host (no session, not back in the app) AND past the
 * prompt (its fields are gone — a validation error would re-serve them, which
 * would make a bare host check pass trivially). The actual send is proven by
 * the caller's Mailpit poll.
 */
async function expectHeldAtEmailStage(page: Page) {
  await expect(page).toHaveURL(AUTH_ORIGIN_RE, { timeout: 30_000 });
  await expect(page.getByPlaceholder("Username", { exact: true })).toHaveCount(0, {
    timeout: 30_000,
  });
}

/**
 * Opens the emailed one-time link in a new tab of `into`, as a mail app does (#1105), and passes
 * Authentik's consent interstitial (its email-scanner guard, same handling as
 * verification.spec.ts).
 */
async function openEmailedLink(into: BrowserContext, link: string): Promise<Page> {
  const page = await into.newPage();
  await page.goto(link);
  // Inside the provider's own element, so it is never the app's "Continue" (#1116).
  const continueButton = page
    .locator("ak-flow-executor")
    .getByRole("button", { name: /continue|confirm|authorize|next/i });
  if (
    await continueButton
      .first()
      .waitFor({ state: "visible", timeout: 15_000 })
      .then(() => true)
      .catch(() => false)
  ) {
    await continueButton.first().click();
  }
  return page;
}

/**
 * Opens the emailed link and expects the whole tail of the journey to complete: verified-stamp →
 * user_login → preserved ?next → OAuth authorize → back on the app origin with a REAL
 * `email_verified: true` id_token.
 *
 * `into` is the browser that opens it: the one that registered, unless given. Returns the new tab.
 */
async function completeViaEmailedLink(
  registering: Page,
  link: string,
  email: string,
  into: BrowserContext = registering.context(),
): Promise<Page> {
  const page = await openEmailedLink(into, link);
  await expectLoginCompleted(page, email);
  return page;
}

// Flutter-web text entry with the same dropped-keystroke workaround
// slice.spec.ts uses (clear first, then type with a small delay).
async function typeInto(page: Page, field: ReturnType<Page["getByLabel"]>, value: string) {
  await field.first().waitFor({ state: "visible", timeout: 30_000 });
  await field.first().click();
  await page.keyboard.press("Control+A");
  await page.keyboard.press("Delete");
  await page.keyboard.press("Backspace");
  await page.keyboard.type(value, { delay: 50 });
}

/**
 * Completes the FR-ONB-1 profile step (the app routes a fresh, verified user
 * here on first sign-in).
 *
 * The address is NOT typed: it is the IdP-verified one, seeded server-side
 * from the token and rendered read-only. Asserting it is on screen before
 * saving is therefore the live-stack regression test for the seeding itself —
 * nothing here typed that address, so it can only have come from the token.
 */
async function completeProfile(page: Page, name: string, expectedEmail: string) {
  await page.waitForURL(/\/profile/, { timeout: 60_000 });
  await enableSemantics(page);
  await typeInto(page, page.getByLabel("Name", { exact: true }), name);
  // Substring, not exact: the value is rendered read-only under a single
  // combined semantics label ("Account email: <address>") rather than as bare
  // text, so a screen reader announces it once instead of twice. The address
  // still has to be THERE — and nothing in this test typed it.
  await expect(page.getByText(expectedEmail, { exact: false })).toBeVisible();
  await page.getByText("Save profile", { exact: true }).click();
}

/**
 * Opens the page behind the app's "Manage account" link with the browser's provider session (#895).
 * Authentik refuses that page to users of its type `external`.
 */
async function expectAccountPageOpens(page: Page) {
  await page.goto("https://auth.beekeepingit.local:8443/if/user/#/settings");
  await expect(page.getByText("Change your password")).toBeVisible({ timeout: 60_000 });
}

// The two-organization check below only has rows in some of the synced tables.
// This one covers the rest (#897, FR-TEN-2): every Sync Rules query must filter on
// the bucket's organization, and that organization must come from the signed token.
test("every PowerSync query is limited to the token's organization", () => {
  const values = readFileSync(
    join(__dirname, "../../../infra/helm/beekeepingit/charts/powersync/values.yaml"),
    "utf8",
  );
  const rules = values
    .slice(values.indexOf("\nsyncConfig:"), values.indexOf("\nglobal:"))
    .replace(/^\s*#.*$/gm, "");

  const buckets = rules.match(/^ {4}\w+:\s*$/gm) ?? [];
  const parameters = rules.match(/^ {6}parameters:.*$/gm) ?? [];
  expect(buckets.length).toBeGreaterThan(0);
  expect(parameters.map((line) => line.trim())).toEqual(
    buckets.map(() => "parameters: SELECT request.jwt() ->> 'organization_id' AS organization_id"),
  );

  const queries = rules.split(/^ {8}- /m).slice(1);
  expect(queries.length).toBeGreaterThan(0);
  const unscoped = queries.filter(
    (query) =>
      !/ WHERE (organization_id|id) = bucket\.organization_id(\s+AND deleted_at IS NULL)?\s*$/.test(
        query,
      ),
  );
  expect(unscoped).toEqual([]);
});

test.describe("self-service registration (#366)", () => {
  // The seed admin's bearer from the first test, reused by the second: a sign-in
  // spends about 8 of the 100 requests the gateway's per-address limit (#416)
  // lets this whole suite burst through, and a drained bucket hangs whichever
  // spec signs in next. Empty in a retry's fresh worker, which signs in instead.
  let seedAdminToken = "";

  test.skip(
    !MAILPIT_URL,
    "E2E_MAILPIT_URL not set — needs a fresh blueprint-seeded stack + the Mailpit sink port-forwarded (helm-e2e.yml)",
  );

  test("register without an invitation → held unverified (pending invitation unclaimable) → verify → onboarding joins the inviting org", async ({
    page,
    request,
    browser,
  }) => {
    // One admin login + the registration + a held login attempt + the link
    // completion + onboarding, plus two Mailpit polls — budget like
    // verification.spec.ts's long test.
    test.setTimeout(480_000);

    // ── As the seeded org admin, invite the address about to register ─────
    // (FR-ONB-3/#170: the accept-on-login gate this spec integrates with —
    // the invitation exists BEFORE the account does.)
    const admin = await loginAndCaptureToken(browser, ADMIN_USER, ADMIN_PASS);
    seedAdminToken = admin.token;
    try {
      const me = await apiJson(admin.page, admin.token, "GET", "/organizations/me");
      expect(me.status).toBe(200);
      const orgId = me.json.id as string;

      const created = await apiJson(
        admin.page,
        admin.token,
        "POST",
        `/organizations/${orgId}/invitations`,
        { email: INVITEE_EMAIL, role: "user" },
      );
      expect(created.status).toBe(201);

      // Capture the registrant's own bearer once their login eventually
      // completes, for the /organizations/me assertions at the end.
      let userToken = "";
      page.context().on("request", (req) => {
        const auth = req.headers()["authorization"];
        if (auth?.startsWith("Bearer ") && req.url().includes("/v1/")) {
          userToken = auth.slice("Bearer ".length);
        }
      });

      // ── Register through the app's own "Create account" action (AC 1) ───
      const inboxBefore = await messageIdsTo(request, INVITEE_EMAIL);
      await startSignUp(page);
      await submitEnrollmentForm(page, INVITEE_USERNAME, INVITEE_EMAIL);
      await expectHeldAtEmailStage(page);

      // The enrollment verification email arrives through the real SMTP path.
      // Captured BEFORE the login attempt below sends a second one, and
      // baselined against the pre-registration inbox so a stale message can
      // never be mistaken for it.
      const enrollmentLink = await pollForVerificationLink(request, INVITEE_EMAIL, {
        notIn: inboxBefore,
      });
      expect(enrollmentLink).toContain("auth.beekeepingit.local");
      const emailsAfterEnrollment = await countMessagesTo(request, INVITEE_EMAIL);

      // While held, the invitation is untouchable (AC 3): no login can
      // complete for this address, so nothing can present a verified claim —
      // the admin still sees it pending.
      expect(await invitationStatus(admin.page, admin.token, orgId, INVITEE_EMAIL)).toBe("pending");

      // ── An unverified registration cannot log in either (AC 2/3) ──────────
      // A plain login attempt with the just-registered credentials is held at
      // the AUTHENTICATION flow's email stage (#361's gate — the recovery
      // path for an abandoned registration) and re-sends a fresh link; it
      // never reaches the app.
      const attempt = await browser.newContext();
      try {
        const attemptPage = await attempt.newPage();
        await submitIdpCredentials(attemptPage, INVITEE_USERNAME, PASSWORD);
        await expect(attemptPage).toHaveURL(AUTH_ORIGIN_RE, { timeout: 30_000 });
        // The re-sent link is the self-heal proof (a fresh email for the
        // address, on top of the enrollment one).
        await expect
          .poll(() => countMessagesTo(request, INVITEE_EMAIL), { timeout: 60_000 })
          .toBeGreaterThan(emailsAfterEnrollment);
      } finally {
        await attempt.close();
      }

      // Still pending — the held login attempt changed nothing.
      expect(await invitationStatus(admin.page, admin.token, orgId, INVITEE_EMAIL)).toBe("pending");

      // ── Open the enrollment link: verified, logged in, back in the app ────
      const tab = await completeViaEmailedLink(page, enrollmentLink, INVITEE_EMAIL);
      const claims = await readIdTokenClaims(tab);
      // The enrollment flow assigned a UUID `sub` (upn policy — the
      // oidc-integration.md §4 forward-requirement), distinct from the seed's.
      expect(claims.sub).toMatch(UUID_V4);
      expect(claims.sub).not.toBe(SEED_SUB);

      // ── Onboarding proceeds as any first sign-in (AC 4, FR-ONB-1/3) ───────
      // Profile first; the org gate then auto-claims the (now claimable)
      // pending invitation on its GET /organizations/me, so the router lands
      // on the Home tab (/home, D-35/#658) — joined, not prompted to create
      // an org.
      await completeProfile(tab, "Reg Invitee", INVITEE_EMAIL);
      await tab.waitForURL(/\/home/, { timeout: 60_000 });

      await expect.poll(() => userToken, { timeout: 30_000 }).not.toBe("");
      const mine = await apiJson(tab, userToken, "GET", "/organizations/me");
      expect(mine.status).toBe(200);
      expect(mine.json.id).toBe(orgId);
      expect(mine.json.role).toBe("user");
      await expect
        .poll(() => invitationStatus(admin.page, admin.token, orgId, INVITEE_EMAIL), {
          timeout: 30_000,
        })
        .toBe("accepted");

      await expectAccountPageOpens(tab);
      // helm-e2e.yml made this seed user `external`, like everyone who registered before #895.
      await expectAccountPageOpens(admin.page);
    } finally {
      await admin.context.close();
    }
  });

  test("register → verify → full onboarding to a new organization; the creator is admin (D-3), and neither org syncs the other's rows (FR-TEN-2)", async ({
    page,
    request,
    browser,
  }) => {
    // The sync check adds a few API calls, and an admin login on a retry.
    test.setTimeout(480_000);

    // The link opens in a browser that has never seen the app (#1105).
    const otherBrowser = await browser.newContext();
    let userToken = "";
    otherBrowser.on("request", (req) => {
      const auth = req.headers()["authorization"];
      if (auth?.startsWith("Bearer ") && req.url().includes("/v1/")) {
        userToken = auth.slice("Bearer ".length);
      }
    });

    // ── Register + verify (no invitation exists for this address) ─────────
    const inboxBefore = await messageIdsTo(request, FOUNDER_EMAIL);
    await startSignUp(page);
    await submitEnrollmentForm(page, FOUNDER_USERNAME, FOUNDER_EMAIL);
    await expectHeldAtEmailStage(page);
    const link = await pollForVerificationLink(request, FOUNDER_EMAIL, { notIn: inboxBefore });
    const tab = await completeViaEmailedLink(page, link, FOUNDER_EMAIL, otherBrowser);
    expect((await readIdTokenClaims(tab)).sub).toMatch(UUID_V4);

    // ── FR-ONB-1 profile, then FR-ONB-2 org creation ──────────────────────
    // With no invitation to claim, the org gate routes to /organization/new.
    await completeProfile(tab, "Reg Founder", FOUNDER_EMAIL);
    await tab.waitForURL(/\/organization\/new/, { timeout: 60_000 });
    await enableSemantics(tab);
    await typeInto(tab, tab.getByLabel("Organisation name", { exact: true }), `Reg Org ${RUN}`);
    await tab.getByText("Create organisation", { exact: true }).click();
    // Post-onboarding the app now lands on the Home tab (/home, D-35/#658) —
    // the summary a brand-new org needs most, its Tasks list being empty.
    await tab.waitForURL(/\/home/, { timeout: 60_000 });
    await enableSemantics(tab);
    await expect(tab.getByRole("heading", { name: "Home" })).toBeVisible({
      timeout: 30_000,
    });

    // D-3: the creator became the org's admin.
    await expect.poll(() => userToken, { timeout: 30_000 }).not.toBe("");
    const mine = await apiJson(tab, userToken, "GET", "/organizations/me");
    expect(mine.status).toBe(200);
    expect(mine.json.role).toBe("admin");

    // ── FR-TEN-2: PowerSync keeps the two organizations apart (#897) ──────
    // Taken once: the listener above records every bearer this page sends, and the
    // calls below send the admin's from it too.
    const founderToken = userToken;
    if (!seedAdminToken) {
      const admin = await loginAndCaptureToken(browser, ADMIN_USER, ADMIN_PASS);
      seedAdminToken = admin.token;
      await admin.context.close();
    }
    const cleanups: Array<() => Promise<unknown>> = [];
    try {
      const seedOrg = await apiJson(tab, seedAdminToken, "GET", "/organizations/me");
      expect(seedOrg.status).toBe(200);
      const devices = [
        { token: seedAdminToken, orgId: seedOrg.json.id as string },
        { token: founderToken, orgId: mine.json.id as string },
      ].map((device) => ({ ...device, apiaryId: randomUUID() }));
      expect(devices[0].orgId).not.toBe(devices[1].orgId);

      for (const device of devices) {
        const created = await apiJson(tab, device.token, "POST", "/apiaries", {
          id: device.apiaryId,
          name: `Isolation ${RUN}`,
          location: { type: "Point", coordinates: [-8.0, 39.5] },
        });
        expect(created.status).toBe(201);
        cleanups.push(() => apiJson(tab, device.token, "DELETE", `/apiaries/${device.apiaryId}`));
      }

      // Both apiaries must have reached PowerSync before anything is asserted
      // absent, or a leaked row could simply not have been replicated yet.
      for (const device of devices) {
        await expect(async () => {
          const rows = await downloadSyncedRows(tab, device.token);
          expect(rows.map((row) => row.id)).toContain(device.apiaryId);
        }).toPass({ timeout: 90_000 });
      }

      for (const device of devices) {
        const rows = await downloadSyncedRows(tab, device.token);
        expect(rows.map((row) => row.id)).toContain(device.apiaryId);
        const foreign = rows
          .filter((row) => {
            const owner = row.table === "organizations" ? row.id : row.columns.organization_id;
            return owner !== device.orgId;
          })
          .map((row) => `${row.table}/${row.id}`);
        expect(foreign, `rows of another organization sent to ${device.orgId}`).toEqual([]);
      }
    } finally {
      for (const cleanup of cleanups) await cleanup().catch(() => {});
    }
  });

  test("registering with an existing account's email creates a distinct account and grants nothing (AC 2)", async ({
    page,
    request,
    browser,
  }) => {
    test.setTimeout(480_000);

    // ── Self-contained victim: register + verify a fresh account ──────────
    // (Not one of the earlier tests' users, so a CI retry in a fresh worker —
    // where this module's state is re-created — still holds.)
    const victimInboxBefore = await messageIdsTo(request, VICTIM_EMAIL);
    await startSignUp(page);
    await submitEnrollmentForm(page, VICTIM_USERNAME, VICTIM_EMAIL);
    await expectHeldAtEmailStage(page);
    const victimLink = await pollForVerificationLink(request, VICTIM_EMAIL, {
      notIn: victimInboxBefore,
    });
    const victimTab = await completeViaEmailedLink(page, victimLink, VICTIM_EMAIL);
    const victimSub = (await readIdTokenClaims(victimTab)).sub as string;
    expect(victimSub).toMatch(UUID_V4);

    // ── The squatter registers with the VICTIM's email ────────────────────
    // Allowed (upstream default — no uniqueness policy, so no new
    // account-existence signal either), but held unverified like any other
    // registration: without inbox control this account can never log in.
    const squatter = await browser.newContext();
    try {
      const squatterPage = await squatter.newPage();
      let squatterToken = "";
      squatter.on("request", (req) => {
        const auth = req.headers()["authorization"];
        if (auth?.startsWith("Bearer ") && req.url().includes("/v1/")) {
          squatterToken = auth.slice("Bearer ".length);
        }
      });
      // Baseline the shared inbox BEFORE the squatter registers: the
      // victim's earlier verification email sits in the same Mailpit
      // mailbox, and its one-time link is already consumed — polling
      // without the baseline raced the squatter's own (slower) delivery
      // and grabbed that stale link, which restarts the flow at the IdP
      // instead of completing it (the original red run's exact failure).
      const sharedInboxBefore = await messageIdsTo(request, VICTIM_EMAIL);
      await startSignUp(squatterPage);
      await submitEnrollmentForm(squatterPage, SQUATTER_USERNAME, VICTIM_EMAIL);
      await expectHeldAtEmailStage(squatterPage);

      // Complete the squatter's verification via the sink — in CI, Mailpit
      // makes us the inbox owner for every address, so this deliberately
      // simulates the WORST case (the mail somehow reached the attacker).
      // Even then: a distinct, unlinked account — never the victim's.
      const squatterLink = await pollForVerificationLink(request, VICTIM_EMAIL, {
        notIn: sharedInboxBefore,
      });
      const squatterTab = await completeViaEmailedLink(squatterPage, squatterLink, VICTIM_EMAIL);
      const squatterClaims = await readIdTokenClaims(squatterTab);
      expect(squatterClaims.sub).toMatch(UUID_V4);
      expect(squatterClaims.sub).not.toBe(victimSub);

      // Nothing inherited: the squatter is a fresh, org-less user routed to
      // first-sign-in onboarding, and the API agrees (404 — no membership,
      // no claimable invitation).
      await squatterTab.waitForURL(/\/profile/, { timeout: 60_000 });
      await expect.poll(() => squatterToken, { timeout: 30_000 }).not.toBe("");
      const squatterOrg = await apiJson(squatterTab, squatterToken, "GET", "/organizations/me");
      expect(squatterOrg.status).toBe(404);
    } finally {
      await squatter.close();
    }

    // ── The victim's account is untouched ─────────────────────────────────
    // A fresh login still completes (no forced re-verification — no new email
    // for the address) and resolves to the SAME subject.
    const before = await countMessagesTo(request, VICTIM_EMAIL);
    const recheck = await browser.newContext();
    try {
      const recheckPage = await recheck.newPage();
      await submitIdpCredentials(recheckPage, VICTIM_USERNAME, PASSWORD);
      await expectLoginCompleted(recheckPage, VICTIM_EMAIL);
      expect((await readIdTokenClaims(recheckPage)).sub).toBe(victimSub);
      expect(await countMessagesTo(request, VICTIM_EMAIL)).toBe(before);
    } finally {
      await recheck.close();
    }
  });

  // helm-e2e.yml runs this one on its own, after a quiet spell: the emailed link goes through the
  // enrollment flow, whose share of the gateway's limit (#416) the registrations above use up.
  test("the link opened where another account is signed in keeps that account, says so, and lets the person change (#1116)", async ({
    page,
    request,
    browser,
  }) => {
    test.setTimeout(480_000);

    const signedIn = await browser.newContext();
    try {
      const earlier = await signedIn.newPage();
      await submitIdpCredentials(earlier, ADMIN_USER, ADMIN_PASS);
      await earlier.waitForURL(APP_ORIGIN_RE, { timeout: 60_000 });
      const seed = await readIdTokenClaims(earlier);
      // Kept open: a sign-out in another tab has to end its session too (#982, D-38).
      const earlierHome = earlier.getByRole("heading", { name: "Home" });
      const earlierSignIn = earlier.getByRole("button", { name: /sign in/i });
      await expect(async () => {
        await enableSemantics(earlier);
        await expect(earlierHome).toBeVisible({ timeout: 1_000 });
      }).toPass({ timeout: 60_000 });

      const inboxBefore = await messageIdsTo(request, SECOND_EMAIL);
      await startSignUp(page);
      await submitEnrollmentForm(page, SECOND_USERNAME, SECOND_EMAIL);
      await expectHeldAtEmailStage(page);
      const link = await pollForVerificationLink(request, SECOND_EMAIL, { notIn: inboxBefore });

      const tab = await openEmailedLink(signedIn, link);
      await tab.waitForURL(APP_ORIGIN_RE, { timeout: 60_000 });
      await enableSemantics(tab);
      await expect(
        tab.getByRole("heading", { name: `You are signed in as ${seed.email}` }),
      ).toBeVisible({ timeout: 60_000 });
      expect((await readIdTokenClaims(tab)).sub).toBe(seed.sub);

      // The provider's page first, then the way back, as a sign-out goes.
      const atProvider = tab.waitForEvent("framenavigated", {
        predicate: (frame) => frame === tab.mainFrame() && AUTH_ORIGIN_RE.test(frame.url()),
        timeout: 60_000,
      });
      await tab.getByRole("button", { name: "Sign out", exact: true }).click();
      await atProvider;
      await waitForUrlCommitted(tab, APP_ORIGIN_RE, 30_000);
      // No press and no reload in the first tab.
      await expect(earlierSignIn).toBeVisible({ timeout: 30_000 });

      // The provider's session is over too: it asks who is signing in.
      await enableSemantics(tab);
      await tab.getByRole("button", { name: /sign in/i }).click();
      await tab.waitForURL(AUTH_ORIGIN_RE, { timeout: 60_000 });
      await expect(tab.getByLabel(/username|email/i).first()).toBeVisible({ timeout: 30_000 });
      await submitAuthentikForm(tab, SECOND_USERNAME, PASSWORD);
      await expectLoginCompleted(tab, SECOND_EMAIL);
      await expect(earlierSignIn).toBeVisible();
    } finally {
      await signedIn.close();
    }
  });
});
