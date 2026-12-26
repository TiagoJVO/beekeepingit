import { readFileSync } from "node:fs";
import { join } from "node:path";
import { describe, expect, it } from "vitest";
import { displayName, shortMemberId } from "./memberIdentity";

describe("shortMemberId", () => {
  it("keeps the last 8 characters of a UUID, like the field app", () => {
    expect(shortMemberId("0b8f5a1e-3c4d-4e5f-8a9b-1c2d3e4f5a6b")).toBe("3e4f5a6b");
  });
});

// The same cases run against the identity service and the field app (#824).
const corpus = JSON.parse(
  readFileSync(join(process.cwd(), "../contracts/validation/display-name.corpus.json"), "utf8"),
) as { input: string; output: string | null }[];

describe("displayName (NFR-SEC-1)", () => {
  it.each(corpus)("agrees with the shared corpus on $input", ({ input, output }) => {
    expect(displayName(input)).toBe(output ?? undefined);
  });

  it.each([
    ["a plain name", "Ana Silva", "Ana Silva"],
    ["accents and other scripts", "João Müller عمر", "João Müller عمر"],
    ["padding and line breaks", "  Ana\n\tSilva\u00a0 ", "Ana Silva"],
    ["a right-to-left override", "Ana\u202e Silva", "Ana Silva"],
    ["zero-width characters", "A\u200bna\ufeff", "Ana"],
    ["the invisible tag block", "Ana\u{e0041}\u{e0042}", "Ana"],
    ["filler that renders blank", "Ana\u3164Silva", "Ana Silva"],
  ])("cleans %s", (_case, raw, expected) => {
    expect(displayName(raw)).toBe(expected);
  });

  it.each([
    ["missing", undefined],
    ["empty", ""],
    ["whitespace", "  \n "],
    ["only invisible characters", "\u200b\u202e"],
    ["only blank filler", "\u3164\u2800"],
  ])("returns undefined for a name that is %s", (_case, raw) => {
    expect(displayName(raw)).toBeUndefined();
  });
});
