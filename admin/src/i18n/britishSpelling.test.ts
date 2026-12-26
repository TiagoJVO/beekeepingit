import { describe, expect, it } from "vitest";

import enGB from "./locales/en-GB.json";

/** Every string in the bundle. Keys keep the domain spelling; only copy is checked. */
function values(node: unknown): string[] {
  return typeof node === "string" ? [node] : Object.values(node as object).flatMap(values);
}

// -ize verbs (but not size, prize, seize), the common -or words and "center".
const AMERICAN = new RegExp(
  [
    "\\b(?![a-z]*(?:size|sized|sizes|sizing|prize|prizes|seize|seized)\\b)[a-z]{2,}iz(?:e[sd]?|er|ing|ations?)\\b",
    "\\b(?:color|favor|neighbor|behavior|flavor|harbor|honor(?!ar)|humor(?!ous)|labor(?!a)|odor|vapor|analyz)",
    "center",
  ].join("|"),
  "i",
);

describe("British spelling (D-34, #753)", () => {
  it("has a pattern that sees American spellings only", () => {
    for (const text of ["Organization", "Maximize map", "Favorite color"]) {
      expect(text).toMatch(AMERICAN);
    }
    for (const text of ["Font size", "Resize", "Floor editor", "Laboratory"]) {
      expect(text).not.toMatch(AMERICAN);
    }
  });

  it("has no American spelling in any English text", () => {
    expect(values(enGB).filter((text) => AMERICAN.test(text))).toEqual([]);
  });
});
