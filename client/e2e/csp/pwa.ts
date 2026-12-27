import type { Page } from "@playwright/test";
import { expect } from "../tests/fixtures";
import { apiariesTab, enableSemantics, gotoAppRoot, scrollFlutterViewTo } from "../tests/helpers";
import type { StubGateway } from "./stub-gateway";

/**
 * What the stub-gateway specs do in the field app. update.spec.ts also runs these
 * on main's image: a renamed label has to match the old and the new text.
 */
export async function expectHome(page: Page) {
  // Wait for the screen, not the address: in Firefox the address has been seen
  // to stay at `/?` with Home on screen. The redirect loads a new document, so
  // semantics have to be switched on again whenever that lands.
  await expect(async () => {
    await enableSemantics(page);
    await expect(page.getByRole("heading", { name: "Home" })).toBeVisible({ timeout: 1_000 });
  }).toPass({ timeout: 60_000 });
}

export async function signInToPwa(page: Page) {
  await gotoAppRoot(page);
  await enableSemantics(page);
  await page.getByRole("button", { name: /sign in/i }).click();
  await expectHome(page);
}

export async function expectSyncOnline(page: Page) {
  await expect(page.getByRole("button", { name: /Sync status: Online/ })).toBeVisible({
    timeout: 60_000,
  });
}

/** A new apiary, filled in and not yet saved. */
export async function fillNewApiary(page: Page, name: string) {
  await apiariesTab(page).click();
  await page.getByRole("button", { name: "Actions" }).click();
  await page.getByRole("button", { name: "Add apiary" }).click();
  await enableSemantics(page);
  const field = page.getByRole("textbox", { name: "Name", exact: true });
  await field.click();
  await field.pressSequentially(name);
  await page.getByText("Set on map", { exact: true }).click();
  const useCurrent = page.getByText("Use current location", { exact: true });
  await scrollFlutterViewTo(page, useCurrent);
  await useCurrent.click();
  await expect(
    page
      .locator("span")
      .filter({ hasText: /Location set:/ })
      .first(),
  ).toBeVisible();
}

/** Resolves once the saved apiary is on screen, so it is in the local database. */
export async function saveApiary(page: Page, name: string) {
  await page.getByText("Save", { exact: true }).click();
  await expect(page.getByRole("button", { name: new RegExp(name) })).toBeVisible();
}

/** How many batches the server accepted that carry the apiary. */
export const timesSent = (gateway: StubGateway, name: string) =>
  gateway.applied.filter((ops) => ops.some((op) => op.data?.name === name)).length;

/** Asked for once the upload queue is empty: nothing is left to be sent again. */
export const checkpoints = (gateway: StubGateway) =>
  gateway.hits.filter((hit) => hit.endsWith("/sync-stream/write-checkpoint2.json")).length;
