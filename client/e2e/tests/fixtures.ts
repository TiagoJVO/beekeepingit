import { test as base, type BrowserContext } from "@playwright/test";

/**
 * `test`, plus one rule every spec inherits: the app may not violate its own
 * Content-Security-Policy (#462, NFR-SEC-1).
 *
 * The policy is enforcing, so a violation is something the app tried to do and
 * could not: a blocked API call, worker, wasm module or tile. Often nothing
 * else turns red (a blank map is not an exception), so it is collected here and
 * fails the test that caused it, whatever that test was about.
 *
 * Import `test` and `expect` from this file, never from `@playwright/test`.
 *
 * Covered: every document and dedicated worker on the app and admin origins, in
 * every context the test opens. Not covered, because Playwright exposes no hook
 * into them: shared and service workers. Pages of the identity provider are
 * ignored; their policy is not ours.
 */
export interface CspViolation {
  document: string;
  directive: string;
  blocked: string;
  disposition: string;
}

export interface CspGuard {
  /** What has been seen so far, forgotten afterwards. For negative controls. */
  take(): CspViolation[];
}

const ownOrigins = new Set(
  [
    process.env.E2E_BASE_URL ?? "https://app.beekeepingit.local:8443",
    process.env.E2E_ADMIN_ORIGIN || "https://admin.beekeepingit.local:8443",
  ].map((url) => new URL(url).origin),
);

const MARKER = "[csp-violation]";

// Reported through the console because that is the one channel Playwright carries
// out of both documents and workers. Runs in the browser: no outer references.
function reportViolations(marker: string) {
  self.addEventListener("securitypolicyviolation", (event) => {
    const violation = event as SecurityPolicyViolationEvent;
    console.error(
      marker +
        JSON.stringify({
          document: violation.documentURI,
          directive: violation.effectiveDirective,
          blocked: violation.blockedURI,
          disposition: violation.disposition,
        }),
    );
  });
}

export const test = base.extend<{ csp: CspGuard }>({
  csp: [
    async ({ browser, context }, use) => {
      let violations: CspViolation[] = [];

      const watch = async (watched: BrowserContext) => {
        watched.on("console", (message) => {
          const text = message.text();
          if (!text.startsWith(MARKER)) return;
          const violation = JSON.parse(text.slice(MARKER.length)) as CspViolation;
          if (ownOrigins.has(new URL(violation.document).origin)) violations.push(violation);
        });
        watched.on("page", (page) =>
          page.on("worker", (worker) => {
            // A worker that is gone before this lands has nothing left to report.
            worker.evaluate(reportViolations, MARKER).catch(() => {});
          }),
        );
        await watched.addInitScript(reportViolations, MARKER);
      };

      await watch(context);
      // Several specs open a second client by hand; watch those too.
      const newContext = browser.newContext.bind(browser);
      browser.newContext = async (options) => {
        const created = await newContext(options);
        await watch(created);
        return created;
      };

      try {
        await use({
          take: () => {
            const taken = violations;
            violations = [];
            return taken;
          },
        });
      } finally {
        browser.newContext = newContext;
      }

      if (violations.length > 0) {
        throw new Error(
          `the app violated its own Content-Security-Policy ${violations.length} time(s):\n` +
            violations.map((violation) => `  ${JSON.stringify(violation)}`).join("\n"),
        );
      }
    },
    { auto: true },
  ],
});

export { expect } from "@playwright/test";
