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
