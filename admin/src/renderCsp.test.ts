// Runs a shell script against temp files; no DOM. See nginxConf.test.ts for why `node`.
// @vitest-environment node
import { spawnSync } from "node:child_process";
import { mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { fileURLToPath } from "node:url";
import { afterEach, beforeEach, describe, expect, it } from "vitest";

/**
 * `render-csp.sh` puts an environment's origins into the enforcing CSP while the
 * image is built (#462, NFR-SEC-1). An enforcing policy naming the wrong host
 * breaks sign-in with the pod Ready, so what matters most here is every way it
 * must REFUSE. `client/render-csp.sh` is the same file, byte for byte
 * (scripts/check-web-image-hardening.sh), so this covers both images.
 */
const script = fileURLToPath(new URL("../render-csp.sh", import.meta.url));

const AUTH = "https://auth.example.test:8443";
const API = "https://app.example.test";

let dir: string;
let conf: string;

beforeEach(() => {
  dir = mkdtempSync(join(tmpdir(), "render-csp-"));
  conf = join(dir, "nginx.conf");
  mkdirSync(join(dir, "html", "assets"), { recursive: true });
  writeFileSync(conf, `connect-src 'self' __CSP_AUTH_ORIGIN__ __CSP_API_ORIGIN__;\n`);
  writeFileSync(
    join(dir, "html", "assets", "index-abc.js"),
    `const e={A:"${AUTH}/application/o/x/",B:"${API}"};`,
  );
});

afterEach(() => rmSync(dir, { recursive: true, force: true }));

function render(env: Record<string, string>) {
  const result = spawnSync(
    "sh",
    [script, conf, join(dir, "html"), "CSP_AUTH_ORIGIN", "CSP_API_ORIGIN"],
    { env: { PATH: process.env.PATH, ...env }, encoding: "utf8" },
  );
  return { status: result.status, stderr: result.stderr, conf: readFileSync(conf, "utf8") };
}

describe("render-csp.sh", () => {
  it("replaces every placeholder with the environment's origin", () => {
    const result = render({ CSP_AUTH_ORIGIN: AUTH, CSP_API_ORIGIN: API });
    expect(result.stderr).toBe("");
    expect(result.status).toBe(0);
    expect(result.conf).toBe(`connect-src 'self' ${AUTH} ${API};\n`);
  });

  it.each([
    ["is unset", {}],
    ["is empty", { CSP_AUTH_ORIGIN: "" }],
    ["is a wildcard", { CSP_AUTH_ORIGIN: "https://*.example.test" }],
    ["is a bare scheme", { CSP_AUTH_ORIGIN: "https:" }],
    ["is plaintext http", { CSP_AUTH_ORIGIN: "http://auth.example.test:8443" }],
    ["carries a path", { CSP_AUTH_ORIGIN: `${AUTH}/application` }],
    ["smuggles in a second source", { CSP_AUTH_ORIGIN: `${AUTH} https://evil.test` }],
    ["smuggles in a directive", { CSP_AUTH_ORIGIN: `${AUTH};script-src` }],
    ["smuggles in a second line", { CSP_AUTH_ORIGIN: `${AUTH}\nhttps://evil.test` }],
    ["is another environment's host", { CSP_AUTH_ORIGIN: "https://auth.other.test" }],
    ["drops the port the bundle uses", { CSP_AUTH_ORIGIN: "https://auth.example.test" }],
    ["is only a prefix of the bundle's host", { CSP_AUTH_ORIGIN: "https://auth.example.te" }],
  ])("fails, naming the variable, when an origin %s", (_case, env) => {
    const result = render({ CSP_API_ORIGIN: API, ...env });
    expect(result.status).toBe(1);
    expect(result.stderr).toContain("CSP_AUTH_ORIGIN");
  });

  it("fails when the config has no placeholder for a variable", () => {
    writeFileSync(conf, "connect-src 'self' __CSP_AUTH_ORIGIN__;\n");
    const result = render({ CSP_AUTH_ORIGIN: AUTH, CSP_API_ORIGIN: API });
    expect(result.status).toBe(1);
    expect(result.stderr).toContain("CSP_API_ORIGIN");
  });

  it("fails when the config has a placeholder nobody supplies", () => {
    writeFileSync(conf, "__CSP_AUTH_ORIGIN__ __CSP_API_ORIGIN__ __CSP_NEW_ORIGIN__;\n");
    const result = render({ CSP_AUTH_ORIGIN: AUTH, CSP_API_ORIGIN: API });
    expect(result.status).toBe(1);
    expect(result.stderr).toContain("__CSP_NEW_ORIGIN__");
  });
});
