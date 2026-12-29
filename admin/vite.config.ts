import { defineConfig } from "vitest/config";
import react from "@vitejs/plugin-react";

// Online-only browser SPA (NFR-ROL-2, D-5): no PWA plugin, no service worker, no offline
// caching — deliberately absent. See admin/README.md.
export default defineConfig({
  plugins: [react()],
  server: {
    port: 5174,
    // The fonts and the logo stay where the field app and the brand guide keep them.
    fs: { allow: [".", "../client/fonts", "../docs/brand/logos"] },
  },
  test: {
    environment: "jsdom",
    globals: true,
    setupFiles: ["./vitest.setup.ts"],
    css: false,
    // Only a guard against a hang. The slowest tests take 0.5s alone but over 5s, the default, on a
    // machine 15 times slower. Waiting for data is not covered by this: see src/test/settleQueries.ts.
    testTimeout: 20_000,
    coverage: {
      provider: "v8",
      reportsDirectory: "./coverage",
      include: ["src/**/*.{ts,tsx}"],
      exclude: ["src/**/*.test.{ts,tsx}", "src/main.tsx", "src/vite-env.d.ts"],
    },
  },
});
