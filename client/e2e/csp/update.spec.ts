import { createHash } from "node:crypto";
import type { Page } from "@playwright/test";
import { expect, test } from "../tests/fixtures";
import { apiariesTab, enableSemantics } from "../tests/helpers";
import { checkpoints, expectHome, fillNewApiary, saveApiary, signInToPwa, timesSent } from "./pwa";
import { APP_ORIGIN, startStubGateway, type StubGateway } from "./stub-gateway";

/**
 * A release over work not sent yet: the apiary saved under main's image is
 * still there under this build and is sent exactly once (#1067, FR-OF-1,
 * NFR-TST-1).
 */
const pwaUpstream = process.env.CSP_PWA_UPSTREAM;
const oldPwaUpstream = process.env.CSP_PWA_OLD_UPSTREAM;
const adminUpstream = process.env.CSP_ADMIN_UPSTREAM;
const NAME = "Before the update";

let gateway: StubGateway;

test.use({ serviceWorkers: "allow" });

test.beforeAll(async () => {
  if (!pwaUpstream || !oldPwaUpstream || !adminUpstream) {
    throw new Error(
      "set CSP_PWA_UPSTREAM, CSP_PWA_OLD_UPSTREAM and CSP_ADMIN_UPSTREAM to the running web images",
    );
  }
  gateway = await startStubGateway({ pwa: oldPwaUpstream, admin: adminUpstream });
});

test.afterAll(() => gateway?.close());

const fetched = async (upstream: string, path: string) =>
  (await fetch(new URL(path, upstream))).text();

const revisionOf = async (upstream: string) =>
  /const BUILD_REVISION = "([^"]+)"/.exec(await fetched(upstream, "/service_worker.js"))![1];

const shellCaches = (page: Page) =>
  page.evaluate(async () =>
    (await caches.keys()).filter((name) => name.startsWith("bkit-app-shell-")),
  );

/** Of `main.dart.js` as this page gets it, through its service worker. */
const runningBundle = (page: Page) =>
  page.evaluate(async () => {
    const bytes = await (await fetch("/main.dart.js")).arrayBuffer();
    const digest = await crypto.subtle.digest("SHA-256", bytes);
    return Array.from(new Uint8Array(digest), (b) => b.toString(16).padStart(2, "0")).join("");
  });

test("work not sent before an update is kept, and sent once", async ({ page, context }) => {
  gateway.failBatches(true);
  await signInToPwa(page);
  await page.evaluate(() => navigator.serviceWorker.ready);
  await page.waitForFunction(() => navigator.serviceWorker.controller !== null);
  await fillNewApiary(page, NAME);
  await saveApiary(page, NAME);
  await expect.poll(() => gateway.refused.length, { timeout: 30_000 }).toBeGreaterThan(0);
  await page.close();

  gateway.setPwaUpstream(pwaUpstream!);
  const next = await context.newPage();
  await next.goto(APP_ORIGIN);
  const revision = await revisionOf(pwaUpstream!);
  if (revision === (await revisionOf(oldPwaUpstream!))) {
    console.log(`[update] both images are revision ${revision}: the new build was not checked`);
  } else {
    // The first load is still the old shell; the new worker installs behind it.
    await expect
      .poll(() => shellCaches(next), { timeout: 60_000 })
      .toEqual([`bkit-app-shell-${revision}`]);
    await next.reload();
    const bundle = createHash("sha256")
      .update(await fetched(pwaUpstream!, "/main.dart.js"))
      .digest("hex");
    expect(await runningBundle(next)).toBe(bundle);
  }
  await expectHome(next);
  expect(timesSent(gateway, NAME)).toBe(0);

  const before = checkpoints(gateway);
  gateway.failBatches(false);
  await expect.poll(() => timesSent(gateway, NAME), { timeout: 60_000 }).toBe(1);
  await expect.poll(() => checkpoints(gateway)).toBeGreaterThan(before);
  expect(timesSent(gateway, NAME)).toBe(1);

  await apiariesTab(next).click();
  await enableSemantics(next);
  await expect(next.getByRole("button", { name: new RegExp(NAME) })).toBeVisible();
});
