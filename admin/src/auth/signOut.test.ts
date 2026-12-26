import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { User, UserManager } from "oidc-client-ts";
import type { UserManagerSettings } from "oidc-client-ts";
import type { AppConfig } from "../config/env";
import { buildOidcConfig } from "./oidcConfig";
import { signOut } from "./signOut";

const config: AppConfig = {
  oidcIssuer: "https://auth.example/application/o/beekeepingit/",
  oidcClientId: "beekeepingit-admin",
  oidcRedirectUri: "http://localhost:5174",
  apiBaseUrl: "https://app.example",
  accountUrl: "",
  signOutViaPath: "",
  quotasSeamEnabled: false,
};

// The library's own manager, on the app's own settings, writes and clears the store. These tests
// therefore fail if oidc-client-ts ever changes where it keeps the signed-in user.
function userManager(): UserManager {
  return new UserManager({
    ...(buildOidcConfig(config) as UserManagerSettings),
    automaticSilentRenew: false,
  });
}

function signedInUser(idToken?: string): User {
  return new User({
    access_token: "access",
    id_token: idToken,
    token_type: "Bearer",
    profile: { sub: "u1", iss: config.oidcIssuer, aud: config.oidcClientId, exp: 0, iat: 0 },
  });
}

const auth = {
  signoutRedirect: vi.fn(() => Promise.resolve()),
  removeUser: vi.fn(() => Promise.resolve()),
};

beforeEach(() => {
  window.localStorage.clear();
});

afterEach(() => {
  window.localStorage.clear();
  vi.clearAllMocks();
});

describe("signOut (#831, NFR-SEC-1)", () => {
  it("ends the session at the identity provider while this browser is signed in", async () => {
    await userManager().storeUser(signedInUser("id-token"));

    await signOut(auth, config);

    expect(auth.signoutRedirect).toHaveBeenCalledOnce();
    expect(auth.removeUser).not.toHaveBeenCalled();
  });

  it("only clears local state when another tab already signed out", async () => {
    await userManager().storeUser(signedInUser("id-token"));
    await userManager().removeUser(); // what the first tab's sign-out does

    await signOut(auth, config);

    expect(auth.signoutRedirect).not.toHaveBeenCalled();
    expect(auth.removeUser).toHaveBeenCalledOnce();
  });

  it.each([
    ["a stored user without an id_token", signedInUser().toStorageString()],
    ["an unreadable store entry", "{not json"],
    ["a null store entry", "null"],
  ])("never sends a request the provider would reject for %s", async (_case, stored) => {
    window.localStorage.setItem(`oidc.user:${config.oidcIssuer}:${config.oidcClientId}`, stored);

    await signOut(auth, config);

    expect(auth.signoutRedirect).not.toHaveBeenCalled();
    expect(auth.removeUser).toHaveBeenCalledOnce();
  });
});

describe("signOut through the provider's cancel step (#958, NFR-SEC-1)", () => {
  const viaConfig: AppConfig = { ...config, signOutViaPath: "/flows/-/cancel/" };
  const navigate = vi.fn<(url: string) => void>();
  const endSession = "https://auth.example/application/o/beekeepingit/end-session/";

  function stubDiscovery(response: () => Promise<Response>) {
    vi.stubGlobal("fetch", vi.fn(response));
  }

  beforeEach(async () => {
    await userManager().storeUser(signedInUser("id-token"));
  });

  afterEach(() => {
    vi.unstubAllGlobals();
  });

  it("carries the whole end-session request, as a path on the provider's own host", async () => {
    stubDiscovery(() => Promise.resolve(Response.json({ end_session_endpoint: endSession })));

    await signOut(auth, viaConfig, navigate);

    expect(auth.removeUser).toHaveBeenCalledOnce();
    expect(auth.signoutRedirect).not.toHaveBeenCalled();
    expect(navigate).toHaveBeenCalledOnce();
    const url = new URL(navigate.mock.calls[0]![0]);
    expect(url.origin + url.pathname).toBe("https://auth.example/flows/-/cancel/");
    expect([...url.searchParams.keys()]).toEqual(["next"]);
    const next = url.searchParams.get("next")!;
    // The provider only follows a `next` that names no host.
    expect(next).toMatch(/^\/application\//);
    const request = new URL(next, url.origin);
    expect(request.origin + request.pathname).toBe(endSession);
    expect(request.searchParams.get("id_token_hint")).toBe("id-token");
    expect(request.searchParams.get("post_logout_redirect_uri")).toBe(config.oidcRedirectUri);
  });

  it("is signed out here, and lets the library report it, when the provider is unreachable", async () => {
    stubDiscovery(() => Promise.reject(new TypeError("Failed to fetch")));

    await signOut(auth, viaConfig, navigate);

    expect(auth.removeUser).toHaveBeenCalledOnce();
    expect(navigate).not.toHaveBeenCalled();
    expect(auth.signoutRedirect).toHaveBeenCalledExactlyOnceWith({ id_token_hint: "id-token" });
  });
});
