// @vitest-environment node
import { readFileSync } from "node:fs";
import { expect, it } from "vitest";

const read = (path: string) => readFileSync(new URL(path, import.meta.url));

it("shows the field app's icon and theme colour on the tab (#1086)", () => {
  // A copy, because index.html cannot point outside the package under `npm run dev`.
  expect(read("../public/favicon.png").equals(read("../../client/web/favicon.png"))).toBe(true);
  const page = read("../index.html").toString("utf8");
  expect(page).toContain('<link rel="icon" type="image/png" href="/favicon.png" />');
  expect(page).toContain('<meta name="theme-color" content="#FCAE1A" />');
});
