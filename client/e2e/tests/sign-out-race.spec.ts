import { test, expect } from "./fixtures";
import {
  AUTH_ORIGIN_RE,
  enableSemantics,
  gotoAppRoot,
  scrollFlutterViewTo,
  submitIdpCredentials,
  waitForUrlCommitted,
} from "./helpers";

/**
 * A new sign-in cannot replace a sign-out that is still on its way to the provider (#1106,
 * FR-AU-1, NFR-SEC-1). The end-session request, which follows the provider's cancel step, is held
 * back, as on a slow connection.
 *
 * While a navigation is pending, Chromium answers no script, so every locator, `evaluate` and
 * screenshot waits until it ends: a locator can neither see nor press "Sign in" there. Only the
 * mouse and `page.url()` work, so the place of the button is measured before the sign-out.
 */
const TEST_USER = process.env.E2E_USER ?? "test.beekeeper@beekeepingit.local";
const TEST_PASS = process.env.E2E_PASS ?? "dev-password123";

const isEndSession = (href: string) =>
  AUTH_ORIGIN_RE.test(href) && new URL(href).pathname.endsWith("/end-session/");

test("signing in while a slow sign-out is leaving still asks for the password", async ({
  page,
}) => {
  const signIn = page.getByRole("button", { name: /sign in/i });
  await gotoAppRoot(page);
  await enableSemantics(page);
  await expect(signIn).toBeVisible({ timeout: 60_000 });
  const button = await signIn.boundingBox();
  if (!button) throw new Error("the Sign in button has no place on the screen");

  await submitIdpCredentials(page, TEST_USER, TEST_PASS);
  await waitForUrlCommitted(page, /\/home/);
  await enableSemantics(page);
  await page.getByRole("button", { name: "Account settings" }).click();
  await page.waitForURL(/\/account/, { timeout: 30_000 });
  await enableSemantics(page);

  // `page.route` never sees a redirect's second request, hence the DevTools protocol.
  const devtools = await page.context().newCDPSession(page);
  let held = false;
  let release = () => {};
  const released = new Promise<void>((resolve) => (release = resolve));
  devtools.on("Fetch.requestPaused", async ({ requestId, request }) => {
    if (isEndSession(request.url)) {
      held = true;
      await released;
    }
    // Refused when another navigation has replaced this one, which is the fault.
    await devtools.send("Fetch.continueRequest", { requestId }).catch(() => {});
  });
  await devtools.send("Fetch.enable", { patterns: [{ urlPattern: "*/end-session/*" }] });

  let endSession = "pending";
  page.on("response", (response) => {
    if (isEndSession(response.url())) endSession = "answered";
  });
  page.on("requestfailed", (request) => {
    if (isEndSession(request.url())) endSession = "replaced";
  });

  const signOut = page.getByRole("button", { name: "Sign out" });
  await scrollFlutterViewTo(page, signOut);
  await signOut.click({ noWaitAfter: true });
  await expect.poll(() => held, { timeout: 60_000 }).toBe(true);
  await expect.poll(() => page.url(), { timeout: 30_000 }).not.toMatch(/\/account/);
  // The next screen has to finish appearing, and nothing can be asked of the page meanwhile.
  await page.waitForTimeout(2_000);
  expect(endSession).toBe("pending");

  const shown = page.url();
  await page.mouse.click(button.x + button.width / 2, button.y + button.height / 2);
  // Long enough for a press that is obeyed to replace the sign-out, and well inside the 20 s after
  // which the app stops waiting for the browser to leave.
  await page.waitForTimeout(3_000);
  release();
  await expect
    .poll(() => endSession, {
      timeout: 30_000,
      message: "the new sign-in replaced the sign-out, so the provider's session was never ended",
    })
    .toBe("answered");
  expect(shown, "the app must say it is signing out, not offer a sign-in").toMatch(/\/leaving/);

  await waitForUrlCommitted(page, /^https:\/\/app\.beekeepingit\.local.*\/login/);
  await enableSemantics(page);
  await expect(signIn).toBeVisible();
  await signIn.click();
  await page.waitForURL(AUTH_ORIGIN_RE, { timeout: 60_000 });
  await expect(page.getByLabel(/username|email/i).first()).toBeVisible({ timeout: 30_000 });
});
