import { execFileSync } from "node:child_process";
import { createSign, generateKeyPairSync } from "node:crypto";
import { mkdtempSync, readFileSync, rmSync } from "node:fs";
import { request as httpRequest, type IncomingMessage, type ServerResponse } from "node:http";
import { createServer } from "node:https";
import type { AddressInfo } from "node:net";
import { tmpdir } from "node:os";
import { join } from "node:path";

/**
 * Stands in for the cluster in front of the two REAL web images (#462): TLS and
 * host routing like the gateway, a stub identity provider, and just enough of
 * the `/v1` and sync APIs for both apps to sign in and render.
 *
 * Documents, scripts, workers and their headers come from the images untouched,
 * so the policy under test is the one that ships. Everything else is fake: this
 * says nothing about authentication or the services, only about what the browser
 * lets the apps do.
 */
export const APP_ORIGIN = "https://app.beekeepingit.local:8443";
export const ADMIN_ORIGIN = "https://admin.beekeepingit.local:8443";
export const AUTH_ORIGIN = "https://auth.beekeepingit.local:8443";

const ISSUER = `${AUTH_ORIGIN}/application/o/beekeepingit/`;
const NOW = "2026-01-01T00:00:00Z";

function stubPerson(userId: string, name: string, email: string, orgId: string, orgName: string) {
  return {
    profile: {
      id: userId,
      name,
      email,
      locale: "en",
      profile_complete: true,
      created_at: NOW,
      updated_at: NOW,
    },
    organization: {
      id: orgId,
      name: orgName,
      address: "",
      role: "admin",
      created_by: userId,
      created_at: NOW,
      updated_at: NOW,
    },
  };
}

/** Somebody who can sign in, with a profile and an organization of their own. */
export type StubPerson = ReturnType<typeof stubPerson>;

/** Who signs in unless a test says otherwise. */
export const FIRST_PERSON = stubPerson(
  "22222222-2222-4222-8222-222222222222",
  "Stub Beekeeper",
  "stub.beekeeper@beekeepingit.local",
  "11111111-1111-4111-8111-111111111111",
  "Stub Apiaries",
);
export const SECOND_PERSON = stubPerson(
  "44444444-4444-4444-8444-444444444444",
  "Second Beekeeper",
  "second.beekeeper@beekeepingit.local",
  "33333333-3333-4333-8333-333333333333",
  "Second Apiaries",
);

export interface SyncOp {
  op: string;
  entity_type: string;
  id: string;
  data?: { name?: string } | null;
}

export interface StubGateway {
  /** `METHOD origin/path` of every request the stubs (not the images) answered. */
  readonly hits: string[];
  /** `client_id grant_type` of every token request. */
  readonly grants: string[];
  /** The ops of every `POST /v1/sync/batch` answered 200. */
  readonly applied: SyncOp[][];
  /** The `sub` each batch in {@link applied} was sent as, in the same order. */
  readonly batchSubs: string[];
  /** The `sub` of every sync stream opened. */
  readonly streamSubs: string[];
  /** The ops of every batch answered 503, while {@link failBatches} is on. */
  readonly refused: SyncOp[][];
  failBatches(fail: boolean): void;
  /** Offline drops the open connections and every new request, in any worker. */
  setOnline(online: boolean): void;
  /** Whoever signs in at the provider from now on. Sessions already open are kept. */
  signInAs(person: StubPerson): void;
  /** Serves the field app from another web image, as a release does. */
  setPwaUpstream(upstream: string): void;
  close(): Promise<void>;
}

const { privateKey, publicKey } = generateKeyPairSync("rsa", { modulusLength: 2048 });

function jwt(claims: Record<string, unknown>): string {
  const encode = (value: unknown) => Buffer.from(JSON.stringify(value)).toString("base64url");
  const body = `${encode({ alg: "RS256", typ: "JWT", kid: "stub" })}.${encode(claims)}`;
  return `${body}.${createSign("RSA-SHA256").update(body).sign(privateKey, "base64url")}`;
}

function selfSignedCertificate(): { key: Buffer; cert: Buffer } {
  const dir = mkdtempSync(join(tmpdir(), "csp-stub-"));
  try {
    const key = join(dir, "key.pem");
    const cert = join(dir, "cert.pem");
    execFileSync(
      "openssl",
      ["req", "-x509", "-newkey", "rsa:2048", "-nodes", "-days", "1"].concat([
        "-subj",
        "/CN=beekeepingit.local",
        "-keyout",
        key,
        "-out",
        cert,
      ]),
      // Git Bash would otherwise rewrite "/CN=…" into a Windows path.
      { stdio: "ignore", env: { ...process.env, MSYS_NO_PATHCONV: "1" } },
    );
    return { key: readFileSync(key), cert: readFileSync(cert) };
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
}

/** The `sub` of the token a request carries, if it carries one. */
function callerSub(request: IncomingMessage): string | undefined {
  const payload = request.headers.authorization?.split(" ").pop()?.split(".")[1];
  if (!payload) return undefined;
  return (JSON.parse(Buffer.from(payload, "base64url").toString("utf8")) as { sub?: string }).sub;
}

async function readBody(request: IncomingMessage): Promise<string> {
  const chunks: Buffer[] = [];
  for await (const chunk of request) chunks.push(chunk as Buffer);
  return Buffer.concat(chunks).toString("utf8");
}

export async function startStubGateway(upstreams: {
  pwa: string;
  admin: string;
}): Promise<StubGateway> {
  const hits: string[] = [];
  const grants: string[] = [];
  // Authorization codes, so the answer carries the client, nonce and scope asked for.
  const codes = new Map<
    string,
    { clientId: string; nonce: string | null; scope: string; person: StubPerson }
  >();
  // Refresh tokens and whose they are. The field app's work once, as the provider's do (#916).
  const unused = new Map<string, StubPerson>();
  let minted = 0;
  let signingIn = FIRST_PERSON;
  const applied: SyncOp[][] = [];
  const batchSubs: string[] = [];
  const streamSubs: string[] = [];
  const refused: SyncOp[][] = [];
  let failing = false;
  let online = true;
  let pwa = upstreams.pwa;
  const mint = (person: StubPerson) => {
    const token = `stub-refresh-token-${++minted}`;
    unused.set(token, person);
    return token;
  };

  const proxy = (upstream: string, request: IncomingMessage, response: ServerResponse) => {
    const forwarded = httpRequest(
      new URL(request.url ?? "/", upstream),
      { method: request.method, headers: request.headers },
      (answer) => {
        response.writeHead(answer.statusCode ?? 502, answer.rawHeaders);
        answer.pipe(response);
      },
    );
    forwarded.on("error", (error) => {
      response.writeHead(502).end(`upstream ${upstream}: ${error.message}`);
    });
    request.pipe(forwarded);
  };

  const json = (response: ServerResponse, status: number, body: unknown) => {
    response.writeHead(status, { "content-type": "application/json", etag: '"stub"' });
    response.end(JSON.stringify(body));
  };

  const identityProvider = async (url: URL, request: IncomingMessage, response: ServerResponse) => {
    switch (url.pathname) {
      case "/application/o/beekeepingit/.well-known/openid-configuration":
        return json(response, 200, {
          issuer: ISSUER,
          authorization_endpoint: `${AUTH_ORIGIN}/authorize`,
          token_endpoint: `${AUTH_ORIGIN}/token`,
          jwks_uri: `${AUTH_ORIGIN}/jwks`,
          userinfo_endpoint: `${AUTH_ORIGIN}/userinfo`,
          revocation_endpoint: `${AUTH_ORIGIN}/revoke`,
          end_session_endpoint: `${AUTH_ORIGIN}/end-session`,
          // Without it the field app drops `offline_access` and gets no refresh token.
          scopes_supported: ["openid", "profile", "email", "offline_access"],
          response_types_supported: ["code"],
          subject_types_supported: ["public"],
          id_token_signing_alg_values_supported: ["RS256"],
          token_endpoint_auth_methods_supported: ["none"],
        });
      case "/authorize": {
        // No login form: whoever arrives is signed in.
        const code = `code-${codes.size + 1}`;
        codes.set(code, {
          clientId: url.searchParams.get("client_id") ?? "",
          nonce: url.searchParams.get("nonce"),
          scope: url.searchParams.get("scope") ?? "",
          person: signingIn,
        });
        const back = new URL(url.searchParams.get("redirect_uri") ?? APP_ORIGIN);
        back.searchParams.set("code", code);
        back.searchParams.set("state", url.searchParams.get("state") ?? "");
        return response.writeHead(302, { location: back.href }).end();
      }
      case "/token": {
        const form = new URLSearchParams(await readBody(request));
        const grant = codes.get(form.get("code") ?? "");
        const issued = Math.floor(Date.now() / 1000);
        const clientId = grant?.clientId ?? form.get("client_id") ?? "";
        grants.push(`${clientId} ${form.get("grant_type")}`);
        const rotating =
          clientId === "beekeepingit-pwa" && form.get("grant_type") === "refresh_token";
        const presented = form.get("refresh_token") ?? "";
        // A renewal is for whoever the refresh token was issued to.
        const person = grant?.person ?? unused.get(presented) ?? FIRST_PERSON;
        if (rotating && !unused.delete(presented)) {
          return json(response, 400, { error: "invalid_grant" });
        }
        const refreshToken =
          rotating || grant?.scope.split(" ").includes("offline_access") ? mint(person) : undefined;
        // Slow, so that two tabs refreshing together really do overlap.
        if (rotating) await new Promise((resolve) => setTimeout(resolve, 1_000));
        // Short for the admin app, which renews 60 s ahead, so a test sees it happen.
        const lifetime = clientId === "beekeepingit-admin" ? 65 : 3600;
        const claims = {
          iss: ISSUER,
          sub: person.profile.id,
          aud: clientId,
          iat: issued,
          exp: issued + lifetime,
          email: person.profile.email,
          email_verified: true,
          name: person.profile.name,
          ...(grant?.nonce ? { nonce: grant.nonce } : {}),
        };
        return json(response, 200, {
          access_token: jwt(claims),
          id_token: jwt(claims),
          // As the provider does: only for `offline_access`, and for the admin app
          // none on a renewal.
          ...(refreshToken ? { refresh_token: refreshToken } : {}),
          token_type: "Bearer",
          expires_in: lifetime,
        });
      }
      case "/revoke": {
        // For real, so that revoking the wrong token signs a test out.
        unused.delete(new URLSearchParams(await readBody(request)).get("token") ?? "");
        return json(response, 200, {});
      }
      // The field app signs out by way of this step (#958, `AppConfig.oidcSignOutViaPath`).
      case "/flows/-/cancel/": {
        const next = new URL(url.searchParams.get("next") ?? "/", AUTH_ORIGIN);
        return response.writeHead(302, { location: next.href }).end();
      }
      case "/end-session": {
        const back = url.searchParams.get("post_logout_redirect_uri") ?? APP_ORIGIN;
        return response.writeHead(302, { location: back }).end();
      }
      case "/jwks":
        return json(response, 200, {
          keys: [{ ...publicKey.export({ format: "jwk" }), kid: "stub", alg: "RS256", use: "sig" }],
        });
      default:
        return json(response, 404, { error: "not_found" });
    }
  };

  // As the sync service answers (contracts/openapi/sync.openapi.yaml).
  const syncBatch = async (request: IncomingMessage, response: ServerResponse) => {
    const { ops } = JSON.parse(await readBody(request)) as { ops: SyncOp[] };
    if (failing) {
      refused.push(ops);
      return json(response, 503, { title: "Service Unavailable", status: 503 });
    }
    applied.push(ops);
    batchSubs.push(callerSub(request) ?? "");
    return json(response, 200, {
      results: ops.map(({ id, op }) => ({ id, op, result: "applied" })),
    });
  };

  const api = (url: URL, request: IncomingMessage, response: ServerResponse) => {
    if (url.pathname === "/v1/sync/batch") return void syncBatch(request, response);
    // Asked for after every upload. Without it the client retries for ever and
    // sends whatever is queued, from any tab.
    if (url.pathname === "/sync-stream/write-checkpoint2.json") {
      return json(response, 200, { data: { write_checkpoint: "1" } });
    }
    // Each caller is answered as the person their token names.
    const sub = callerSub(request);
    const { profile, organization } =
      sub === SECOND_PERSON.profile.id ? SECOND_PERSON : FIRST_PERSON;
    if (url.pathname === "/v1/profile") return json(response, 200, profile);
    if (url.pathname === "/v1/organizations/me") return json(response, 200, organization);
    if (url.pathname === "/v1/sync/token") {
      const issued = Math.floor(Date.now() / 1000);
      return json(response, 200, {
        token: jwt({
          sub: profile.id,
          organization_id: organization.id,
          aud: "powersync",
          iat: issued,
          exp: issued + 3600,
        }),
      });
    }
    if (url.pathname === "/sync-stream/sync/stream") {
      streamSubs.push(sub ?? "");
      // Held open like a real stream with nothing new to say.
      response.writeHead(200, { "content-type": "application/x-ndjson" });
      return response.write(`${JSON.stringify({ token_expires_in: 3600 })}\n`);
    }
    if (url.pathname.startsWith("/sync-stream/")) return json(response, 200, {});
    if (url.pathname === `/v1/organizations/${organization.id}/members`) {
      const { id, email, name } = profile;
      return json(response, 200, {
        data: [{ user_id: id, email, name, role: "admin" }],
        page: { next_cursor: null, has_more: false },
      });
    }
    return json(response, 200, { data: [], page: { next_cursor: null, has_more: false } });
  };

  const server = createServer(selfSignedCertificate(), (request, response) => {
    if (!online) return void request.socket.destroy();
    const origin = `https://${request.headers.host ?? ""}`;
    const url = new URL(request.url ?? "/", origin);
    const stubbed =
      origin === AUTH_ORIGIN ||
      (origin === APP_ORIGIN && /^\/(v1|sync-stream)\//.test(url.pathname));

    if (!stubbed) {
      return proxy(origin === ADMIN_ORIGIN ? upstreams.admin : pwa, request, response);
    }

    hits.push(`${request.method} ${origin}${url.pathname}`);
    // The admin app calls both stubs cross-origin and the PWA calls the IdP so.
    response.setHeader("access-control-allow-origin", request.headers.origin ?? "*");
    response.setHeader("access-control-allow-headers", "authorization, content-type, if-match");
    response.setHeader("access-control-allow-methods", "GET, POST, PATCH, DELETE");
    response.setHeader("access-control-expose-headers", "etag");
    if (request.method === "OPTIONS") return response.writeHead(204).end();
    if (origin === AUTH_ORIGIN) return void identityProvider(url, request, response);
    return api(url, request, response);
  });

  await new Promise<void>((resolve, reject) => {
    server.once("error", reject);
    server.listen(Number(new URL(APP_ORIGIN).port), "127.0.0.1", resolve);
  });
  console.log(`[csp] stub gateway on ${(server.address() as AddressInfo).port}`);

  return {
    hits,
    grants,
    applied,
    batchSubs,
    streamSubs,
    refused,
    failBatches: (fail) => {
      failing = fail;
    },
    setOnline: (next) => {
      online = next;
      if (!next) server.closeAllConnections();
    },
    signInAs: (person) => {
      signingIn = person;
    },
    setPwaUpstream: (upstream) => {
      pwa = upstream;
    },
    close: () =>
      new Promise((resolve) => {
        server.close(() => resolve());
        server.closeAllConnections();
      }),
  };
}
