import type { Page } from "@playwright/test";
import { test, expect } from "./fixtures";
import {
  enableSemantics,
  gotoAppRoot,
  messageIdsTo,
  pollForVerificationLink,
  setUpApp,
  submitAuthentikForm,
  submitButton,
  watchSignIn,
} from "./helpers";
import { createHash, randomBytes } from "node:crypto";
import { join } from "node:path";

/**
 * The look of the sign-in pages (#1082, FR-UX-1, FR-AX-1, D-18): dark theme on a light device, one
 * honey button, sizes a gloved hand can hit, nothing wider than a phone. It also saves a picture of
 * each page to `sign-in-look/` for a person to look at. It makes its own account.
 */
const AUTH = process.env.E2E_AUTH_ORIGIN ?? "https://auth.beekeepingit.local:8443";
const APP = process.env.E2E_BASE_URL ?? "https://app.beekeepingit.local:8443";
const PICTURES = join(__dirname, "..", "sign-in-look");

const RUN = `${Date.now()}`;
const USERNAME = `look.${RUN}`;
const EMAIL = `look.${RUN}@beekeepingit.local`;
const PASSWORD = "look-password-123456";

const PHONE = { width: 390, height: 844 };
const DESKTOP = { width: 1280, height: 800 };
const HONEY = "rgb(252, 174, 26)";

test.use({ viewport: PHONE, colorScheme: "light", actionTimeout: 30_000 });

/** The app's own sign-in request: authorize with PKCE. */
function signInUrl() {
  const query = new URLSearchParams({
    client_id: "beekeepingit-pwa",
    redirect_uri: APP,
    response_type: "code",
    scope: "openid profile email",
    state: "s",
    code_challenge: createHash("sha256").update(randomBytes(40)).digest("base64url"),
    code_challenge_method: "S256",
  });
  return `${AUTH}/application/o/authorize/?${query}`;
}

async function shoot(page: Page, name: string) {
  for (const [size, viewport] of [
    ["phone", PHONE],
    ["desktop", DESKTOP],
  ] as const) {
    await page.setViewportSize(viewport);
    await page.waitForTimeout(500);
    await page.screenshot({ path: join(PICTURES, `${name}-${size}.png`), fullPage: true });
  }
  await page.setViewportSize(PHONE);
}

async function expectNoSidewaysScroll(page: Page, name: string) {
  for (const width of [PHONE.width, 320]) {
    await page.setViewportSize({ width, height: PHONE.height });
    const extra = await page.evaluate(
      () => document.documentElement.scrollWidth - document.documentElement.clientWidth,
    );
    expect.soft(extra, `${name} scrolls sideways at ${width}px`).toBeLessThanOrEqual(0);
  }
  await page.setViewportSize(PHONE);
}

/** The language button is at the top left: it is never on top of the logo (240px, centred in its row). */
async function expectLogoClearOfLanguageIcon(page: Page, name: string) {
  const icon = await page.locator("ak-locale-select svg.icon").first().boundingBox();
  const logo = await page.locator(".pf-c-login__main-header.pf-c-brand").evaluate((row) => {
    const box = row.getBoundingClientRect();
    const style = getComputedStyle(row);
    const left = box.left + parseFloat(style.paddingLeft);
    const right = box.right - parseFloat(style.paddingRight);
    return { left: (left + right - 240) / 2, top: box.top + parseFloat(style.paddingTop) };
  });
  const clear = icon!.x + icon!.width <= logo.left || icon!.y + icon!.height <= logo.top;
  expect.soft(clear, `${name}: the language icon is over the logo`).toBe(true);
}

async function heights(page: Page, selector: string) {
  return page
    .locator(`${selector}:visible`)
    .evaluateAll((found) => found.map((element) => element.getBoundingClientRect().height));
}

/** The app's faces are loaded, and used by what a person reads. */
async function expectFaces(page: Page, name: string) {
  const loaded = await page.evaluate(async () => {
    await document.fonts.ready;
    return [...document.fonts]
      .filter((face) => face.status === "loaded")
      .map((face) => `${face.family.replace(/"/g, "")} ${face.weight}`);
  });
  expect.soft(loaded, `${name}: fonts`).toContain("Playfair Display 600");
  expect.soft(loaded, `${name}: fonts`).toContain("Archivo 700");
  for (const [selector, family] of [
    ["h1.pf-c-title", /^"?Playfair Display/],
    [".pf-c-form__label", /^"?Archivo/],
    ["input.pf-c-form-control", /^"?Archivo/],
    [".pf-c-button.pf-m-block", /^"?Archivo/],
  ] as const) {
    for (const element of await page.locator(`${selector}:visible`).all()) {
      await expect.soft(element, `${name}: ${selector}`).toHaveCSS("font-family", family);
    }
  }
}

/** What every flow page must hold, then its pictures. */
async function look(page: Page, name: string) {
  await page.mouse.move(0, 0); // A button under the pointer has its hover fill.
  await expect.soft(page.locator("html"), name).toHaveAttribute("data-theme", "dark");

  const fills = await page
    .locator(".pf-c-button:visible")
    .evaluateAll((found) => found.map((element) => getComputedStyle(element).backgroundColor));
  expect.soft(fills.filter((fill) => fill === HONEY).length, `${name}: honey buttons`).toBe(1);

  // The app's button is 48px high with a mouse; fields keep the brand guide's 52.
  for (const height of await heights(page, ".pf-c-button.pf-m-block")) {
    expect.soft(height, `${name}: button height`).toBeGreaterThanOrEqual(48);
  }
  for (const height of await heights(page, "input.pf-c-form-control")) {
    expect.soft(height, `${name}: field height`).toBeGreaterThanOrEqual(52);
  }
  const links = ".pf-c-login__main-footer-links-item a, .pf-c-login__main-footer-band a";
  for (const height of await heights(page, links)) {
    expect.soft(height, `${name}: link height`).toBeGreaterThanOrEqual(44);
  }
  const drawn = await page
    .locator(".pf-c-login__main-header.pf-c-brand")
    .evaluate((row) => getComputedStyle(row, "::before").content);
  expect.soft(drawn, `${name}: the logo`).toContain("data:image/svg+xml");
  expect.soft(drawn, `${name}: its text alternative`).toContain("BeekeepingIT by Melargil");

  await expectFaces(page, name);
  await expectNoSidewaysScroll(page, name);
  await shoot(page, name);
}

/** The guard against mail scanners: a page with one "Continue" button. */
async function confirmLink(page: Page, name: string) {
  const button = page.getByRole("button", { name: /continue|confirm/i }).first();
  await button.waitFor({ state: "visible", timeout: 30_000 });
  await look(page, name);
  await button.click();
}

test("sign-in look", async ({ page, browser, request }) => {
  test.skip(!process.env.E2E_MAILPIT_URL, "E2E_MAILPIT_URL not set — no mail sink in this run");
  test.setTimeout(420_000);

  // Nothing may be refused by a content policy, and no font may fail to load.
  const refused: string[] = [];
  const watch = (watched: Page) =>
    watched.on("console", (message) => {
      const text = message.text();
      if (/content security policy|downloaded font|OTS parsing/i.test(text)) refused.push(text);
    });
  watch(page);

  await page.goto(signInUrl());
  const field = page.locator("input.pf-c-form-control:visible").first();
  await field.waitFor({ timeout: 60_000 });
  await look(page, "sign-in");

  const source = page.getByRole("button", { name: /continue with/i });
  await source.hover();
  await expect.soft(source).not.toHaveCSS("background-color", HONEY);
  await page.mouse.move(0, 0);

  // A phone with its keyboard open: the first field and the button stay on the screen.
  await page.setViewportSize({ width: 390, height: 420 });
  await page.waitForTimeout(500);
  await page.screenshot({ path: join(PICTURES, "sign-in-keyboard.png") });
  await expect.soft(field).toBeInViewport();
  await expect.soft(submitButton(page).first()).toBeInViewport();
  await page.setViewportSize({ width: 320, height: 420 });
  await page.waitForTimeout(500);
  await page.screenshot({ path: join(PICTURES, "sign-in-keyboard-320.png") });
  await expectLogoClearOfLanguageIcon(page, "sign-in-keyboard-320");
  await page.setViewportSize(PHONE);

  await page.goto(`${AUTH}/if/flow/beekeepingit-enrollment/`);
  const username = page.getByPlaceholder("Username", { exact: true });
  await username.waitFor({ state: "visible", timeout: 60_000 });
  await look(page, "sign-up");
  // The longest page is taller than a laptop screen: scrolling must reach its button.
  await page.setViewportSize(DESKTOP);
  await page.mouse.wheel(0, 600);
  await expect.soft(submitButton(page).first()).toBeInViewport({ ratio: 1 });
  await page.setViewportSize(PHONE);
  await username.fill(USERNAME);
  await page.getByPlaceholder("Email", { exact: true }).fill(EMAIL);
  await page.getByPlaceholder("Password", { exact: true }).fill(PASSWORD);
  await page.getByPlaceholder("Password (repeat)", { exact: true }).fill(PASSWORD);
  await submitButton(page).first().click();

  await expect(username).toHaveCount(0, { timeout: 30_000 });
  await page.locator(".pf-c-button.pf-m-primary:visible").waitFor({ timeout: 30_000 });
  await look(page, "email-sent");

  await page.goto(await pollForVerificationLink(request, EMAIL));
  await confirmLink(page, "link-confirmation");
  await page.waitForURL(/\/if\/user\//, { timeout: 60_000 });

  // Signed out, in another browser context: forgot the password.
  const other = await browser.newContext({ viewport: PHONE, ignoreHTTPSErrors: true });
  const reset = await other.newPage();
  watch(reset);
  await reset.goto(`${AUTH}/if/flow/beekeepingit-recovery/`);
  const name = reset.locator("input.pf-c-form-control:visible").first();
  await name.waitFor({ timeout: 60_000 });
  await look(reset, "reset-request");
  const before = await messageIdsTo(request, EMAIL);
  await name.fill(EMAIL);
  await submitButton(reset).first().click();
  await reset.goto(await pollForVerificationLink(request, EMAIL, { notIn: before }));
  await confirmLink(reset, "reset-confirmation");
  const password = reset.getByPlaceholder("Password", { exact: true });
  await password.waitFor({ state: "visible", timeout: 30_000 });
  await look(reset, "new-password");

  // An error, for its colour.
  await password.fill(PASSWORD);
  await reset.getByPlaceholder("Password (repeat)", { exact: true }).fill(`${PASSWORD}x`);
  await submitButton(reset).first().click();
  await expect(reset.locator(".pf-c-alert.pf-m-danger")).toContainText("Passwords don't match");
  await reset.screenshot({ path: join(PICTURES, "new-password-error-phone.png"), fullPage: true });

  // Signing in: the password step, then a refused password.
  await other.clearCookies();
  await reset.goto(signInUrl());
  const identifier = reset.locator("input.pf-c-form-control:visible").first();
  await identifier.waitFor({ timeout: 60_000 });
  await identifier.fill(EMAIL);
  await submitButton(reset).first().click();
  const secret = reset.locator('input[type="password"]:visible');
  await secret.waitFor({ timeout: 30_000 });
  await look(reset, "password");
  await secret.fill("not-the-password-123456");
  await submitButton(reset).first().click();
  await expect(reset.locator(".pf-c-form__helper-text.pf-m-error")).toContainText(
    "Invalid password",
  );
  await expect.soft(secret).toHaveCSS("border-top-color", "rgb(242, 199, 195)");
  await expect.soft(secret).toHaveCSS("background-image", "none");
  await reset.screenshot({ path: join(PICTURES, "password-error-phone.png"), fullPage: true });

  // The app's own sign-in page, to compare.
  await gotoAppRoot(reset);
  await enableSemantics(reset);
  await reset
    .getByRole("button", { name: /sign in/i })
    .first()
    .waitFor({ timeout: 60_000 });
  await reset.screenshot({ path: join(PICTURES, "app-sign-in-phone.png") });
  await other.close();

  // The account page, still signed in.
  await page.goto(`${AUTH}/if/user/#/settings`);
  await expect(page.getByText("Change your password")).toBeVisible({ timeout: 60_000 });
  const logo = page.locator("img.pf-c-brand");
  await expect(logo).toBeVisible();
  await page.waitForTimeout(2_000);
  await expect.soft(page.locator("html")).toHaveAttribute("data-theme", "dark");
  await expect.soft(logo).toHaveAttribute("src", /beekeepingit\/logo\.svg/);
  expect
    .soft(await logo.evaluate((image: HTMLImageElement) => image.naturalWidth), "logo loaded")
    .toBeGreaterThan(0);
  const widths = await page
    .locator("input.pf-c-form-control:visible")
    .evaluateAll((found) => found.map((element) => element.getBoundingClientRect().width));
  expect.soft(Math.min(...widths), "account: field width on a phone").toBeGreaterThan(150);
  await expectNoSidewaysScroll(page, "account");
  await shoot(page, "account");

  // Two-step verification (#896), from the address the app's button opens: the sign-in methods,
  // the app's set-up, the recovery codes, and the code asked for at the next sign-in.
  await page.goto(`${AUTH}/if/user/settings/credentials`);
  const enroll = page.getByRole("button", { name: "Enroll", exact: true });
  await enroll.waitFor({ timeout: 60_000 });
  await expect.soft(enroll).toHaveCSS("background-color", HONEY);
  await expect.soft(enroll).toHaveCSS("color", "rgb(58, 46, 20)");
  // On a phone the menu of the page is above the devices: beside them, it left half the width.
  const left = await enroll.evaluate((button) => button.getBoundingClientRect().left);
  expect.soft(left, "sign-in methods: under the page's menu").toBeLessThan(100);
  await shoot(page, "sign-in-methods");
  const asked = watchSignIn(page);
  await enroll.click();
  await page.getByRole("menuitem", { name: "TOTP Device" }).click();
  const appCodeField = page.locator('input[name="code"]');
  await appCodeField.waitFor({ timeout: 60_000 });
  await look(page, "app-set-up");
  await expect.poll(() => asked.length, { timeout: 30_000 }).toBeGreaterThan(0);
  await setUpApp(page, USERNAME, asked.at(-1)!);
  await expect(page.locator("ak-stage-authenticator-static li")).toHaveCount(6, {
    timeout: 30_000,
  });
  await look(page, "recovery-codes");
  await submitButton(page).first().click();
  await page.waitForURL(/\/if\/user\//, { timeout: 60_000 });

  // Off the page first: an answer still on its way to it would put the session cookie back.
  await page.goto("about:blank");
  await page.context().clearCookies();
  await page.goto(signInUrl());
  await submitAuthentikForm(page, EMAIL, PASSWORD);
  const byApp = page.getByRole("button", { name: /traditional authenticator/i });
  await byApp.waitFor({ timeout: 30_000 });
  await expectNoSidewaysScroll(page, "second-step-choice");
  await shoot(page, "second-step-choice");
  await byApp.click();
  await appCodeField.waitFor({ timeout: 30_000 });
  await look(page, "code-page");
  expect(refused, "refused by the content policy, or a broken font").toEqual([]);
});

// The browser's own text size, which Chrome only takes when it starts.
for (const fontSize of [24, 32]) {
  test(`sign-in look with the browser's text at ${fontSize}px`, async ({
    playwright,
    launchOptions,
  }) => {
    const browser = await playwright.chromium.launch({
      ...launchOptions,
      args: [...(launchOptions.args ?? []), `--blink-settings=defaultFontSize=${fontSize}`],
    });
    try {
      const context = await browser.newContext({ viewport: PHONE, ignoreHTTPSErrors: true });
      const page = await context.newPage();
      await page.goto(signInUrl());
      await page.locator("input.pf-c-form-control:visible").first().waitFor({ timeout: 60_000 });
      const rem = await page.evaluate(() =>
        parseFloat(getComputedStyle(document.documentElement).fontSize),
      );
      expect(rem, "the larger text is on").toBe(fontSize);

      for (const [width, height] of [
        [PHONE.width, PHONE.height],
        [320, 568],
      ]) {
        const name = `sign-in-text-${fontSize}-${width}`;
        await page.setViewportSize({ width, height });
        await page.waitForTimeout(500);
        await page.screenshot({ path: join(PICTURES, `${name}.png`) });
        await expectLogoClearOfLanguageIcon(page, name);
        // The language button's box and the longest button must not make the page wider.
        const extra = await page
          .locator(".ak-v2-c-drawer__content")
          .first()
          .evaluate((box) => box.scrollWidth - box.clientWidth);
        expect.soft(extra, `${name} scrolls sideways`).toBeLessThanOrEqual(0);
      }
    } finally {
      await browser.close();
    }
  });
}
