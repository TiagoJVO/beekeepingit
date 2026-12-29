import { randomUUID } from "node:crypto";
import { join } from "node:path";
import type { Page } from "@playwright/test";
import { test, expect } from "./fixtures";
import {
  ADMIN_ORIGIN,
  adminSignIn,
  apiJson,
  enableSemantics,
  loginAndCaptureToken,
} from "./helpers";
import {
  changeLanguage,
  enlargeText,
  PASSES,
  PICTURES,
  shoot,
  walkApp,
  type Language,
} from "./phone-look";

/**
 * The app as phones show it: two devices, light and dark, English and Portuguese, normal and
 * enlarged text, and the home screen of a third, the narrowest (FR-UX-1, FR-AX-1, NFR-I18N-1,
 * D-18). It fails when something is beyond the edges of the screen, the Save button or the bottom
 * bar is not on it, or the names of that bar are under 12 pixels, and saves a picture of each screen
 * to `phone-look/` for a person to look at. CI runs it on its own (helm-e2e.yml).
 */
const TEST_USER = process.env.E2E_USER ?? "test.beekeeper@beekeepingit.local";
const TEST_PASS = process.env.E2E_PASS ?? "dev-password123";

// Names as long as people write them.
// The number keeps a second run apart from what a stopped one left.
const APIARY = `Encosta Nova do Vale das Éguas ${Math.floor(Math.random() * 90) + 10}`;
const records = {
  apiaryId: randomUUID(),
  activityId: randomUUID(),
  journeyId: randomUUID(),
  todoId: randomUUID(),
  openTodoId: randomUUID(),
};
const day = (offset: number) =>
  new Date(Date.now() + offset * 86_400_000).toISOString().slice(0, 10);

async function api(page: Page, token: string, method: string, path: string, body?: unknown) {
  const { status, json } = await apiJson(page, token, method, path, body);
  expect(status, `${method} ${path}: ${JSON.stringify(json)}`).toBeLessThan(300);
  return json;
}

test("phone look", async ({ browser, baseURL }) => {
  test.setTimeout(900_000);
  let { context, page, token } = await loginAndCaptureToken(browser, TEST_USER, TEST_PASS);
  const speak = (language: string) => api(page, token, "PATCH", "/profile", { locale: language });

  try {
    await seed(page, token);
    for (const pass of PASSES) {
      await test.step(pass.name, async () => {
        await speak(pass.language);
        // One sign-in for all of it: the gateway limits them. Each phone takes the session over from
        // the one before, because a renewal replaces the refresh token.
        const session = await page.evaluate(() =>
          Object.entries(localStorage).filter(([key]) => key.startsWith("bk.")),
        );
        await context.close();
        context = await browser.newContext({
          ...pass.device,
          baseURL,
          ignoreHTTPSErrors: true,
          serviceWorkers: "block",
          colorScheme: pass.colorScheme,
          locale: pass.language,
          permissions: ["geolocation"],
          geolocation: { latitude: 38.6, longitude: -7.95 },
        });
        page = await context.newPage();
        page.on("request", (request) => {
          const auth = request.headers()["authorization"];
          if (auth?.startsWith("Bearer ") && request.url().includes("/v1/")) {
            token = auth.slice("Bearer ".length);
          }
        });

        await page.goto("/");
        await signInScreen(page, pass.language);
        if (pass.largeText) await enlargeText(page);
        await shoot(page, pass, "sign-in");

        await page.evaluate((entries) => {
          for (const [key, value] of entries) localStorage.setItem(key, value);
        }, session);
        await page.reload();
        await page.waitForURL(/\/home/, { timeout: 60_000 });
        await walkApp(page, pass, records, APIARY);
      });
    }
    await test.step("the language just saved", () =>
      changeLanguage(page, PASSES[PASSES.length - 1], "pt-PT"));
  } finally {
    await cleanUp(page, () => token);
    await context.close();
  }
});

/** Each step on its own, and never in place of the error that stopped the walk. */
async function cleanUp(page: Page, token: () => string) {
  const steps: [string, string, unknown?][] = [
    // What the other specs expect of this user.
    ["PATCH", "/profile", { locale: "en-GB" }],
    ["DELETE", `/activities/${records.activityId}`],
    ["DELETE", `/todos/${records.todoId}`],
    ["DELETE", `/todos/${records.openTodoId}`],
    ["DELETE", `/journeys/${records.journeyId}`],
    ["DELETE", `/apiaries/${records.apiaryId}`],
  ];
  for (const [method, path, body] of steps) {
    try {
      await api(page, token(), method, path, body);
    } catch (error) {
      console.warn(`phone look, clean-up: ${error}`);
    }
  }
}

async function seed(page: Page, token: string) {
  await api(page, token, "POST", "/apiaries", {
    id: records.apiaryId,
    name: APIARY,
    notes: "Encosta a sul, sol de manhã; ver o bebedouro.",
    hive_count: 12,
    location: { type: "Point", coordinates: [-7.91, 38.57] },
  });
  await api(page, token, "POST", "/journeys", {
    id: records.journeyId,
    name: "Colheita de primavera do Alto Alentejo",
    main_activity_type: "harvest",
    apiary_ids: [records.apiaryId],
  });
  await api(page, token, "POST", "/activities", {
    id: records.activityId,
    apiary_id: records.apiaryId,
    journey_id: records.journeyId,
    type: "harvest",
    occurred_at: day(-9),
    attributes: { honey_supers: 3, honey_kg: 42.5, lot_batch: "2026-ALENTEJO-07" },
  });
  await api(page, token, "POST", "/todos", {
    id: records.todoId,
    title: "Rever as rainhas e trocar os quadros mais velhos",
    priority: "high",
    due_date: day(-19),
    apiary_id: records.apiaryId,
  });
  await api(page, token, "POST", "/todos", {
    id: records.openTodoId,
    title: "Encomendar cera moldada para a próxima primavera",
    priority: "medium",
    due_date: day(20),
  });
}

/** The sign-in button is there, in the phone's own language. */
async function signInScreen(phone: Page, language: Language) {
  await enableSemantics(phone);
  await phone
    .getByRole("button", { name: language === "pt-PT" ? /^Iniciar sessão/ : /^Sign in/ })
    .first()
    .waitFor({ timeout: 60_000 });
}

test("phone look: the admin app", async ({ browser }) => {
  test.skip(!ADMIN_ORIGIN, "E2E_ADMIN_ORIGIN is not set");
  const context = await browser.newContext({
    viewport: { width: 375, height: 812 },
    ignoreHTTPSErrors: true,
    locale: "en-GB",
  });
  const page = await context.newPage();
  await adminSignIn(page, TEST_USER, TEST_PASS);
  await page.getByRole("button", { name: /sign out/i }).waitFor({ timeout: 30_000 });
  for (const colorScheme of ["light", "dark"] as const) {
    await page.emulateMedia({ colorScheme });
    await page.waitForLoadState("networkidle");
    const extra = await page.evaluate(
      () => document.documentElement.scrollWidth - document.documentElement.clientWidth,
    );
    expect.soft(extra, `admin, ${colorScheme}: it scrolls sideways`).toBeLessThanOrEqual(0);
    await page.screenshot({
      path: join(PICTURES, "admin-375", `organization-${colorScheme}.png`),
      fullPage: true,
    });
  }
  await context.close();
});
