import { describe, expect, it } from "vitest";

import enGB from "./locales/en-GB.json";
import ptPT from "./locales/pt-PT.json";

// #1077: no raw error or server text reaches a person.
const sources = import.meta.glob(
  ["../App.tsx", "../components/**/*.{ts,tsx}", "../auth/**/*.{ts,tsx}", "../hooks/**/*.{ts,tsx}"],
  { query: "?raw", import: "default", eager: true },
) as Record<string, string>;

// An error's own text, however it is read.
const rawReads = [
  /\.(message|detail)\b/,
  /\bString\(\s*(e|err|error|\w*Error)\s*\)/,
  /\$\{\s*(e|err|error|\w*Error)\s*\}/,
  /\b(e|err|error|\w*Error)\??\.toString\(/,
  /\{[^{}]*\b(message|detail)\b[^{}]*\}\s*=\s*[\w.]*(e|err|error|Error)\b/,
  /(catch\s*\(|onError:\s*\(?)\s*\{[^{}]*\b(message|detail)\b/,
];

/** Comments and double-quoted strings (translation keys) are not reads. */
function code(source: string): string {
  return source.replace(/\/\*[\s\S]*?\*\/|^\s*\/\/.*$/gm, "").replace(/"[^"\n]*"/g, '""');
}

const reads = (source: string) => rawReads.some((pattern) => pattern.test(code(source)));

describe("no raw errors", () => {
  it("has no translated text that takes an error", () => {
    for (const bundle of [enGB, ptPT]) {
      expect(JSON.stringify(bundle)).not.toMatch(/\{\{\s*(error|err|message|detail)\b/);
    }
  });

  it("recognises the ways of reading one", () => {
    for (const source of [
      "show(error.message)",
      "show(problem.detail)",
      "show(String(error))",
      "show(`${error}`)",
      "show(err.toString())",
      "const { message } = error;",
      "const { detail: text } = query.error;",
      "try {} catch ({ message }) {}",
      "onError: ({ message }) => show(message),",
    ]) {
      expect(reads(source), source).toBe(true);
    }
    expect(reads('t("operatorBanner.message"); const { message } = props;')).toBe(false);
  });

  it("reads no error text in the app, components, auth and hooks", () => {
    const offenders = Object.entries(sources)
      .filter(([path]) => !path.includes(".test."))
      .filter(([, source]) => reads(source))
      .map(([path]) => path);

    expect(Object.keys(sources)).toContain("../App.tsx");
    expect(Object.keys(sources).some((path) => path.startsWith("../hooks/"))).toBe(true);
    expect(offenders).toEqual([]);
  });
});
