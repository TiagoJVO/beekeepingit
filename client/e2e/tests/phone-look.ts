import { join } from "node:path";
import { devices, expect, type BrowserContextOptions, type Page } from "@playwright/test";
import { enableSemantics } from "./helpers";

/**
 * The walk of phone-look.spec.ts: every main screen as one phone, theme, language and text size
 * show it (FR-UX-1, FR-AX-1, NFR-I18N-1, D-18), with a picture of each for a person to look at.
 */
export const PICTURES = join(__dirname, "..", "phone-look");

export type Language = "en-GB" | "pt-PT";

export interface Pass {
  /** The folder of its pictures. */
  name: string;
  device: BrowserContextOptions;
  colorScheme: "light" | "dark";
  language: Language;
  largeText: boolean;
}

const { defaultBrowserType: _, ...pixel7 } = devices["Pixel 7"];
const smallAndroid: BrowserContextOptions = {
  ...pixel7,
  viewport: { width: 360, height: 800 },
  screen: { width: 360, height: 800 },
  deviceScaleFactor: 2,
};

/** Four, so that each phone, theme, language and text size is seen twice without all sixteen. */
export const PASSES: Pass[] = [
  ["pixel-7-light-en", pixel7, "light", "en-GB", false] as const,
  ["pixel-7-dark-pt", pixel7, "dark", "pt-PT", false] as const,
  ["360x800-light-pt-large-text", smallAndroid, "light", "pt-PT", true] as const,
  ["360x800-dark-en-large-text", smallAndroid, "dark", "en-GB", true] as const,
].map(([name, device, colorScheme, language, largeText]) => ({
  name,
  device,
  colorScheme,
  language,
  largeText,
}));

/** The records the walk opens. */
export interface Records {
  apiaryId: string;
  activityId: string;
  journeyId: string;
  todoId: string;
}

const TABS: Record<Language, string[]> = {
  "en-GB": ["Apiaries", "Activities", "Home", "Journeys", "Todos"],
  "pt-PT": ["Apiários", "Atividades", "Início", "Jornadas", "Tarefas"],
};

interface Screen {
  name: string;
  route: string;
  /** It has the pinned Save button. */
  save?: boolean;
  /** It stands outside the shell, so it has no bottom bar. */
  noBar?: boolean;
}

const screens = ({ apiaryId, activityId, journeyId, todoId }: Records): Screen[] => [
  { name: "home", route: "/home" },
  { name: "apiaries", route: "/apiaries" },
  { name: "apiary", route: `/apiaries/${apiaryId}` },
  { name: "apiary-new", route: "/apiaries/new", save: true },
  { name: "apiary-edit", route: `/apiaries/${apiaryId}/edit`, save: true },
  { name: "apiary-activities", route: `/apiaries/${apiaryId}/activities` },
  { name: "apiary-history", route: `/apiaries/${apiaryId}/history` },
  { name: "activities", route: "/activities" },
  { name: "activity", route: `/apiaries/${apiaryId}/activities/${activityId}` },
  { name: "activity-new", route: `/activities/new/${apiaryId}`, save: true },
  { name: "journeys", route: "/journeys" },
  { name: "journey", route: `/journeys/${journeyId}` },
  { name: "journey-new", route: "/journeys/new", save: true },
  { name: "journey-stats", route: `/journeys/${journeyId}/stats` },
  { name: "todos", route: "/todos" },
  { name: "todo", route: `/todos/${todoId}` },
  { name: "todo-new", route: "/todos/new", save: true },
  { name: "account", route: "/account", noBar: true },
  { name: "profile", route: "/profile", noBar: true },
  { name: "organization", route: "/organization/details", save: true, noBar: true },
  { name: "members", route: "/organization/members", noBar: true },
  { name: "stock-declarations", route: "/stock-declarations", noBar: true },
];

/** As a phone's own setting does: Flutter takes the text size from the root font size. */
export const enlargeText = (page: Page) =>
  page.evaluate(() => {
    document.documentElement.style.fontSize = "200%";
  });

/**
 * What a person can press or fill in, and reads as a title, that is partly beyond the left or right
 * edge. Flutter draws on a canvas, so the page itself never scrolls sideways: its semantics tree
 * says where things are. What stands in a row that scrolls sideways on purpose is left out.
 */
async function beyondTheEdges(page: Page): Promise<string[]> {
  return page.evaluate(() => {
    const found: string[] = [];
    if (document.documentElement.scrollWidth > window.innerWidth) found.push("the page itself");
    const scrollsSideways = (element: Element) => {
      for (let up = element.parentElement; up; up = up.parentElement) {
        if (["scroll", "auto"].includes(getComputedStyle(up).overflowX)) return true;
      }
      return false;
    };
    const wanted = 'button, input, textarea, h1, h2, h3, [role="button"], [role="tab"], a';
    for (const element of document.querySelectorAll("flutter-view :is(" + wanted + ")")) {
      const box = element.getBoundingClientRect();
      if (box.width === 0 || box.height === 0) continue;
      if (box.left >= -1 && box.right <= window.innerWidth + 1) continue;
      if (scrollsSideways(element)) continue;
      const name = element.getAttribute("aria-label") ?? element.textContent ?? "";
      found.push(`"${name.trim().slice(0, 60)}" (${box.left.toFixed()} to ${box.right.toFixed()})`);
    }
    return found;
  });
}

/** Waits until the screen has loaded and drawn. */
async function settle(page: Page, what: string) {
  await expect
    .soft(page.getByRole("progressbar"), `${what}: still loading`)
    .toHaveCount(0, { timeout: 20_000 });
  await page.waitForTimeout(700);
}

async function open(page: Page, route: string) {
  await page.evaluate((to) => {
    location.hash = `#${to}`;
  }, route);
  await settle(page, route);
}

export async function shoot(page: Page, pass: Pass, name: string) {
  await settle(page, `${pass.name}/${name}`);
  expect
    .soft(await beyondTheEdges(page), `${pass.name}/${name}: beyond the edges of the screen`)
    .toEqual([]);
  await page.screenshot({ path: join(PICTURES, pass.name, `${name}.png`) });
}

async function expectBar(page: Page, pass: Pass, name: string) {
  for (const tab of TABS[pass.language]) {
    await expect
      .soft(page.getByRole("tab", { name: tab, exact: true }), `${pass.name}/${name}: ${tab}`)
      .toBeInViewport({ ratio: 1, timeout: 5_000 });
  }
}

/** Opens and pictures every screen. The page is signed in, on the app. */
export async function walkApp(page: Page, pass: Pass, records: Records, apiary: string) {
  page.setDefaultTimeout(20_000);
  await enableSemantics(page);
  if (pass.largeText) await enlargeText(page);
  // A new device starts empty: wait for its first download.
  await open(page, "/apiaries");
  await expect(page.getByRole("button", { name: apiary })).toBeVisible({ timeout: 60_000 });

  for (const { name, route, save, noBar } of screens(records)) {
    await open(page, route);
    // A redirect would picture another screen under this name.
    expect.soft(new URL(page.url()).hash, `${pass.name}/${name}`).toBe(`#${route}`);
    if (!noBar) await expectBar(page, pass, name);
    if (save) {
      await expect
        .soft(
          page.getByRole("button", { name: /^(Save|Guardar)$/ }),
          `${pass.name}/${name}: the Save button`,
        )
        .toBeInViewport({ ratio: 1, timeout: 5_000 });
    }
    await shoot(page, pass, name);
    if (name === "apiaries") {
      await page.getByRole("button", { name: /^(Map view|Vista de mapa)$/ }).click();
      await page.waitForTimeout(2_000); // The tiles.
      await expectBar(page, pass, "map");
      await shoot(page, pass, "map");
      await page.getByRole("button", { name: /^(List view|Vista de lista)$/ }).click();
    }
  }
}
