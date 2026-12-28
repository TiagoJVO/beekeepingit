import { test, expect } from "./fixtures";
import { join } from "node:path";

/**
 * The sign-up page in a Portuguese browser (#1083, NFR-I18N-1): the field names are European
 * Portuguese. The rules behind them are tested in infra/ci/authentik-sign-in-pages-test.py.
 */
const AUTH = process.env.E2E_AUTH_ORIGIN ?? "https://auth.beekeepingit.local:8443";
const PICTURE = join(__dirname, "..", "sign-in-look", "sign-up-portuguese-phone.png");

test.use({ locale: "pt-PT", viewport: { width: 390, height: 844 } });

test("sign-up names its fields in European Portuguese", async ({ page }) => {
  await page.goto(`${AUTH}/if/flow/beekeepingit-enrollment/`);
  for (const name of ["Nome de utilizador", "Email", "Palavra-passe", "Repetir palavra-passe"]) {
    await expect(page.getByPlaceholder(name, { exact: true })).toBeVisible({ timeout: 60_000 });
  }
  await page.screenshot({ path: PICTURE, fullPage: true });
});
