import { describe, expect, it } from "vitest";

import enGB from "./locales/en-GB.json";

/** Every string in the bundle. Keys keep the domain spelling; only copy is checked. */
function values(node: unknown): string[] {
  return typeof node === "string" ? [node] : Object.values(node as object).flatMap(values);
}

describe("British spelling (D-34, #753)", () => {
  it("has no American spelling in any English text", () => {
    expect(values(enGB).filter((text) => /organiz|center/i.test(text))).toEqual([]);
  });
});
