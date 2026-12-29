// Reads the stylesheet as text: jsdom computes neither contrast nor the cascade.
// @vitest-environment node
import { existsSync, readFileSync } from "node:fs";
import { describe, expect, it } from "vitest";

const read = (path: string) => readFileSync(new URL(path, import.meta.url), "utf8");
const css = read("./styles.css").replace(/\/\*[\s\S]*?\*\//g, "");

/** Every innermost `selector { declarations }`; a rule inside `@media` keeps the query in `media`. */
function parseRules(source: string) {
  const rules: { media: string; selectors: string[]; declarations: Map<string, string> }[] = [];
  const block =
    /(@media[^{]+)\{((?:[^{}]*\{[^{}]*\})*)\s*\}|([^{}@]+)\{([^{}]*)\}|@font-face\s*\{[^{}]*\}/g;
  for (const match of source.matchAll(block)) {
    if (match[1]) {
      for (const rule of parseRules(match[2]!)) rules.push({ ...rule, media: match[1].trim() });
    } else if (match[3]) {
      const declarations = new Map<string, string>();
      for (const declaration of match[4]!.split(";")) {
        const colon = declaration.indexOf(":");
        if (colon < 0) continue;
        declarations.set(declaration.slice(0, colon).trim(), declaration.slice(colon + 1).trim());
      }
      const selectors = match[3].split(",").map((s) => s.trim());
      rules.push({ media: "", selectors, declarations });
    }
  }
  return rules;
}

const rules = parseRules(css);
const roots = rules.filter((r) => r.selectors.includes(":root"));
const [brand, light] = roots.filter((r) => r.media === "");
const dark = roots.find((r) => r.media.includes("prefers-color-scheme: dark"));

/** The declaration a selector ends up with outside any media query. */
function declared(selector: string, property: string): string | undefined {
  return rules
    .filter((r) => r.media === "" && r.selectors.includes(selector))
    .map((r) => r.declarations.get(property))
    .filter((value) => value !== undefined)
    .at(-1);
}

const themes = {
  light: new Map([...brand!.declarations, ...light!.declarations]),
  dark: new Map([...brand!.declarations, ...light!.declarations, ...dark!.declarations]),
};

function colour(theme: Map<string, string>, role: string): string {
  const value = theme.get(role);
  if (value === undefined) throw new Error(`no ${role}`);
  const reference = /^var\((--[\w-]+)\)$/.exec(value);
  return reference ? colour(theme, reference[1]!) : value;
}

function luminance(hex: string): number {
  const [r, g, b] = [1, 3, 5].map((i) => {
    const c = parseInt(hex.slice(i, i + 2), 16) / 255;
    return c <= 0.04045 ? c / 12.92 : ((c + 0.055) / 1.055) ** 2.4;
  });
  return 0.2126 * r! + 0.7152 * g! + 0.0722 * b!;
}

function contrast(a: string, b: string): number {
  const [low, high] = [luminance(a), luminance(b)].sort((x, y) => x - y);
  return (high! + 0.05) / (low! + 0.05);
}

describe("brand tokens (#1086, D-18)", () => {
  const dart = read("../../client/lib/theming/brand_tokens.dart");
  const defined = new Map(
    [...dart.matchAll(/static const (\w+) = Color\(0xFF([0-9A-F]{6})\)/g)].map((m) => [
      `--${m[1]!.replace(/([a-z])([A-Z0-9])/g, "$1-$2").toLowerCase()}`,
      `#${m[2]!.toLowerCase()}`,
    ]),
  );

  it("holds the values the field app defines", () => {
    const tokens = [...brand!.declarations].filter(([name]) => name.startsWith("--"));
    expect(tokens.length).toBeGreaterThan(10);
    for (const [name, value] of tokens) expect([name, value]).toEqual([name, defined.get(name)]);
  });

  it("writes no colour outside the token block", () => {
    const tokenBlock = /:root\s*\{[^}]*\}/.exec(css)![0];
    expect(css.replace(tokenBlock, "")).not.toMatch(/#[0-9a-f]{3,8}\b|hsl\(/i);
  });

  it("loads nothing from another host, and every file it names exists", () => {
    expect(css).not.toMatch(/https?:|\/\//);
    const urls = [...css.matchAll(/url\("?([^")]+)"?\)/g)].map((m) => m[1]!);
    expect(urls).toHaveLength(3);
    for (const url of urls) {
      expect(existsSync(new URL(url, new URL("./styles.css", import.meta.url))), url).toBe(true);
    }
  });
});

describe.each(Object.entries(themes))("contrast, %s theme (WCAG 2.2 AA)", (_name, theme) => {
  const text: [string, string][] = [
    ["--text", "--ground"],
    ["--text", "--card"],
    ["--text-muted", "--ground"],
    ["--text-muted", "--card"],
    ["--action-text", "--ground"],
    ["--action-text", "--card"],
    ["--error", "--ground"],
    ["--error", "--card"],
    ["--on-error", "--error"],
    ["--on-header", "--header"],
    ["--on-header", "--brand-ground"],
    ["--on-banner", "--banner"],
    ["--banner-button-text", "--banner-button"],
    ["--on-primary", "--primary"],
    ["--on-primary", "--primary-hover"],
    ["--badge-text", "--badge"],
  ];
  const boundaries: [string, string][] = [
    ["--control-border", "--ground"],
    ["--control-border", "--card"],
    ["--action-border", "--ground"],
    ["--action-border", "--card"],
    ["--focus", "--ground"],
    ["--focus", "--card"],
    ["--on-header", "--header"],
    ["--header-border", "--header"],
    ["--on-banner", "--banner"],
    // WCAG asks nothing of a disabled button; its dim label stays legible.
    ["--disabled-text", "--disabled"],
  ];

  it.each(text)("text %s on %s reaches 4.5:1", (foreground, ground) => {
    expect(contrast(colour(theme, foreground), colour(theme, ground))).toBeGreaterThanOrEqual(4.5);
  });

  it.each(boundaries)("boundary %s on %s reaches 3:1", (foreground, ground) => {
    expect(contrast(colour(theme, foreground), colour(theme, ground))).toBeGreaterThanOrEqual(3);
  });
});

describe("the rules that use the roles (#1087)", () => {
  it.each([
    [".field input", "border", "1px solid var(--control-border)"],
    [".btn-secondary", "border-color", "var(--action-border)"],
    [".btn-secondary", "color", "var(--action-text)"],
    [".btn-primary", "background", "var(--primary)"],
    // D-18: the one primary action of a screen.
    [".btn-primary", "min-height", "56px"],
    [".btn-danger", "background", "var(--error)"],
    [".btn-danger", "color", "var(--on-error)"],
    [":focus-visible", "outline", "3px solid var(--focus)"],
    // Inset, so that the dialog's ring lies on the card and not on the dimmed page.
    [".modal:focus-visible", "outline-offset", "-3px"],
    // The same colour as the text there, checked above.
    [".topbar", "--focus", "var(--on-header)"],
    [".operator-banner", "--focus", "var(--on-banner)"],
    [".brand-page", "background", "var(--brand-ground)"],
    [".product-logo", "width", "12rem"],
    // Logo and area label do not fit side by side at 320px.
    [".topbar-brand", "flex-wrap", "wrap"],
    // A member id is compared by eye: it stays in one piece.
    [".data-table code", "white-space", "nowrap"],
    [".data-table .muted", "white-space", "nowrap"],
    // A name may be 200 characters with no space; `break-word` would not let its cell shrink.
    [".roster bdi", "overflow-wrap", "anywhere"],
    [".operator-banner p", "min-width", "0"],
    [".card > :first-child", "margin-top", "0"],
    [".org-list", "margin", "1rem 0 0"],
    [".btn:disabled", "background", "var(--disabled)"],
    [".btn:disabled", "color", "var(--disabled-text)"],
    [".modal-backdrop", "margin", "0"],
    [".btn:disabled", "cursor", "not-allowed"],
  ])("%s has %s: %s", (selector, property, value) => {
    expect(declared(selector, property)).toBe(value);
  });

  it("keeps one focus ring rule", () => {
    const outlines = rules.filter((r) => r.declarations.has("outline"));
    expect(outlines.map((r) => r.selectors)).toEqual([[":focus-visible"]]);
  });

  it("gives controls the page's typeface", () => {
    for (const control of ["button", "input", "select", "textarea"]) {
      expect(declared(control, "font")).toBe("inherit");
    }
  });
});
