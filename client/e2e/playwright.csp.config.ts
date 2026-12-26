import { defineConfig } from "@playwright/test";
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
});
