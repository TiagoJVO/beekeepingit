import { describe, expect, it } from "vitest";

import enGB from "./locales/en-GB.json";
import ptPT from "./locales/pt-PT.json";

// #1077: no raw error or server text reaches a person.
const sources = import.meta.glob(["../components/**/*.{ts,tsx}", "../auth/**/*.{ts,tsx}"], {
  query: "?raw",
  import: "default",
  eager: true,
}) as Record<string, string>;

describe("no raw errors", () => {
  it("has no translated text that takes an error", () => {
    for (const bundle of [enGB, ptPT]) {
      expect(JSON.stringify(bundle)).not.toMatch(/\{\{\s*(error|err|message|detail)\b/);
    }
  });

  it("reads no .message or .detail in components and auth", () => {
    const offenders = Object.entries(sources)
      .filter(([path]) => !path.includes(".test."))
      .flatMap(([path, source]) => {
        // Comments and string literals (translation keys) are not reads.
        const code = source
          .replace(/\/\*[\s\S]*?\*\/|^\s*\/\/.*$/gm, "")
          .replace(/"[^"\n]*"/g, '""');
        return /\.(message|detail)\b/.test(code) ? [path] : [];
      });

    expect(Object.keys(sources).length).toBeGreaterThan(5);
    expect(offenders).toEqual([]);
  });
});
