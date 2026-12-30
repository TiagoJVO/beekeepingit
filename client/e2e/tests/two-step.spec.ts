import { execFileSync } from "node:child_process";
import { randomUUID } from "node:crypto";
import { test, expect } from "./fixtures";
import type { Page } from "@playwright/test";
import { finishTwoStep, submitAuthentikForm, watchSignIn } from "./helpers";

/**
 * Two-step verification with a passkey (#896, FR-ONB-1, NFR-SEC-1, D-7): set up on the account
 * page, asked for at the next sign-in. Chrome's virtual authenticator stands in for the phone.
 *
 * It also holds what the app relies on and only a browser can show: the address the app's button
 * opens (`AppConfig.oidcTwoStepUrl`) lands on the sign-in methods, and the menu there has the
 * names the app's hint tells the person to choose (`accountTwoStepHint`).
 *
 * It makes its own account, so it needs the cluster (E2E_KUBE_NAMESPACE).
 */
const AUTH = process.env.E2E_AUTH_ORIGIN ?? "https://auth.beekeepingit.local:8443";
const METHODS = `${AUTH}/if/user/settings/credentials`;
const NAMESPACE = process.env.E2E_KUBE_NAMESPACE;

const USER = `passkey.${Date.now()}@beekeepingit.local`;
const PASSWORD = "passkey-password-123456";

function makeAccount() {
  const code = [
    "from authentik.core.models import User",
    "from authentik.stages.password.models import PasswordDevice",
    `attributes = {"upn": "${randomUUID()}", "email_verified": True}`,
    `user = User.objects.create(username="${USER}", email="${USER}", name="Passkey", attributes=attributes)`,
    `PasswordDevice.set_password(user, "${PASSWORD}", signal=False)`,
  ].join("\n");
  execFileSync("kubectl", [
    ...["-n", NAMESPACE!, "exec", "deploy/authentik-worker", "--"],
    ...["ak", "shell", "-c", code],
  ]);
}

/** Opens the sign-in methods, signing in on the way there. */
async function openMethods(page: Page) {
  await page.goto(METHODS);
  await submitAuthentikForm(page, USER, PASSWORD);
}

const enroll = (page: Page) => page.getByRole("button", { name: "Enroll", exact: true });

test("a passkey added on the account page is asked for at the next sign-in", async ({
  page,
  context,
}) => {
  test.skip(!NAMESPACE, "E2E_KUBE_NAMESPACE not set — no cluster to make the account in");
  makeAccount();

  const cdp = await context.newCDPSession(page);
  await cdp.send("WebAuthn.enable");
  await cdp.send("WebAuthn.addVirtualAuthenticator", {
    options: {
      protocol: "ctap2",
      transport: "internal",
      hasResidentKey: true,
      hasUserVerification: true,
      isUserVerified: true,
      automaticPresenceSimulation: true,
    },
  });

  // The app's address comes back here after the sign-in.
  await openMethods(page);
  await page.waitForURL(METHODS, { timeout: 60_000 });
  await enroll(page).click();
  await expect(page.getByRole("menuitem")).toHaveText([
    "Static tokens",
    "TOTP Device",
    "WebAuthn device",
  ]);
  // Cream on honey was 1.69:1: the menu button has the ink of every other honey button.
  await expect(enroll(page)).toHaveCSS("color", "rgb(58, 46, 20)");

  const seen = watchSignIn(page);
  await page.getByRole("menuitem", { name: "WebAuthn device" }).click();
  // A first passkey is followed by the recovery codes.
  await expect
    .poll(() => seen.map((challenge) => challenge.component), { timeout: 60_000 })
    .toContain("ak-stage-authenticator-static");
  await expect(page.locator("ak-stage-authenticator-static li")).toHaveCount(6);
  await finishTwoStep(page, USER, seen, /\/if\/user\//);

  // Off the page first: an answer still on its way to it would put the session cookie back.
  await page.goto("about:blank");
  await context.clearCookies();
  const next = watchSignIn(page);
  await openMethods(page);
  await expect
    .poll(
      () =>
        next
          .at(-1)
          ?.device_challenges?.map((device) => device.device_class)
          .sort(),
      {
        timeout: 60_000,
      },
    )
    .toEqual(["static", "webauthn"]);
  expect(page.url()).toContain("/if/flow/");
  // A long address beside the avatar breaks: it made the page wider than a small phone.
  await page.setViewportSize({ width: 320, height: 640 });
  await expect
    .poll(() =>
      page
        .locator(".ak-v2-c-drawer__content")
        .first()
        .evaluate((box) => box.scrollWidth - box.clientWidth),
    )
    .toBeLessThanOrEqual(0);
  await page.getByRole("button", { name: /security key/i }).click();
  await page.waitForURL(/\/if\/user\//, { timeout: 60_000 });
  // In the page: only the browser resolves the provider's host name here.
  const status = await page.evaluate(async () => (await fetch("/api/v3/core/users/me/")).status);
  expect(status).toBe(200);
});
