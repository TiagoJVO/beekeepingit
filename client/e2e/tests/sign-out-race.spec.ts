import { test, expect } from "./fixtures";
import {
  AUTH_ORIGIN_RE,
  enableSemantics,
  scrollFlutterViewTo,
  submitIdpCredentials,
  waitForUrlCommitted,
} from "./helpers";

/**
 * A new sign-in cannot replace a sign-out that is still on its way to the provider (#1106,
 * FR-AU-1, NFR-SEC-1). The provider's first answer is held back, as on a slow connection.
 */
const TEST_USER = process.env.E2E_USER ?? "test.beekeeper@beekeepingit.local";
const TEST_PASS = process.env.E2E_PASS ?? "dev-password123";

test("signing in while a slow sign-out is leaving still asks for the password", async ({
  page,
}) => {
  await submitIdpCredentials(page, TEST_USER, TEST_PASS);
  await waitForUrlCommitted(page, /\/home/);
  await enableSemantics(page);

  let release = () => {};
  const released = new Promise<void>((resolve) => (release = resolve));
  const isCancelStep = (url: URL) =>
    AUTH_ORIGIN_RE.test(url.href) && url.pathname === "/flows/-/cancel/";
  await page.route(isCancelStep, async (route) => {
    await released;
    // Refused when another navigation has replaced this one, which is the fault.
    await route.continue().catch(() => {});
  });

  await page.getByRole("button", { name: "Account settings" }).click();
  await page.waitForURL(/\/account/, { timeout: 30_000 });
  await enableSemantics(page);
  const signOut = page.getByRole("button", { name: "Sign out" });
  await scrollFlutterViewTo(page, signOut);
  const leaving = page.waitForRequest((request) => isCancelStep(new URL(request.url())));
  await signOut.click();
  await leaving;
  await expect.poll(() => page.url(), { timeout: 30_000 }).not.toMatch(/\/account/);

  // Press "Sign in" if the screen offers it while the sign-out is still held. It must not: the
  // app says it is signing out until the browser has left.
  const signIn = page.getByRole("button", { name: /sign in/i });
  const offered = await signIn
    .waitFor({ state: "visible", timeout: 5_000 })
    .then(() => true)
    .catch(() => false);
  if (offered) {
    await signIn.click({ noWaitAfter: true });
    await page.waitForTimeout(3_000);
  }

  const atProvider = page.waitForEvent("framenavigated", {
    predicate: (frame) => frame === page.mainFrame() && AUTH_ORIGIN_RE.test(frame.url()),
    timeout: 60_000,
  });
  if (!offered) {
    await expect(page.getByText("Signing out")).toBeVisible();
    expect(page.url()).not.toMatch(/\/login/);
  }
  release();
  if (!offered) {
    await atProvider;
  } else {
    atProvider.catch(() => {});
  }

  await waitForUrlCommitted(page, /^https:\/\/app\.beekeepingit\.local/, 30_000);
  await enableSemantics(page);
  await expect(signIn, "signed in again without being asked for the password").toBeVisible({
    timeout: 30_000,
  });
  await signIn.click();
  await page.waitForURL(AUTH_ORIGIN_RE, { timeout: 60_000 });
  await expect(page.getByLabel(/username|email/i).first()).toBeVisible({ timeout: 30_000 });
});
