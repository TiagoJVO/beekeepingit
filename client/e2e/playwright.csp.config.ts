import { defineConfig, devices } from "@playwright/test";
import base from "./playwright.config";

/**
 * The enforcing-CSP proof (#462): the same browser setup as the cluster suite,
 * against the two web images behind `csp/stub-gateway.ts` instead of a cluster.
 * Run with `npm run test:csp`; see README.md for the images it needs.
 */
export default defineConfig(base, {
  testDir: "./csp",
  timeout: 120_000,
  // One stub gateway on one fixed port: the bundles have it compiled in.
  workers: 1,
  projects: [
    ...(base.projects ?? []),
    {
      // Flutter takes other paths outside Chromium (images decode through blob:
      // URLs), so a policy can be right in one engine and blank the map in the
      // next. Only the main flows: the rest leans on Chromium-only hooks.
      name: "firefox",
      grep: /signs in/,
      use: {
        ...devices["Desktop Firefox"],
        launchOptions: {
          args: [],
          // Firefox's counterpart to --host-resolver-rules: these resolve to loopback.
          firefoxUserPrefs: {
            "network.dns.localDomains":
              "app.beekeepingit.local,auth.beekeepingit.local,admin.beekeepingit.local",
          },
        },
      },
    },
  ],
});
