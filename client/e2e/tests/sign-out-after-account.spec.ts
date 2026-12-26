import { test, expect } from "./fixtures";
import type { Locator, Page } from "@playwright/test";
import {
  ADMIN_ORIGIN,
  adminSignIn,
  APP_ORIGIN_RE,
  AUTH_ORIGIN_RE,
  enableSemantics,
  scrollFlutterViewTo,
  submitIdpCredentials,
  waitForUrlCommitted,
} from "./helpers";

/**
 * Sign-out must end the provider's session even when the person has opened
 * "Manage account" first (#958, FR-AU-1, NFR-SEC-1).
 *
 * That page leaves an unfinished flow in the provider's browser session, and
 * authentik then answers end-session with a bare "Logout successful" page and
 * ends nothing: the next "Sign in" went straight in, with no password. Every
 * other sign-out test skips the account page, which is why none of them saw it.
 */
const TEST_USER = process.env.E2E_USER ?? "test.beekeeper@beekeepingit.local";
const TEST_PASS = process.env.E2E_PASS ?? "dev-password123";
const ACCOUNT_PAGE = "https://auth.beekeepingit.local:8443/if/user/#/settings";

/**
 * The account page in its own tab, as both apps open it. Its text and its flow load separately,
 * and only the flow matters here, so wait for that too: otherwise sign-out could win the race.
 */
async function openAccountPage(page: Page) {
  const account = await page.context().newPage();
  const flowStarted = account.waitForResponse(
    (r) => r.url().includes("/api/v3/flows/executor/default-user-settings-flow/") && r.ok(),
    { timeout: 60_000 },
  );
  await account.goto(ACCOUNT_PAGE);
  await flowStarted;
  await expect(account.getByText("Change your password")).toBeVisible({ timeout: 60_000 });
}

/**
 * Clicks `signOut` and waits for the whole round trip. The app shows its own login screen for a
 * moment BEFORE the browser leaves for the provider, so that screen alone proves nothing: wait
 * for the provider's page first, and only then for the way back.
 */
async function signOutAndReturn(page: Page, signOut: Locator, app: RegExp) {
  const atProvider = page.waitForEvent("framenavigated", {
    predicate: (frame) => frame === page.mainFrame() && AUTH_ORIGIN_RE.test(frame.url()),
    timeout: 60_000,
  });
  await signOut.click();
  await atProvider;
  await waitForUrlCommitted(page, app, 30_000);
}

async function expectPasswordIsAskedFor(page: Page) {
  await page.getByRole("button", { name: /sign in/i }).click();
  await page.waitForURL(AUTH_ORIGIN_RE, { timeout: 60_000 });
  await expect(page.getByLabel(/username|email/i).first()).toBeVisible({ timeout: 30_000 });
}

test.describe("sign-out after opening the account page (#958)", () => {
  test("the admin app returns to its login screen and asks for the password again", async ({
    page,
  }) => {
    test.skip(!ADMIN_ORIGIN, "E2E_ADMIN_ORIGIN not set — no admin app is served in this run");
    await adminSignIn(page, TEST_USER, TEST_PASS);
    const signOut = page.getByRole("button", { name: /sign out/i });
    await expect(signOut).toBeVisible({ timeout: 30_000 });
    await openAccountPage(page);

    await signOutAndReturn(page, signOut, /^https:\/\/admin\.beekeepingit\.local/);

    await expectPasswordIsAskedFor(page);
  });

  test("the PWA returns to its login screen and asks for the password again", async ({ page }) => {
    await submitIdpCredentials(page, TEST_USER, TEST_PASS);
    await waitForUrlCommitted(page, /\/home/);
    await enableSemantics(page);
    await openAccountPage(page);

    await page.getByRole("button", { name: "Account settings" }).click();
    await page.waitForURL(/\/account/, { timeout: 30_000 });
    await enableSemantics(page);
    const signOut = page.getByRole("button", { name: "Sign out" });
    await scrollFlutterViewTo(page, signOut);
    await signOutAndReturn(page, signOut, APP_ORIGIN_RE);

    await enableSemantics(page);
    await expectPasswordIsAskedFor(page);
  });
});
