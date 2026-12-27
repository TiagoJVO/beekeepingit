import type { Page } from "@playwright/test";
import { test, expect } from "./fixtures";
import {
  APP_ORIGIN_RE,
  AUTH_ORIGIN_RE,
  MAILPIT_URL,
  messageIdsTo,
  pollForVerificationLink,
  submitAuthentikForm,
  submitButton,
} from "./helpers";
import { createHash, randomBytes } from "node:crypto";

/**
 * Resetting a forgotten password, on the identity provider's own pages (#883,
 * FR-ONB-1, NFR-SEC-1, NFR-TST-1). The account is made by this spec, so no other
 * spec's user is touched. It needs the identity provider and Mailpit only: the
 * app is the address sign-in returns to, never driven.
 */
const AUTH = process.env.E2E_AUTH_ORIGIN ?? "https://auth.beekeepingit.local:8443";
const APP = process.env.E2E_BASE_URL ?? "https://app.beekeepingit.local:8443";
const RECOVERY = `${AUTH}/if/flow/beekeepingit-recovery/`;

const RUN = `${Date.now()}`;
const USERNAME = `reset.${RUN}`;
const EMAIL = `reset.${RUN}@beekeepingit.local`;
const OLD_PASSWORD = "old-password-123456";
const NEW_PASSWORD = "new-password-123456";

/** The app's own sign-in request: authorize with PKCE. */
function signInUrl() {
  const verifier = randomBytes(40).toString("base64url");
  const query = new URLSearchParams({
    client_id: "beekeepingit-pwa",
    redirect_uri: APP,
    response_type: "code",
    scope: "openid profile email",
    state: "s",
    code_challenge: createHash("sha256").update(verifier).digest("base64url"),
    code_challenge_method: "S256",
  });
  return `${AUTH}/application/o/authorize/?${query}`;
}

/** Sign-in reached the app with a code. */
function backInTheApp(page: Page) {
  return page.waitForRequest(
    (request) => APP_ORIGIN_RE.test(request.url()) && request.url().includes("code="),
    { timeout: 60_000 },
  );
}

/** The mail scanner guard, and whatever "continue" follows it. */
async function continueThrough(page: Page) {
  const button = page.getByRole("button", { name: /continue|confirm/i });
  await button.first().waitFor({ state: "visible", timeout: 30_000 });
  await button.first().click();
}

async function askForReset(page: Page, name: string) {
  await page
    .getByLabel(/email or username|username|email/i)
    .first()
    .fill(name);
  await submitButton(page).first().click();
  await expect(page.getByText(/check your inbox/i)).toBeVisible({ timeout: 30_000 });
}

test.describe("password reset (#883)", () => {
  test.skip(!MAILPIT_URL, "E2E_MAILPIT_URL not set — needs the Mailpit sink (helm-e2e.yml)");

  // Hands the gateway's per-address limit (#416) back to the specs that follow: the whole suite
  // shares one address, and Traefik gives a client idle for 61 seconds its full burst again.
  test.afterAll(async () => {
    await new Promise((resolve) => setTimeout(resolve, 65_000));
  });

  test("forgot → emailed link → new password → sign in; the old session ends", async ({
    page,
    request,
    browser,
  }) => {
    test.setTimeout(480_000);

    // A person with an account, still signed in on another device.
    const other = await browser.newContext();
    try {
      const otherPage = await other.newPage();
      await otherPage.goto(`${AUTH}/if/flow/beekeepingit-enrollment/`);
      await otherPage.getByPlaceholder("Username", { exact: true }).fill(USERNAME);
      await otherPage.getByPlaceholder("Email", { exact: true }).fill(EMAIL);
      await otherPage.getByPlaceholder("Password", { exact: true }).fill(OLD_PASSWORD);
      await otherPage.getByPlaceholder("Password (repeat)", { exact: true }).fill(OLD_PASSWORD);
      await submitButton(otherPage).first().click();
      await otherPage.goto(await pollForVerificationLink(request, EMAIL));
      await continueThrough(otherPage);
      await otherPage.waitForURL(/\/if\/user\//, { timeout: 60_000 });

      // Signed in, the reset page only says to sign out first.
      await otherPage.goto(RECOVERY);
      await expect(otherPage.getByText(/sign out first/i)).toBeVisible({ timeout: 30_000 });

      // Signed out: "Forgot password?" on the sign-in page.
      await page.goto(signInUrl());
      await page.getByRole("link", { name: /forgot/i }).click();
      const before = await messageIdsTo(request, EMAIL);
      await askForReset(page, EMAIL);
      const link = await pollForVerificationLink(request, EMAIL, { notIn: before });
      expect(link).toContain("/if/flow/beekeepingit-recovery/");

      await page.goto(link);
      await continueThrough(page);
      const password = page.getByPlaceholder("Password", { exact: true });
      await password.waitFor({ state: "visible", timeout: 30_000 });
      await password.fill(NEW_PASSWORD);
      await page.getByPlaceholder("Password (repeat)", { exact: true }).fill(NEW_PASSWORD);
      await submitButton(page).first().click();

      // Not signed in by the reset: back on the sign-in page, then into the app.
      await expect(page.getByLabel(/email or username|username|email/i).first()).toBeVisible({
        timeout: 30_000,
      });
      await expect(page).toHaveURL(AUTH_ORIGIN_RE);
      const arrived = backInTheApp(page);
      await submitAuthentikForm(page, EMAIL, NEW_PASSWORD);
      await arrived;

      // The other device has to sign in again.
      await otherPage.goto(`${AUTH}/if/user/`);
      await otherPage.waitForURL(/\/if\/flow\/default-authentication-flow\//, { timeout: 60_000 });
    } finally {
      await other.close();
    }
  });

  test("an unknown address gets the same page", async ({ page }) => {
    await page.goto(RECOVERY);
    await askForReset(page, `nobody.${RUN}@beekeepingit.local`);
  });
});
