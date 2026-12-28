import type { BrowserContext, Page } from "@playwright/test";
import { expect, test } from "../tests/fixtures";
import { enableSemantics, gotoAppRoot, scrollFlutterViewTo } from "../tests/helpers";
import {
  checkpoints,
  expectHome,
  expectSyncOnline,
  fillNewApiary,
  saveApiary,
  signInToPwa,
  timesSent,
} from "./pwa";
import {
  APP_ORIGIN,
  FIRST_PERSON,
  SECOND_PERSON,
  startStubGateway,
  type StubGateway,
} from "./stub-gateway";

/**
 * Two tabs share one local database and one sync worker, and a change made in
 * either is sent at once, and only once (#1064, FR-OF-1, NFR-TST-1).
 *
 * The shared worker holds the stream and works through one tab's database, and
 * that tab also uploads. Every tab's writes have to be announced to the worker.
 * The stream is never dropped here, so a change from the other tab that goes out
 * was announced, not swept up by a reconnect.
 *
 * Sharing the database also means a tab must end its session when the other
 * signs out, before the next person uses that browser (#982, FR-TEN-2, D-38).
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

/**
 * A tab does not open the data while a tab with another version of the sync
 * library has it open (#1067). A plain page holding that version's lock stands in
 * for the other tab.
 */
test("a tab waits for another version to be closed", async ({ page, context }) => {
  const other = await context.newPage();
  await other.goto(`${APP_ORIGIN}/version.json`);
  await other.evaluate(
    () =>
      new Promise<void>((held) => {
        void navigator.locks.request("bk-data-0.0.0", { mode: "shared" }, () => {
          held();
          return new Promise(() => {});
        });
      }),
  );

  await gotoAppRoot(page);
  await enableSemantics(page);
  await page.getByRole("button", { name: /sign in/i }).click();
  const title = page.getByRole("heading", { name: "Close the other tabs to continue" });
  await expect(async () => {
    await enableSemantics(page);
    await expect(title).toBeVisible({ timeout: 1_000 });
  }).toPass({ timeout: 60_000 });
  // Long enough for a few retries, and for a sync that should not start.
  await page.waitForTimeout(5_000);
  await expect(page.getByRole("button", { name: /Sync status/ })).toHaveCount(0);
  expect(gateway.hits.filter((hit) => /\/v1\/sync\/|\/sync-stream\//.test(hit))).toEqual([]);

  await other.close();

  await expectHome(page);
  await expectSyncOnline(page);
  await expect(title).toHaveCount(0);
});

test("a tab's session ends with a sign-out elsewhere, and the next person gets nothing of it", async ({
  page,
  context,
}) => {
  const second = await openTwoTabs(context, page);
  await fillNewApiary(second, "First person saved");
  await saveApiary(second, "First person saved");
  await expect.poll(() => timesSent(gateway, "First person saved"), { timeout: 15_000 }).toBe(1);
  expect(gateway.batchSubs).toEqual([FIRST_PERSON.profile.id]);
  // One change still waiting to be sent when the next person arrives. A new document for the
  // second form, as `fillNewApiary` expects one.
  await second.reload();
  await expectHome(second);
  gateway.failBatches(true);
  await fillNewApiary(second, "First person unsent");
  await saveApiary(second, "First person unsent");
  await expect
    .poll(() => gateway.refused.flat().map((op) => op.data?.name), { timeout: 15_000 })
    .toContain("First person unsent");
  // Left filled in and not saved: it must never be sent.
  await fillNewApiary(page, "Never saved");

  await second.getByRole("button", { name: "Account settings" }).click();
  await enableSemantics(second);
  const signOut = second.getByRole("button", { name: "Sign out" });
  await scrollFlutterViewTo(second, signOut);
  await signOut.click();
  const signIn = second.getByRole("button", { name: /sign in/i });
  await expect(async () => {
    await enableSemantics(second);
    await expect(signIn).toBeVisible({ timeout: 1_000 });
  }).toPass({ timeout: 60_000 });

  // No press and no reload here: the first tab notices by itself.
  const firstSignIn = page.getByRole("button", { name: /sign in/i });
  await expect(firstSignIn).toBeVisible({ timeout: 30_000 });
  gateway.failBatches(false);
  const batches = gateway.batchSubs.length;
  const opened = gateway.streamSubs.length;

  gateway.signInAs(SECOND_PERSON);
  await signIn.click();
  await expectHome(second);
  // Not the header's "Online": the stub never sends a checkpoint, so a download error from the
  // start of this sign-in may stay shown. The batch and the stream below prove that sync runs.
  await fillNewApiary(second, "Second person saved");
  const before = checkpoints(gateway);
  await saveApiary(second, "Second person saved");
  // Their own apiary is listed, so the list is loaded when the others are not on it.
  await expect(second.getByRole("button", { name: /First person/ })).toHaveCount(0);

  // Never reloaded: a reload would rightly restore the second person here.
  await expect(firstSignIn).toBeVisible();

  // The queue is in order, so anything saved before this one has gone too.
  await expect.poll(() => timesSent(gateway, "Second person saved"), { timeout: 15_000 }).toBe(1);
  await expect.poll(() => checkpoints(gateway)).toBeGreaterThan(before);
  expect(timesSent(gateway, "Never saved")).toBe(0);
  expect(timesSent(gateway, "First person unsent")).toBe(0);
  expect(timesSent(gateway, "First person saved")).toBe(1);
  // The provider is left out: the first tab rightly revokes its own token there.
  await expect.poll(() => gateway.streamSubs.length).toBeGreaterThan(opened);
  for (const later of [gateway.batchSubs.slice(batches), gateway.streamSubs.slice(opened)]) {
    expect([...new Set(later)]).toEqual([SECOND_PERSON.profile.id]);
  }
});
