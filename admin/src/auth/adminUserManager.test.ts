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

const tokenEndpoint = "https://auth.example/application/o/token/";
const revocationEndpoint = "https://auth.example/application/o/revoke/";

type Answer = () => Promise<Response>;
const renewed: Answer = () =>
  Promise.resolve(
    Response.json({ access_token: "access-2", token_type: "Bearer", expires_in: 900 }),
  );
const refused =
  (error: string, status = 400): Answer =>
  () =>
    Promise.resolve(Response.json({ error }, { status }));
const invalidGrant = refused("invalid_grant");
const networkFailure: Answer = () => Promise.reject(new TypeError("Failed to fetch"));
const revoked: Answer = () => Promise.resolve(new Response(null, { status: 200 }));

/** Every form posted to the provider, with the address it went to. */
let posted: { url: string; form: URLSearchParams }[] = [];

/** Stand in for the provider: discovery, then one answer per request, the last one repeated. */
function provider(token: Answer[] = [renewed], revocation: Answer = revoked) {
  let asked = 0;
  vi.stubGlobal(
    "fetch",
    vi.fn((url: string, init?: RequestInit) => {
      if (init?.method !== "POST") {
        return Promise.resolve(
          Response.json({
            issuer: config.oidcIssuer,
            authorization_endpoint: "https://auth.example/application/o/authorize/",
            end_session_endpoint: endSession,
            token_endpoint: tokenEndpoint,
            revocation_endpoint: revocationEndpoint,
          }),
        );
      }
      posted.push({ url, form: new URLSearchParams(init.body as URLSearchParams) });
      if (url === revocationEndpoint) return revocation();
      return token[Math.min(asked++, token.length - 1)]!();
    }),
  );
}

function session(
  overrides: { accessToken?: string; refreshToken?: string; expiresIn?: number } = {},
): User {
  return new User({
    access_token: overrides.accessToken ?? "access",
    id_token: "id-token",
    refresh_token: "refreshToken" in overrides ? overrides.refreshToken : "refresh-1",
    token_type: "Bearer",
    scope: "openid profile email offline_access",
    expires_at: Math.floor(Date.now() / 1000) + (overrides.expiresIn ?? 900),
    profile: { sub: "u1", iss: config.oidcIssuer, aud: config.oidcClientId, exp: 0, iat: 0 },
  });
}

function manager(automaticSilentRenew = false): AdminUserManager {
  return new AdminUserManager({ ...buildOidcConfig(config), automaticSilentRenew }, "", {
    prepare: () => Promise.resolve({ navigate, close: vi.fn() }),
    callback: () => Promise.resolve(),
  });
}

const storeKey = `oidc.user:${config.oidcIssuer}:${config.oidcClientId}`;
const storedUser = () => window.localStorage.getItem(storeKey);
/** What another tab does to the session this one shares with it. */
const otherTabStores = (user: User) =>
  window.localStorage.setItem(storeKey, user.toStorageString());
const otherTabSignsOut = () => window.localStorage.removeItem(storeKey);

describe("AdminUserManager renewal (#891, NFR-SEC-1)", () => {
  beforeEach(() => {
    posted = [];
    vi.useFakeTimers();
  });
  afterEach(() => {
    vi.useRealTimers();
  });

  async function renew(users: AdminUserManager) {
    const result = users.signinSilent();
    // Observed now, so a rejection during the timer advance is not reported as unhandled.
    result.catch(() => {});
    await vi.advanceTimersByTimeAsync(30_000);
    return result;
  }

  it("uses the refresh token, and keeps it when the answer carries none", async () => {
    provider();
    const users = manager();
    await users.storeUser(session());

    const user = await renew(users);

    expect(posted).toHaveLength(1);
    expect(posted[0]!.url).toBe(tokenEndpoint);
    expect(posted[0]!.form.get("grant_type")).toBe("refresh_token");
    expect(posted[0]!.form.get("refresh_token")).toBe("refresh-1");
    expect(user?.access_token).toBe("access-2");
    expect((await users.getUser())?.refresh_token).toBe("refresh-1");
  });

  it("signs out rather than trying an iframe when there is no refresh token", async () => {
    provider();
    const users = manager();
    await users.storeUser(session({ refreshToken: undefined }));

    await expect(renew(users)).resolves.toBeNull();

    expect(storedUser()).toBeNull();
    expect(posted).toHaveLength(0);
    expect(document.querySelector("iframe")).toBeNull();
  });

  it("signs out without an error once the provider refuses the refresh token", async () => {
    provider([invalidGrant]);
    const users = manager();
    await users.storeUser(session());

    await expect(renew(users)).resolves.toBeNull();

    expect(storedUser()).toBeNull();
    expect(posted).toHaveLength(1);
  });

  it("retries a network failure", async () => {
    provider([networkFailure, renewed]);
    const users = manager();
    await users.storeUser(session());

    await expect(renew(users)).resolves.toMatchObject({ access_token: "access-2" });

    expect(posted).toHaveLength(2);
  });

  it("keeps retrying while the access token lasts, and only then gives up", async () => {
    provider([networkFailure]);
    const users = manager();
    await users.storeUser(session({ expiresIn: 60 }));
    let failed: unknown;

    users.signinSilent().catch((error: unknown) => (failed = error));
    await vi.advanceTimersByTimeAsync(55_000);
    expect(failed).toBeUndefined();
    await vi.advanceTimersByTimeAsync(10_000);
    const attempts = posted.length;
    await vi.advanceTimersByTimeAsync(60_000);

    expect(failed).toEqual(new TypeError("Failed to fetch"));
    expect(attempts).toBeGreaterThan(10);
    expect(posted).toHaveLength(attempts);
    expect(storedUser()).toContain("refresh-1");
  });

  it("still makes two retries when the access token has already expired", async () => {
    provider([networkFailure]);
    const users = manager();
    await users.storeUser(session({ expiresIn: -60 }));

    await expect(renew(users)).rejects.toThrow("Failed to fetch");

    expect(posted).toHaveLength(3);
  });

  it("retries when the provider says the fault is its own", async () => {
    provider([refused("temporarily_unavailable", 503), renewed]);
    const users = manager();
    await users.storeUser(session());

    await expect(renew(users)).resolves.toMatchObject({ access_token: "access-2" });
  });

  it("ends at once on any other refusal", async () => {
    provider([refused("invalid_client", 401)]);
    const users = manager();
    await users.storeUser(session());

    await expect(renew(users)).resolves.toBeNull();

    expect(posted).toHaveLength(1);
    expect(storedUser()).toBeNull();
  });

  it.each([
    ["while the request was out", renewed],
    ["between retries", networkFailure],
  ])("adopts what another tab renewed %s", async (_when, answer) => {
    provider([
      () => {
        // Not rotated, so only the access token shows that the other tab got there first.
        otherTabStores(session({ accessToken: "access-3" }));
        return answer();
      },
    ]);
    const users = manager();
    await users.storeUser(session());

    await expect(renew(users)).resolves.toMatchObject({ access_token: "access-3" });

    expect(posted).toHaveLength(1);
    expect(storedUser()).toContain("access-3");
  });

  it("does not bring back a session another tab ended while the request was out", async () => {
    provider([
      () => {
        otherTabSignsOut();
        return renewed();
      },
    ]);
    const users = manager();
    await users.storeUser(session());

    await expect(renew(users)).resolves.toBeNull();

    expect(storedUser()).toBeNull();
  });

  it("stops retrying once another tab has signed out", async () => {
    provider([
      () => {
        setTimeout(otherTabSignsOut, 1_000);
        return networkFailure();
      },
    ]);
    const users = manager();
    await users.storeUser(session());

    await expect(renew(users)).resolves.toBeNull();

    expect(posted).toHaveLength(1);
  });

  it("leaves alone a session another tab replaced before the refusal arrived", async () => {
    provider([
      () => {
        otherTabStores(session({ refreshToken: "refresh-2" }));
        return invalidGrant();
      },
    ]);
    const users = manager();
    await users.storeUser(session());

    await expect(renew(users)).resolves.toMatchObject({ refresh_token: "refresh-2" });

    expect(storedUser()).toContain("refresh-2");
  });
});

describe("AdminUserManager on a return after the access token expired (#891)", () => {
  beforeEach(() => {
    posted = [];
  });

  it("renews once, however many ask for the user at the same time", async () => {
    await manager().storeUser(session({ expiresIn: -60 }));
    provider();

    // The library asks for the user from inside its constructor, and so does the app.
    const users = manager(true);
    const [first, second] = await Promise.all([users.getUser(), users.getUser()]);
    users.stopSilentRenew();

    expect(first?.access_token).toBe("access-2");
    expect(second?.access_token).toBe("access-2");
    expect(posted).toHaveLength(1);
  });

  it("answers with the expired user, not an error, when the renewal fails", async () => {
    vi.useFakeTimers();
    provider([networkFailure]);
    const users = manager();
    await users.storeUser(session({ expiresIn: -60 }));

    const result = users.getUser();
    await vi.advanceTimersByTimeAsync(30_000);
    vi.useRealTimers();

    await expect(result).resolves.toMatchObject({ expired: true });
  });
});

describe("AdminUserManager revokes the refresh token at sign-out (#891, NFR-SEC-1)", () => {
  beforeEach(() => {
    posted = [];
    vi.useFakeTimers();
  });
  afterEach(() => {
    vi.useRealTimers();
  });

  async function signOutOf(users: AdminUserManager) {
    const done = users.signoutRedirect();
    await vi.advanceTimersByTimeAsync(30_000);
    await done;
  }

  it("before leaving for the provider", async () => {
    provider();
    const users = manager();
    await users.storeUser(session());
    navigate.mockImplementationOnce((params) => {
      expect(posted).toHaveLength(1);
      return Promise.resolve({ url: params.url });
    });

    await signOutOf(users);

    expect(posted[0]!.url).toBe(revocationEndpoint);
    expect(posted[0]!.form.get("token")).toBe("refresh-1");
    expect(posted[0]!.form.get("token_type_hint")).toBe("refresh_token");
    expect(posted[0]!.form.get("client_id")).toBe(config.oidcClientId);
    expect(navigate).toHaveBeenCalledOnce();
    expect(storedUser()).toBeNull();
  });

  it.each([
    ["rejects", networkFailure],
    ["never answers", () => new Promise<Response>(() => {})],
  ])("and still signs out when the revocation %s", async (_case, revocation) => {
    provider([renewed], revocation);
    const users = manager();
    await users.storeUser(session());

    await signOutOf(users);

    expect(navigate).toHaveBeenCalledOnce();
    expectEndSessionRequest(new URL(navigate.mock.calls[0]![0].url));
    expect(storedUser()).toBeNull();
  });

  // A tab closed in the meantime must leave nothing for the next person at this browser.
  it("having already forgotten the user, not after the answer", async () => {
    provider([renewed], () => new Promise<Response>(() => {}));
    const users = manager();
    await users.storeUser(session());

    const done = users.signoutRedirect();
    await vi.advanceTimersByTimeAsync(0);

    expect(posted).toHaveLength(1);
    expect(storedUser()).toBeNull();
    await vi.advanceTimersByTimeAsync(30_000);
    await done;
    expectEndSessionRequest(new URL(navigate.mock.calls[0]![0].url));
  });

  it("without writing the user back when the answer arrives late", async () => {
    provider(
      [renewed],
      () => new Promise((resolve) => setTimeout(() => resolve(new Response()), 8_000)),
    );
    const users = manager();
    await users.storeUser(session());

    await signOutOf(users);

    expect(storedUser()).toBeNull();
  });

  it("and posts nothing when there is none", async () => {
    provider();
    const users = manager();
    await users.storeUser(session({ refreshToken: undefined }));

    await signOutOf(users);

    expect(posted).toHaveLength(0);
    expect(navigate).toHaveBeenCalledOnce();
  });
});

describe("AdminUserManager sign-in over an earlier session (#891, NFR-SEC-1)", () => {
  beforeEach(() => {
    posted = [];
    window.sessionStorage.clear();
  });

  // Only its payload is read: the library checks no signature on the code flow.
  const part = (value: object) => btoa(JSON.stringify(value)).replace(/=+$/, "");
  const idToken = `${part({ alg: "RS256" })}.${part({ sub: "u1" })}.signature`;
  const signedIn: Answer = () =>
    Promise.resolve(
      Response.json({
        access_token: "access-new",
        refresh_token: "refresh-new",
        id_token: idToken,
        token_type: "Bearer",
        scope: "openid profile email offline_access",
        expires_in: 900,
      }),
    );

  async function signIn(users: AdminUserManager) {
    await users.signinRedirect();
    const state = new URL(navigate.mock.calls.at(-1)![0].url).searchParams.get("state")!;
    return users.signinRedirectCallback(`${config.oidcRedirectUri}/?code=c&state=${state}`);
  }
  const revocations = () => posted.filter((request) => request.url === revocationEndpoint);

  it.each([
    ["answers", revoked],
    ["rejects", networkFailure],
    ["never answers", () => new Promise<Response>(() => {})],
  ])("revokes the token it replaces, and signs in when that %s", async (_case, revocation) => {
    provider([signedIn], revocation);
    const users = manager();
    await users.storeUser(session({ expiresIn: -60 }));

    await expect(signIn(users)).resolves.toMatchObject({ refresh_token: "refresh-new" });

    await vi.waitFor(() => expect(revocations()).toHaveLength(1));
    expect(revocations()[0]!.form.get("token")).toBe("refresh-1");
    expect(storedUser()).toContain("refresh-new");
  });

  it("revokes nothing when there was no session", async () => {
    provider([signedIn]);

    await signIn(manager());

    expect(revocations()).toHaveLength(0);
  });
});
