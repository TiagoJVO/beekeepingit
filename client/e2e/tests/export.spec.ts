import { randomUUID } from "node:crypto";
import { readFile } from "node:fs/promises";
import { inflateRawSync } from "node:zlib";
import type { Page } from "@playwright/test";
import { test, expect } from "./fixtures";
import { apiJson, enableSemantics, loginAndCaptureToken } from "./helpers";

/**
 * Export of the organization's data in the browser (#69, #294, FR-IE-1, FR-TEN-2): records made
 * over REST, then both formats saved from the screen, the zips opened and compared with them. Only
 * this spec's own records are compared: others change the organization while it runs.
 */
const TEST_USER = process.env.E2E_USER ?? "test.beekeeper@beekeepingit.local";
const TEST_PASS = process.env.E2E_PASS ?? "dev-password123";

const ids = { apiary: randomUUID(), activity: randomUUID(), journey: randomUUID() };
const apiaryName = `E2E export "Água"; ${Date.now()}`;
const lotBatch = `LOT-${Date.now()}`;
let cleanupToken = "";

/** The files of a zip, by name, from its central directory. */
function unzip(zip: Buffer): Map<string, Buffer> {
  const end = zip.lastIndexOf(Buffer.from([0x50, 0x4b, 0x05, 0x06]));
  const files = new Map<string, Buffer>();
  let at = zip.readUInt32LE(end + 16);
  for (let left = zip.readUInt16LE(end + 10); left > 0; left--) {
    const method = zip.readUInt16LE(at + 10);
    const size = zip.readUInt32LE(at + 20);
    const nameLength = zip.readUInt16LE(at + 28);
    const local = zip.readUInt32LE(at + 42);
    const name = zip.toString("utf8", at + 46, at + 46 + nameLength);
    const data = local + 30 + zip.readUInt16LE(local + 26) + zip.readUInt16LE(local + 28);
    const stored = zip.subarray(data, data + size);
    files.set(name, method === 8 ? inflateRawSync(stored) : stored);
    at += 46 + nameLength + zip.readUInt16LE(at + 30) + zip.readUInt16LE(at + 32);
  }
  return files;
}

/** Builds and saves the file the screen's chosen format gives. */
async function save(page: Page): Promise<Map<string, Buffer>> {
  await page.getByRole("button", { name: "Export", exact: true }).click();
  const saveFile = page.getByRole("button", { name: "Save file" });
  await expect(saveFile).toBeVisible({ timeout: 60_000 });
  const download = page.waitForEvent("download");
  await saveFile.click();
  const file = await download;
  expect(file.suggestedFilename()).toMatch(/^beekeepingit-export-\d{4}-\d\d-\d\d\.zip$/);
  return unzip(await readFile(await file.path()));
}

type Records = Record<string, unknown>[];

/** The records of one list of a server export, by id. */
async function fromServer(page: Page, token: string, resource: string) {
  const { status, json } = await apiJson(page, token, "GET", `/${resource}/export`);
  expect(status, `GET /${resource}/export`).toBe(200);
  return json[resource] as Records;
}

test("the organization's data is saved as CSV and as JSON", async ({ browser }) => {
  const { context, page, token } = await loginAndCaptureToken(browser, TEST_USER, TEST_PASS);
  cleanupToken = token;
  await page.setViewportSize({ width: 1280, height: 1600 });
  try {
    const create = async (path: string, body: unknown) => {
      const { status, json } = await apiJson(page, token, "POST", path, body);
      expect(status, `POST ${path}: ${JSON.stringify(json)}`).toBeLessThan(300);
    };
    await create("/apiaries", {
      id: ids.apiary,
      name: apiaryName,
      hive_count: 7,
      location: { type: "Point", coordinates: [-7.91, 38.57] },
    });
    await create("/journeys", {
      id: ids.journey,
      name: "E2E export journey",
      main_activity_type: "harvest",
      apiary_ids: [ids.apiary],
    });
    await create("/activities", {
      id: ids.activity,
      apiary_id: ids.apiary,
      journey_id: ids.journey,
      type: "harvest",
      occurred_at: "2026-07-16",
      attributes: { honey_supers: 3, honey_kg: 42.5, lot_batch: lotBatch },
    });

    await enableSemantics(page);
    await page.evaluate(() => {
      location.hash = "#/organization/export";
    });

    const csv = await save(page);
    const table = (name: string) => {
      const bytes = csv.get(name)!;
      expect([...bytes.subarray(0, 3)], `${name}: the BOM`).toEqual([0xef, 0xbb, 0xbf]);
      return bytes.toString("utf8", 3).split("\r\n");
    };
    const row = (name: string, id: string) => table(name).find((line) => line.startsWith(id))!;
    expect(row("apiaries.csv", ids.apiary)).toContain(`"E2E export ""Água""; `);
    expect(row("activities.csv", ids.activity)).toContain(lotBatch);
    expect(row("journeys.csv", ids.journey)).toContain("E2E export journey");
    expect([...csv.keys()].sort()).toEqual([
      "activities.csv",
      "apiaries.csv",
      "journeys.csv",
      "organization.csv",
      "stock_declarations.csv",
    ]);

    await page.getByRole("button", { name: /^JSON/ }).click();
    const zip = await save(page);
    for (const [resource, id] of [
      ["apiaries", ids.apiary],
      ["activities", ids.activity],
      ["journeys", ids.journey],
    ]) {
      const saved = JSON.parse(zip.get(`${resource}.json`)!.toString("utf8"))[resource] as Records;
      const mine = (records: Records) => records.find((record) => record.id === id);
      expect(mine(saved), resource).toEqual(mine(await fromServer(page, token, resource)));
      expect(mine(saved), resource).toBeDefined();
    }
    const activities = JSON.parse(zip.get("activities.json")!.toString("utf8"))
      .activities as Records;
    expect(activities.find((a) => a.id === ids.activity)!.attributes).toMatchObject({
      lot_batch: lotBatch,
    });
  } finally {
    for (const path of [
      `/activities/${ids.activity}`,
      `/journeys/${ids.journey}`,
      `/apiaries/${ids.apiary}`,
    ]) {
      await apiJson(page, cleanupToken, "DELETE", path).catch(() => {});
    }
    await context.close();
  }
});
