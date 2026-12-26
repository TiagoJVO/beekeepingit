import { test, expect } from "./fixtures";
import { ADMIN_ORIGIN, contains, expectContentType, gotoSameOriginDocument } from "./helpers";

/**
 * Cache and security headers of the admin bundle, as served (#706, NFR-SEC-1, NFR-PER-1).
 *
 * admin/src/nginxConf.test.ts reads the config file; only this reads what nginx
 * put on the wire. Vite hashes everything under /assets/, so those files are
 * immutable while the document naming them revalidates (admin/nginx.conf).
 *
 * The probes are in-page fetches for the reason cache-headers.spec.ts gives:
 * Playwright's Node-side requests cannot resolve the dev hostnames.
 */

// The document, the explicit file, and a client-side route that exists only
// through the SPA fallback.
const DOCUMENT_PATHS = ["/", "/index.html", "/members"];

type Probe = { path: string; status: number; headers: Record<string, string>; body: string };

test.skip(!ADMIN_ORIGIN, "E2E_ADMIN_ORIGIN is not set");

test("the served admin bundle caches hashed assets only and keeps its security headers", async ({
  page,
}) => {
  await gotoSameOriginDocument(page, ADMIN_ORIGIN);

  const probe = (paths: string[]): Promise<Probe[]> =>
    page.evaluate(
      (list: string[]) =>
        Promise.all(
          list.map(async (path) => {
            const res = await fetch(path, { cache: "no-store" });
            return {
              path,
              status: res.status,
              headers: Object.fromEntries(res.headers),
              body: await res.text(),
            };
          }),
        ),
      paths,
    );

  const documents = await probe(DOCUMENT_PATHS);
  for (const { path, status, headers } of documents) {
    expect(status, path).toBe(200);
    expectContentType(path, contains("text/html"), headers["content-type"] ?? null);
    expect(headers["cache-control"], `${path} must revalidate`).toBe("no-cache");
  }

  // Read the asset names from the served document: they change with every build.
  const assetPaths = [
    ...documents[0].body.matchAll(/(?:src|href)="(\/assets\/[^"]+\.(?:js|css))"/g),
  ]
    .map((match) => match[1])
    .sort();
  expect(
    assetPaths.some((path) => path.endsWith(".js")),
    "the document names no script",
  ).toBe(true);
  expect(
    assetPaths.some((path) => path.endsWith(".css")),
    "the document names no stylesheet",
  ).toBe(true);

  const assets = await probe(assetPaths);
  for (const { path, status, headers } of assets) {
    expect(status, path).toBe(200);
    expectContentType(
      path,
      contains(path.endsWith(".js") ? "javascript" : "text/css"),
      headers["content-type"] ?? null,
    );
    expect(headers["cache-control"], `${path} is content-hashed`).toBe(
      "max-age=31536000, immutable",
    );
  }

  for (const { path, headers } of [documents[0], assets[0]]) {
    expect(headers["x-content-type-options"], path).toBe("nosniff");
    expect(headers["referrer-policy"], path).toBe("strict-origin-when-cross-origin");
    expect(headers["x-frame-options"], path).toBe("DENY");
    expect(headers["content-security-policy"], path).toContain("frame-ancestors 'none'");
    expect(headers["content-security-policy-report-only"], path).toBeUndefined();
  }
});
