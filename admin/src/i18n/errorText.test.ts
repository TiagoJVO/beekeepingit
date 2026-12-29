import { describe, expect, it } from "vitest";

import { ApiError } from "../api/client";
import { errorText } from "./errorText";
import i18n from "./index";

describe.each(["en-GB", "pt-PT"])("errorText in %s (#1077)", (language) => {
  const t = i18n.getFixedT(language);
  const raw = "raw server text";

  it.each([
    [new ApiError("network", 0, raw), "error.network"],
    [new ApiError("unauthorized", 401, raw), "error.unauthorized"],
    [new ApiError("forbidden", 403, raw), "error.forbidden"],
    [new ApiError("rate-limited", 429, raw), "error.rateLimited"],
    [new ApiError("http", 503, raw), "error.server"],
    [new ApiError("http", 418, raw), "error.generic"],
    [new Error(raw), "error.generic"],
  ])("words %s without its message", (error, key) => {
    const text = errorText(t, error, "error.generic");

    expect(text).toBe(t(key as "error.generic"));
    expect(text).not.toContain(raw);
    expect(text).not.toBe(key);
  });
});
