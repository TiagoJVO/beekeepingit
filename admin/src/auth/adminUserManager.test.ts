import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { User } from "oidc-client-ts";
import type { NavigateParams, NavigateResponse } from "oidc-client-ts";
import type { AppConfig } from "../config/env";
import { AdminUserManager } from "./adminUserManager";
import { buildOidcConfig } from "./oidcConfig";

const config: AppConfig = {
  oidcIssuer: "https://auth.example/application/o/beekeepingit/",
  oidcClientId: "beekeepingit-admin",
  oidcRedirectUri: "http://localhost:5174",
  apiBaseUrl: "https://app.example",
  accountUrl: "",
  signOutViaPath: "/flows/-/cancel/",
  quotasSeamEnabled: false,
};
const endSession = "https://auth.example/application/o/beekeepingit/end-session/";

const navigate = vi.fn((params: NavigateParams): Promise<NavigateResponse> => {
  return Promise.resolve({ url: params.url });
});

async function signedInManager(signOutViaPath: string): Promise<AdminUserManager> {
  const manager = new AdminUserManager(
    { ...buildOidcConfig(config), automaticSilentRenew: false },
    signOutViaPath,
    {
      prepare: () => Promise.resolve({ navigate, close: vi.fn() }),
      callback: () => Promise.resolve(),
    },
  );
  await manager.storeUser(
    new User({
      access_token: "access",
      id_token: "id-token",
      token_type: "Bearer",
      profile: { sub: "u1", iss: config.oidcIssuer, aud: config.oidcClientId, exp: 0, iat: 0 },
    }),
  );
  return manager;
}

function expectEndSessionRequest(url: URL) {
  expect(url.origin + url.pathname).toBe(endSession);
  expect(url.searchParams.get("id_token_hint")).toBe("id-token");
  expect(url.searchParams.get("post_logout_redirect_uri")).toBe(config.oidcRedirectUri);
}

beforeEach(() => {
  window.localStorage.clear();
  vi.stubGlobal(
    "fetch",
    vi.fn(() => Promise.resolve(Response.json({ end_session_endpoint: endSession }))),
  );
});

afterEach(() => {
  window.localStorage.clear();
  vi.unstubAllGlobals();
  vi.clearAllMocks();
});

describe("AdminUserManager sign-out (#958, NFR-SEC-1)", () => {
  it("carries the whole end-session request through the provider's cancel step", async () => {
    const manager = await signedInManager(config.signOutViaPath);

    await manager.signoutRedirect();

    expect(navigate).toHaveBeenCalledOnce();
    const url = new URL(navigate.mock.calls[0]![0].url);
    expect(url.origin + url.pathname).toBe("https://auth.example/flows/-/cancel/");
    expect([...url.searchParams.keys()]).toEqual(["next"]);
    const next = url.searchParams.get("next")!;
    // The provider only follows a `next` that names no host.
    expect(next).toMatch(/^\/application\//);
    expectEndSessionRequest(new URL(next, url.origin));
    expect(await manager.getUser()).toBeNull();
  });

  it("goes straight to the discovered endpoint when no such step is configured", async () => {
    const manager = await signedInManager("");

    await manager.signoutRedirect();

    expect(navigate).toHaveBeenCalledOnce();
    expectEndSessionRequest(new URL(navigate.mock.calls[0]![0].url));
  });
});
