import { test, expect } from "./fixtures";
import type { Locator, Page } from "@playwright/test";
import {
  ADMIN_ORIGIN,
  adminSignIn,
  APP_ORIGIN_RE,
  AUTH_ORIGIN_RE,
  enableSemantics,
  gotoAppRoot,
  scrollFlutterViewTo,
  submitIdpCredentials,
  waitForUrlCommitted,
} from "./helpers";

/**
 * Sign-out after the provider's login session has ended (#981), and "Create
 * account" with an old login still open (#856) (FR-ONB-1, FR-UX-1, NFR-SEC-1).
 */
const TEST_USER = process.env.E2E_USER ?? "test.beekeeper@beekeepingit.local";
const TEST_PASS = process.env.E2E_PASS ?? "dev-password123";
const AUTH_ORIGIN = process.env.E2E_AUTH_ORIGIN ?? "https://auth.beekeepingit.local:8443";
const AUTH_HOST = new URL(AUTH_ORIGIN).hostname;
const ADMIN_ORIGIN_RE = /^https:\/\/admin\.beekeepingit\.local/;

/** Waits for the provider first: the app's own login screen shows before the browser leaves. */
async function signOutAndReturn(page: Page, signOut: Locator, app: RegExp) {
  const atProvider = page.waitForEvent("framenavigated", {
    predicate: (frame) => frame === page.mainFrame() && AUTH_ORIGIN_RE.test(frame.url()),
    timeout: 60_000,
  });
  await signOut.click();
  await atProvider;
  await waitForUrlCommitted(page, app, 60_000);
}

async function pwaSignOutButton(page: Page) {
  await page.getByRole("button", { name: "Account settings" }).click();
  await page.waitForURL(/\/account/, { timeout: 30_000 });
  await enableSemantics(page);
  const signOut = page.getByRole("button", { name: "Sign out" });
  await scrollFlutterViewTo(page, signOut);
  return signOut;
}

test("after the login session ended, signing out of both apps returns to each (#981)", async ({
  page,
  context,
}) => {
  test.skip(!ADMIN_ORIGIN, "E2E_ADMIN_ORIGIN not set — no admin app is served in this run");
  await adminSignIn(page, TEST_USER, TEST_PASS);
  const adminSignOut = page.getByRole("button", { name: /sign out/i });
  await expect(adminSignOut).toBeVisible({ timeout: 30_000 });

  // The provider's session is still open, so the field app goes straight in.
  const field = await context.newPage();
  await gotoAppRoot(field);
  await enableSemantics(field);
  await field.getByRole("button", { name: /sign in/i }).click();
  await waitForUrlCommitted(field, /\/home/);
  await enableSemantics(field);
  const fieldSignOut = await pwaSignOutButton(field);

  // The login session ends, as after its 8 hours.
  await context.clearCookies({ domain: AUTH_HOST });

  await signOutAndReturn(page, adminSignOut, ADMIN_ORIGIN_RE);
  await signOutAndReturn(field, fieldSignOut, APP_ORIGIN_RE);

  await enableSemantics(field);
  await field.getByRole("button", { name: /create account/i }).click();
  await expect(field.getByPlaceholder("Username", { exact: true })).toBeVisible({
    timeout: 60_000,
  });
});

test("a forged sign-out address is never followed (#981)", async ({ page }) => {
  const query = new URLSearchParams({
    id_token_hint: "forged",
    post_logout_redirect_uri: "https://evil.example/",
  });
  const response = await page.goto(
    `${AUTH_ORIGIN}/application/o/beekeepingit/end-session/?${query}`,
  );
  // Authentik's error page: not the address, and not the login page, which would carry the token.
  expect(response?.status()).toBe(400);
  expect(new URL(page.url()).hostname).toBe(AUTH_HOST);
});

test("Create account with an old login open ends it and shows the form (#856)", async ({
  page,
}) => {
  await submitIdpCredentials(page, TEST_USER, TEST_PASS);
  await waitForUrlCommitted(page, /\/home/);
  // A sign-out that never reached the provider: only the app forgets.
  await page.evaluate(() => {
    window.localStorage.clear();
    window.sessionStorage.clear();
  });

  await gotoAppRoot(page);
  await enableSemantics(page);
  await page.getByRole("button", { name: /create account/i }).click();
  await expect(page.getByPlaceholder("Username", { exact: true })).toBeVisible({
    timeout: 60_000,
  });
  const me = await page.evaluate(async () => (await fetch("/api/v3/core/users/me/")).status);
  expect(me).toBe(403);
});
