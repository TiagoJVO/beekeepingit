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
  /** Only this screen, when it is not all of them. */
  only?: string;
}

const { defaultBrowserType: _, ...pixel7 } = devices["Pixel 7"];
const smallAndroid: BrowserContextOptions = {
  ...pixel7,
  viewport: { width: 360, height: 800 },
  screen: { width: 360, height: 800 },
  deviceScaleFactor: 2,
};

/** The narrowest: its bar has the least room for the names. Sharp, to measure their letters. */
const narrow: BrowserContextOptions = {
  ...pixel7,
  viewport: { width: 320, height: 640 },
  screen: { width: 320, height: 640 },
  deviceScaleFactor: 4,
};

/**
 * Four, so that each phone, theme, language and text size is seen twice without all sixteen, and
 * the bottom bar at 320 pixels. The spec changes the language after the last one, so that one is
 * in English.
 */
export const PASSES: Pass[] = [
  ["pixel-7-light-en", pixel7, "light", "en-GB", false] as const,
  ["pixel-7-dark-pt", pixel7, "dark", "pt-PT", false] as const,
  ["360x800-light-pt-large-text", smallAndroid, "light", "pt-PT", true] as const,
  ["320x640-light-pt-large-text", narrow, "light", "pt-PT", true, "home"] as const,
  ["360x800-dark-en-large-text", smallAndroid, "dark", "en-GB", true] as const,
].map(([name, device, colorScheme, language, largeText, only]) => ({
  name,
  device,
  colorScheme,
  language,
  largeText,
  only,
}));

/** The records the walk opens. */
export interface Records {
  apiaryId: string;
  activityId: string;
  journeyId: string;
  todoId: string;
}

const SAVE = /^(Save|Guardar)( profile| perfil)?$/;

const TABS: Record<Language, string[]> = {
  "en-GB": ["Apiaries", "Activities", "Home", "Journeys", "Todos"],
  "pt-PT": ["Apiários", "Atividades", "Início", "Jornadas", "Tarefas"],
};

interface Screen {
  name: string;
  route: string;
  /** What it shows once it has loaded. */
  shows: RegExp;
  /** It has the pinned Save button. */
  save?: boolean;
  /** It stands outside the shell, so it has no bottom bar. */
  noBar?: boolean;
}

const screens = ({ apiaryId, activityId, journeyId, todoId }: Records): Screen[] => {
  const save = { save: true, shows: /Save|Guardar/ };
  return [
    { name: "home", route: "/home", shows: /Rever as rainhas/ },
    { name: "apiaries", route: "/apiaries", shows: /Encosta Nova/ },
    { name: "apiary", route: `/apiaries/${apiaryId}`, shows: /12 (hives|colmeias)/ },
    { name: "apiary-new", route: "/apiaries/new", ...save },
    { name: "apiary-edit", route: `/apiaries/${apiaryId}/edit`, ...save },
    {
      name: "apiary-activities",
      route: `/apiaries/${apiaryId}/activities`,
      shows: /Honey harvest|Cresta/,
    },
    { name: "apiary-history", route: `/apiaries/${apiaryId}/history`, shows: /Created|Criação/ },
    { name: "activities", route: "/activities", shows: /Encosta Nova/ },
    {
      name: "activity",
      route: `/apiaries/${apiaryId}/activities/${activityId}`,
      shows: /2026-ALENTEJO/,
    },
    { name: "activity-new", route: `/activities/new/${apiaryId}`, ...save },
    { name: "journeys", route: "/journeys", shows: /Colheita de primavera/ },
    { name: "journey", route: `/journeys/${journeyId}`, shows: /42[.,]5/ },
    { name: "journey-new", route: "/journeys/new", ...save },
    { name: "journey-stats", route: `/journeys/${journeyId}/stats`, shows: /42[.,]5/ },
    { name: "todos", route: "/todos", shows: /Encomendar cera/ },
    { name: "todo", route: `/todos/${todoId}`, shows: /Rever as rainhas/ },
    { name: "todo-new", route: "/todos/new", ...save },
    { name: "account", route: "/account", shows: /@/, noBar: true },
    { name: "profile", route: "/profile", noBar: true, ...save },
    { name: "organization", route: "/organization/details", noBar: true, ...save },
    { name: "export", route: "/organization/export", shows: /Export|Exportar/, noBar: true },
    { name: "members", route: "/organization/members", shows: /Admin/, noBar: true },
    {
      // What it says depends on who else the organization has by then.
      name: "leave",
      route: "/organization/leave",
      shows: /lose access to|only member|only admin|Deixa de ter acesso|mais membros|Mais ninguém/,
      noBar: true,
    },
    {
      // No invitation from another organization exists for this user: the screen says so.
      name: "invitation-gone",
      route: "/organization/invitations/none",
      shows: /no longer available|já não está disponível/,
      noBar: true,
    },
    {
      name: "stock-declarations",
      route: "/stock-declarations",
      shows: /Current hive count|Colmeias atuais/,
      noBar: true,
    },
  ];
};

/** As a phone's own setting does: Flutter takes the text size from the root font size. */
export const enlargeText = (page: Page) =>
  page.evaluate(() => {
    document.documentElement.style.fontSize = "200%";
  });

/**
 * What a person can press or fill in, and reads as a title, that is partly beyond the left or right
 * edge. Flutter draws on a canvas, so the page itself never scrolls sideways: its semantics tree
 * says where things are. It clips them inside a list or a form, so this sees headers, bars and
 * floating buttons; what is cut inside a list is for the widget tests and for a person to see.
 */
async function beyondTheEdges(page: Page): Promise<string[]> {
  return page.evaluate(() => {
    const found: string[] = [];
    if (document.documentElement.scrollWidth > window.innerWidth) found.push("the page itself");
    const scrollsSideways = (element: Element) => {
      for (let up = element.parentElement; up; up = up.parentElement) {
        // The computed style is "auto" in every list that scrolls down as well.
        if ((up as HTMLElement).style.overflowX === "scroll") return true;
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

async function open(page: Page, route: string) {
  await page.evaluate((to) => {
    location.hash = `#${to}`;
  }, route);
  await page.waitForTimeout(700); // The change of screen.
}

/** Waits until the screen says this. A loading indicator has no role to wait for. */
async function expectShows(page: Page, what: string, text: RegExp) {
  await expect
    .soft(async () => {
      const said = await page.evaluate(() =>
        [...document.querySelectorAll("flutter-view *")]
          .map((element) => `${element.getAttribute("aria-label") ?? ""} ${element.textContent}`)
          .join(" "),
      );
      expect(said).toMatch(text);
    }, `${what}: what it shows once loaded`)
    .toPass({ timeout: 20_000 });
}

export async function shoot(page: Page, pass: Pass, name: string) {
  await page.waitForTimeout(500); // What is still being drawn.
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

/**
 * How tall the letters of a tab's name are, and how tall they would be at 12 pixels in the same
 * typeface, in screen pixels. The name is the last thing drawn in the tab, below its icon.
 */
async function nameHeights(page: Page, tab: string) {
  const box = await page
    .getByRole("tab", { name: tab, exact: true })
    .boundingBox({ timeout: 5_000 })
    .catch(() => null);
  if (!box) return { drawn: 0, atTwelve: 12 }; // Not there: too small, and the walk goes on.
  // Inside the tab: the row that its edge shares with what is around it is not a letter.
  const clip = { x: box.x + 2, y: box.y + 2, width: box.width - 4, height: box.height - 4 };
  const png = (await page.screenshot({ clip })).toString("base64");
  return page.evaluate(
    async ({ png, tab }) => {
      const canvas = document.createElement("canvas");
      const context = canvas.getContext("2d", { willReadFrequently: true })!;
      /** The height of the lowest run of rows with letters in them. */
      const lowestRun = () => {
        const { data, width, height } = context.getImageData(0, 0, canvas.width, canvas.height);
        // How far from the background, the corner, each row gets.
        const rows = Array.from({ length: height }, (_, y) => {
          let far = 0;
          for (let x = 0; x < width; x++) {
            const at = (y * width + x) * 4;
            const away = [0, 1, 2].map((c) => Math.abs(data[at + c] - data[c]));
            far = Math.max(far, ...away);
          }
          return far;
        });
        // Half, so that the soft edge of a letter does not count.
        const inked = rows.map((far) => far > Math.max(...rows) / 2);
        const last = inked.lastIndexOf(true);
        return last - inked.lastIndexOf(false, last);
      };

      const bytes = Uint8Array.from(atob(png), (char) => char.charCodeAt(0));
      const picture = await createImageBitmap(new Blob([bytes], { type: "image/png" }));
      canvas.width = picture.width;
      canvas.height = picture.height;
      context.drawImage(picture, 0, 0);
      const drawn = lowestRun();

      const file = await fetch("assets/fonts/Archivo/Archivo-SemiBold.ttf");
      if (!file.ok) throw new Error(`the typeface: ${file.status}`);
      const face = await new FontFace("Reference", await file.arrayBuffer()).load();
      document.fonts.add(face);
      context.fillStyle = "black";
      context.fillRect(0, 0, canvas.width, canvas.height);
      context.fillStyle = "white";
      context.font = `${12 * devicePixelRatio}px Reference`;
      context.fillText(tab, 4, canvas.height / 2);
      return { drawn, atTwelve: lowestRun() };
    },
    { png, tab },
  );
}

/** Opens and pictures every screen. The page is signed in, on the app. */
export async function walkApp(page: Page, pass: Pass, records: Records, apiary: string) {
  page.setDefaultTimeout(20_000);
  await enableSemantics(page);
  if (pass.largeText) await enlargeText(page);
  // A new device starts empty: wait for its first download.
  const [first, record] = pass.only ? ["/home", /Rever as rainhas/] : ["/apiaries", apiary];
  await open(page, first);
  await expect(page.getByRole("button", { name: record }).first()).toBeVisible({ timeout: 60_000 });

  for (const { name, route, shows, save, noBar } of screens(records)) {
    if (pass.only && name !== pass.only) continue;
    await open(page, route);
    await expectShows(page, `${pass.name}/${name}`, shows);
    // A redirect would picture another screen under this name.
    expect.soft(new URL(page.url()).hash, `${pass.name}/${name}`).toBe(`#${route}`);
    if (!noBar) await expectBar(page, pass, name);
    if (save) {
      await expect
        .soft(page.getByRole("button", { name: SAVE }), `${pass.name}/${name}: the Save button`)
        .toBeInViewport({ ratio: 1, timeout: 5_000 });
    }
    await shoot(page, pass, name);
    if (name === "home") {
      // The last name: not the selected one, and with no accent and nothing below the line.
      const { drawn, atTwelve } = await nameHeights(page, TABS[pass.language][4]);
      expect
        .soft(drawn, `${pass.name}: the letters of the bottom bar, in screen pixels`)
        .toBeGreaterThanOrEqual(atTwelve - 1);
    }
    if (name === "apiaries") {
      await page.getByRole("button", { name: /^(Map view|Vista de mapa)$/ }).click();
      await page.waitForTimeout(2_000); // The tiles.
      await expectBar(page, pass, "map");
      await shoot(page, pass, "map");
      await page.getByRole("button", { name: /^(List view|Vista de lista)$/ }).click();
    }
  }
}

/** Changes the language where a person does. What confirms it must already be in the new one. */
export async function changeLanguage(page: Page, pass: Pass, language: Language) {
  const portuguese = language === "pt-PT";
  await open(page, "/account");
  await page.getByRole("button", { name: /^(Preferred language|Idioma preferido)/ }).click();
  await page.getByRole("menuitem", { name: portuguese ? "Português" : "English" }).click();
  await page.getByRole("button", { name: SAVE }).click();
  await expect(
    page.getByText(portuguese ? "Perfil guardado." : "Profile saved.").first(),
  ).toBeVisible();
  await shoot(page, pass, "language-saved");
}
