// Plain, translated words for a failed request (#1077, FR-UX-1, NFR-I18N-1). Never an
// error's own message or the server's `detail`, which are English and technical.
import type { ParseKeys, TFunction } from "i18next";

import { ApiError } from "../api/client";

/** The reason when the failure has one worth telling, else `fallbackKey`. */
export function errorText(t: TFunction, error: unknown, fallbackKey: ParseKeys): string {
  if (error instanceof ApiError) {
    if (error.kind === "network") return t("error.network");
    if (error.kind === "unauthorized") return t("error.unauthorized");
    if (error.kind === "forbidden") return t("error.forbidden");
    if (error.kind === "rate-limited") return t("error.rateLimited");
    if (error.status >= 500) return t("error.server");
  }
  return t(fallbackKey);
}
