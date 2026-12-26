import { test, expect } from "./fixtures";
import type { Page } from "@playwright/test";
import {
  ADMIN_ORIGIN,
  adminSignIn,
  AUTH_ORIGIN_RE,
  redeemRefreshToken,
  waitForUrlCommitted,
} from "./helpers";

/**
 * The admin session against the real provider (#891, NFR-ROL-2, NFR-SEC-1, D-7).
 *
 * The 8-hour limits cannot be waited out here. What this proves is that the
 * provider does not rotate the admin refresh token, so renewing does not move
 * its expiry, and that its own login session is given 8 hours;
 * scripts/check-authorization-redirect-posture.sh holds the lifetimes behind
 * both.
 */
const TEST_USER = process.env.E2E_USER ?? "test.beekeeper@beekeepingit.local";
const TEST_PASS = process.env.E2E_PASS ?? "dev-password123";

interface StoredUser {
  access_token: string;
  refresh_token?: string;
  expires_at: number;
  profile: { iss: string };
}

const storedUser = (page: Page): Promise<StoredUser | null> =>
  page.evaluate(() => {
    const key = Object.keys(window.localStorage).find((k) => k.startsWith("oidc.user:"));
    return key ? (JSON.parse(window.localStorage.getItem(key)!) as StoredUser) : null;
  });

test.skip(!ADMIN_ORIGIN, "E2E_ADMIN_ORIGIN is not set");

test("an expired session renews with the same refresh token, which sign-out revokes", async ({
  page,
}) => {
  await adminSignIn(page, TEST_USER, TEST_PASS);
  const signOut = page.getByRole("button", { name: /sign out/i });
  await expect(signOut).toBeVisible({ timeout: 30_000 });

  // The login session at the provider ends 8 hours after the password, rather
  // than lasting as long as the browser stays open (a cookie with no expiry).
  const session = (await page.context().cookies()).find(
    (c) => c.name === "authentik_session" && c.domain.startsWith("auth."),
  );
  expect(session, "no authentik session cookie after sign-in").toBeTruthy();
  const secondsLeft = session!.expires - Date.now() / 1000;
  expect(secondsLeft).toBeGreaterThan(7 * 3600 + 50 * 60);
  expect(secondsLeft).toBeLessThanOrEqual(8 * 3600);

  const before = (await storedUser(page))!;
  expect(before.refresh_token, "the provider issued no refresh token").toBeTruthy();

  // As on coming back after the access token ran out.
  await page.evaluate(() => {
    const key = Object.keys(window.localStorage).find((k) => k.startsWith("oidc.user:"))!;
    const user = JSON.parse(window.localStorage.getItem(key)!) as { expires_at: number };
    user.expires_at = Math.floor(Date.now() / 1000) - 60;
    window.localStorage.setItem(key, JSON.stringify(user));
  });
  await page.reload();

  await expect(signOut).toBeVisible({ timeout: 30_000 });
  const after = (await storedUser(page))!;
  expect(after.access_token).not.toBe(before.access_token);
  expect(after.refresh_token, "the provider rotated the token, extending the session").toBe(
    before.refresh_token,
  );

  // The app's login screen can show before the browser leaves for the provider.
  const atProvider = page.waitForEvent("framenavigated", {
    predicate: (frame) => frame === page.mainFrame() && AUTH_ORIGIN_RE.test(frame.url()),
    timeout: 60_000,
  });
  await signOut.click();
  await atProvider;
  await waitForUrlCommitted(page, /^https:\/\/admin\./, 30_000);
  await expect(page.getByRole("button", { name: /sign in/i })).toBeVisible({ timeout: 30_000 });
  expect(await storedUser(page)).toBeNull();

  expect(
    await redeemRefreshToken(page, {
      token: before.refresh_token!,
      // The provider's token endpoint is a sibling of its per-application issuer.
      tokenEndpoint: new URL("../token/", before.profile.iss).toString(),
      clientId: "beekeepingit-admin",
    }),
  ).toEqual({ status: 400, error: "invalid_grant" });
});
