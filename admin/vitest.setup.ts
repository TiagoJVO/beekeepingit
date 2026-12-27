import "@testing-library/jest-dom/vitest";
import { afterEach, expect } from "vitest";
import { cleanup } from "@testing-library/react";
// jest-axe ships CommonJS; import the matcher and register it on vitest's expect.
import { toHaveNoViolations } from "jest-axe";
import { initI18n } from "./src/i18n";

expect.extend(toHaveNoViolations);

// Vitest 5 no longer reads the `jest.Matchers` declaration of @types/jest-axe.
declare module "vitest" {
  // Merged declarations must list the same type parameters, used or not.
  // eslint-disable-next-line @typescript-eslint/no-unused-vars
  interface Matchers<R, T> {
    toHaveNoViolations(): R;
  }
}

// Initialize i18n once and pin British English for deterministic assertions on rendered strings.
const i18n = initI18n();
void i18n.changeLanguage("en-GB");

afterEach(() => {
  cleanup();
});
