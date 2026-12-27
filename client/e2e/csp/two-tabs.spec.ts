import type { BrowserContext, Page } from "@playwright/test";
import { expect, test } from "../tests/fixtures";
import {
  checkpoints,
  expectHome,
  expectSyncOnline,
  fillNewApiary,
  saveApiary,
  signInToPwa,
  timesSent,
} from "./pwa";
import { APP_ORIGIN, startStubGateway, type StubGateway } from "./stub-gateway";

/**
 * Two tabs share one local database and one sync worker, and a change made in
 * either is sent at once, and only once (#1064, FR-OF-1, NFR-TST-1).
 *
 * The shared worker holds the stream and works through one tab's database, and
 * that tab also uploads. Every tab's writes have to be announced to the worker.
 * The stream is never dropped here, so a change from the other tab that goes out
 * was announced, not swept up by a reconnect.
 */
const pwaUpstream = process.env.CSP_PWA_UPSTREAM;
const adminUpstream = process.env.CSP_ADMIN_UPSTREAM;

let gateway: StubGateway;

test.beforeEach(async () => {
  if (!pwaUpstream || !adminUpstream) {
    throw new Error("set CSP_PWA_UPSTREAM and CSP_ADMIN_UPSTREAM to the two running web images");
  }
  gateway = await startStubGateway({ pwa: pwaUpstream, admin: adminUpstream });
});

test.afterEach(() => gateway?.close());

const streams = () => gateway.hits.filter((hit) => hit.endsWith("/sync/stream")).length;

/** `first` holds the sync stream; `second` opens beside it. */
async function openTwoTabs(context: BrowserContext, first: Page): Promise<Page> {
  await signInToPwa(first);
  await expectSyncOnline(first);
  await expect.poll(streams).toBeGreaterThan(0);
  const second = await context.newPage();
  await second.goto(APP_ORIGIN);
  await expectHome(second);
  await expectSyncOnline(second);
  return second;
}

test("a change made in a second tab is sent at once", async ({ page, context }) => {
  const second = await openTwoTabs(context, page);
  await fillNewApiary(second, "Second tab");
  const opened = streams();

  await saveApiary(second, "Second tab");

  await expect.poll(() => timesSent(gateway, "Second tab"), { timeout: 15_000 }).toBe(1);
  expect(streams(), "the stream was reopened, which also sends").toBe(opened);
});

test("a change is sent once though its tab closes at once", async ({ page, context }) => {
  const second = await openTwoTabs(context, page);
  await fillNewApiary(second, "Closed tab");
  const before = checkpoints(gateway);

  await saveApiary(second, "Closed tab");
  await second.close();

  await expect.poll(() => timesSent(gateway, "Closed tab"), { timeout: 15_000 }).toBe(1);
  await expect.poll(() => checkpoints(gateway)).toBeGreaterThan(before);
  expect(timesSent(gateway, "Closed tab")).toBe(1);
});

test("changes made offline in both tabs are each sent once", async ({ page, context }) => {
  const second = await openTwoTabs(context, page);
  await fillNewApiary(page, "Offline first");
  await fillNewApiary(second, "Offline second");

  // Not `context.setOffline`, which may not reach the shared worker.
  gateway.setOnline(false);
  await saveApiary(page, "Offline first");
  await saveApiary(second, "Offline second");
  const before = checkpoints(gateway);
  gateway.setOnline(true);

  for (const name of ["Offline first", "Offline second"]) {
    await expect.poll(() => timesSent(gateway, name), { timeout: 60_000 }).toBe(1);
  }
  await expect.poll(() => checkpoints(gateway)).toBeGreaterThan(before);
  expect(timesSent(gateway, "Offline first")).toBe(1);
  expect(timesSent(gateway, "Offline second")).toBe(1);
});
