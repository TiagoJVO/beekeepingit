import {
  APIRequestContext,
  Browser,
  BrowserContext,
  expect,
  Locator,
  Page,
} from "@playwright/test";
import { createHmac } from "node:crypto";

/**
 * Shared e2e plumbing, extracted from slice.spec.ts (#361) so the
 * verification-flow spec can reuse the same Flutter-semantics bootstrap and
 * provider-agnostic IdP form driving without duplicating it. The
 * Mailpit/invitation/token helpers moved here from verification.spec.ts when
 * the registration spec (#366) grew the same needs, and `gotoSameOriginDocument`
 * plus the content-type expectations moved here from cache-headers.spec.ts when
 * the compression spec (#670) grew those. Behavior is unchanged — see each
 * function's original rationale below.
 */

// Shared env — the same defaults the specs used before extraction. An empty
// API_URL makes the in-page fetches relative (same-origin through the
// gateway), which is the intended default; MAILPIT_URL doubles as the
// verification/registration specs' opt-in switch (helm-e2e.yml port-forwards
// the sink and sets it).
export const MAILPIT_URL = process.env.E2E_MAILPIT_URL ?? "";
export const API_URL = process.env.E2E_API_URL ?? "";
// The React admin app's own origin (its own OIDC client `beekeepingit-admin`,
// #456/#460). Doubles as the admin-token claim-shape spec's opt-in switch:
// helm-e2e.yml sets it to the deployed admin host; absent → the spec self-skips
// (e.g. a local PWA-only run). Distinct from the PWA app origin above.
export const ADMIN_ORIGIN = process.env.E2E_ADMIN_ORIGIN ?? "";

export async function enableSemantics(page: Page) {
  // Flutter builds its semantics DOM (what Playwright selects against) only
  // after its "Enable accessibility" placeholder is activated. A direct DOM
  // click fires the handler regardless of the element's (1x1, offscreen)
  // geometry. Reappears after each full page load (e.g. the OIDC redirect).
  //
  // Wait for Flutter to actually bootstrap first: over HTTPS (cross-origin
  // isolated), the PowerSync/SQLite worker startup pushes first paint out, so
  // clicking the placeholder immediately after goto() lands before it exists
  // and no tree is built. Wait for the glass pane, click, then poll until the
  // semantic tree materializes — no fixed sleeps.
  await page.waitForSelector("flt-glass-pane, flutter-view", { timeout: 30_000 }).catch(() => {});
  await page
    .evaluate(() => {
      const el =
        (document.querySelector("flt-semantics-placeholder") as HTMLElement | null) ??
        (document.querySelector('[aria-label="Enable accessibility"]') as HTMLElement | null);
      // On a phone Flutter takes only a click at the very middle of it, as a screen reader makes.
      const box = el?.getBoundingClientRect();
      if (!el || !box) return;
      const middle = { clientX: box.left + box.width / 2, clientY: box.top + box.height / 2 };
      el.dispatchEvent(new MouseEvent("click", { bubbles: true, cancelable: true, ...middle }));
    })
    .catch(() => {});
  await page
    .waitForFunction(() => document.querySelectorAll("flt-semantics").length > 1, null, {
      timeout: 15_000,
    })
    .catch(() => {});
}

/**
 * The shell's Apiaries destination. `material_ui` exposes the destinations of
 * both the NavigationBar and the NavigationRail as role="tab", with the label
 * as the accessible name (#909).
 */
export const apiariesTab = (page: Page) => page.getByRole("tab", { name: "Apiaries", exact: true });

/**
 * Brings a control inside a Flutter scroll view into the viewport, by driving
 * the scrollable with the **wheel** the way a user does.
 *
 * **Never click a Flutter control without this unless you know it is above the
 * fold.** A Flutter-web semantics click does NOT scroll the Flutter scrollable
 * to reach an off-screen target: the DOM node Playwright clicks is an
 * absolutely-positioned *mirror* of the widget, so Playwright judges it
 * actionable, clicks it, and Flutter ignores it because the real widget is
 * below the fold. `scrollIntoViewIfNeeded` does not help — it moves the page,
 * not the Flutter scrollable.
 *
 * **The symptom is a silent no-op.** No timeout, no error, no failed
 * assertion at the click: the step simply does nothing, and whatever the click
 * was supposed to cause never happens. Every failure it produces surfaces far
 * away from its cause. #836 is the worked example — four of five sign-out
 * attempts in one CI run never reached `AuthController.logout()` at all
 * (proved with in-app instrumentation), and the resulting 60s `waitForURL`
 * timeout was read for weeks as a wedged browser main thread, a stalled
 * PowerSync wipe, and a Riverpod teardown race in turn. It was none of those.
 * The app had simply never been asked to sign out.
 *
 * Extracted from slice.spec.ts's `scrollFormTo` (added for #629, when taller
 * form rows pushed "Use current location" off the bottom) when the Account
 * screen's own Sign out — the last child of its `SingleChildScrollView` — hit
 * the identical wall.
 *
 * @param wheelAt where to point the wheel. Defaults to the viewport centre.
 *   Pass an explicit point when the centre sits over a widget with its own
 *   gesture handling that would swallow the wheel (`flutter_map`'s picker is
 *   why this parameter exists).
 */
export async function scrollFlutterViewTo(
  page: Page,
  target: Locator,
  wheelAt?: { x: number; y: number },
): Promise<void> {
  const viewport = page.viewportSize();
  if (!viewport) return;
  const point = wheelAt ?? { x: viewport.width / 2, y: viewport.height / 2 };
  for (let attempt = 0; attempt < 10; attempt++) {
    // `boundingBox()` AUTO-WAITS for the element. Left unbounded it inherits
    // the whole test timeout, so a target that is not yet attached hangs here
    // rather than falling through to a scroll — which is exactly how the first
    // version of this helper failed. Bound it: a null box is a normal answer
    // meaning "not measurable yet, scroll and retry".
    const box = await target.boundingBox({ timeout: 500 }).catch(() => null);
    if (box && box.y >= 0 && box.y + box.height <= viewport.height) return;
    await page.mouse.move(point.x, point.y);
    await page.mouse.wheel(0, box && box.y < 0 ? -240 : 240);
    await page.waitForTimeout(150);
  }
}

// Navigate to the app root, tolerating a cold stack. On a freshly-booted k3d
// cluster the gateway/PWA route can transiently answer 502/503/504 (Traefik has
// marked the pod ready, but the route's endpoints/first-request path isn't warm
// yet) — a plain goto() then lands on a static "Bad Gateway" error page that
// never becomes the Flutter app, and every later selector hangs the whole test.
// So: reload until the app actually boots (its glass pane appears), not just
// until goto() resolves. Bounded retries with a short pause.
export async function gotoAppRoot(page: Page) {
  const deadline = Date.now() + 120_000;
  let lastStatus: number | null = null;
  for (;;) {
    const resp = await page.goto("/", { waitUntil: "domcontentloaded" }).catch(() => null);
    lastStatus = resp?.status() ?? lastStatus;
    // A 5xx is the gateway's own error page (no Flutter host element will ever
    // appear) — retry immediately without burning the glass-pane wait on it.
    const serverError = resp != null && resp.status() >= 500;
    if (!serverError) {
      // The app booted if Flutter's host element is present. Give the SPA a
      // beat to attach it after a real 2xx.
      const booted = await page
        .waitForSelector("flt-glass-pane, flutter-view", { timeout: 20_000 })
        .then(() => true)
        .catch(() => false);
      if (booted) return;
    }
    if (Date.now() > deadline) {
      throw new Error(
        `app root never booted (last HTTP status ${lastStatus ?? "unknown"}) — gateway/PWA not ready`,
      );
    }
    await page.waitForTimeout(3_000);
  }
}

// A same-origin document to fetch from, and NOTHING more. Extracted from
// cache-headers.spec.ts (#621) when the compression spec (#670) grew the same
// need — both measure what the nginx container put on the wire, and neither
// needs Flutter to boot.
//
// Deliberately NOT `gotoAppRoot`: waiting up to 120s for the glass pane would
// make any unrelated app-boot regression (PowerSync's worker, CanvasKit,
// cross-origin isolation) report as a *header* failure and send the reader to
// the wrong file.
//
// The 5xx tolerance is kept, and is not optional: on a freshly-booted k3d
// cluster the gateway really does answer Traefik's own 502 page for a short
// window, and we must not measure THAT origin's headers.
//
// `origin` is for a spec that measures a second app (the admin bundle); without
// it the document is the PWA's, resolved against `baseURL`.
//
// Returns the document's own response, so a caller that needs a header off the
// PWA container itself (map-tiles-csp.spec.ts reads the CSP it must enforce)
// does not have to re-navigate to get one. Existing callers ignore it.
export async function gotoSameOriginDocument(page: Page, origin = "") {
  const deadline = Date.now() + 60_000;
  let lastStatus: number | null = null;
  for (;;) {
    const resp = await page.goto(`${origin}/`, { waitUntil: "domcontentloaded" }).catch(() => null);
    lastStatus = resp?.status() ?? lastStatus;
    if (resp != null && resp.status() < 500) return resp;
    if (Date.now() > deadline) {
      throw new Error(
        `the app origin never answered below 5xx (last HTTP status ${
          lastStatus ?? "unknown"
        }) — the gateway route is not ready, so no header here would be the app container's`,
      );
    }
    await page.waitForTimeout(3_000);
  }
}

// ── What a served path's `Content-Type` must look like ────────────────────
//
// Shared by cache-headers.spec.ts (#621) and compression.spec.ts (#670), which
// both need it for the same reason: a bare `200` proves nothing against this
// server. nginx's SPA fallback (`try_files $uri $uri/ /index.html`) answers ANY
// miss with 200 + index.html, so a renamed, relocated or never-emitted asset
// would leave a header assertion green while covering nothing. Pinning the
// content-type costs no extra request and makes that collapse loud.
//
// `not-contains` is for the responses whose exact type is deliberately not
// pinned — there the claim is only "this did not collapse to the fallback
// document".
export type ContentTypeExpectation =
  { kind: "contains"; value: string } | { kind: "not-contains"; value: string };

export const contains = (value: string): ContentTypeExpectation => ({ kind: "contains", value });

export const notContains = (value: string): ContentTypeExpectation => ({
  kind: "not-contains",
  value,
});

// Asserts `actual` against `expectation`, with the diagnosis both specs want.
export function expectContentType(
  path: string,
  expectation: ContentTypeExpectation,
  actual: string | null,
) {
  const seen = actual ?? "no Content-Type at all";
  const normalized = (actual ?? "").toLowerCase();
  if (expectation.kind === "contains") {
    expect(
      normalized,
      `${path} must be served as "${expectation.value}" (got ${seen}) — either the bundle no ` +
        `longer emits this path, in which case try_files answered 200 with index.html and ` +
        `everything asserted about it is vacuous, or its type changed`,
    ).toContain(expectation.value);
  } else {
    expect(
      normalized,
      `${path} must NOT be served as "${expectation.value}" (got ${seen}) — that is nginx's ` +
        `try_files fallback answering with index.html, i.e. the bundle no longer emits this ` +
        `path and the assertions about it cover nothing`,
    ).not.toContain(expectation.value);
  }
}

// Provider-agnostic IdP login form driving. The app only redirects to the
// discovered OIDC provider, so tests must not depend on any one provider's page
// markup (fixed element ids like `#username`/`#kc-login`, etc.). Locate fields
// by their accessible label/role — Playwright pierces shadow DOM (Authentik
// renders its login as lit web components) — and tolerate a two-step
// (identify → password) flow: submit after the identifier if the password
// field isn't shown yet.
export const submitButton = (page: Page) =>
  page.getByRole("button", { name: /log ?in|sign in|continue|next/i });

export async function fillIfPresent(
  locator: ReturnType<Page["getByLabel"]>,
  value: string,
  timeout = 30_000,
): Promise<boolean> {
  try {
    await locator.first().waitFor({ state: "visible", timeout });
  } catch {
    return false;
  }
  await locator.first().fill(value);
  return true;
}

/**
 * Starts a login from the app and submits the given credentials on the IdP's
 * form — deliberately WITHOUT asserting where the flow lands afterwards: the
 * walking-skeleton login expects to arrive back on the Home tab (/home,
 * D-35/#658), while the verification spec (#361) expects an unverified user to
 * be HELD at the IdP's email stage instead. Each caller asserts its own outcome.
 */
export async function submitIdpCredentials(page: Page, user: string, pass: string) {
  await gotoAppRoot(page);
  await enableSemantics(page);
  // Wait for the app's own Sign in button to be present AND enabled before
  // clicking — on a cold stack the login screen can paint a beat after the
  // glass pane appears. Explicit wait (not just the default click auto-wait)
  // with a generous timeout so a slow first render doesn't burn the whole
  // test budget on a hung click.
  const appSignIn = page.getByRole("button", { name: /sign in/i });
  await appSignIn.waitFor({ state: "visible", timeout: 60_000 });
  await appSignIn.click();

  await submitAuthentikForm(page, user, pass);
}

/**
 * Drives the IdP's login form once the app has already redirected to it —
 * extracted from submitIdpCredentials (#460) so the admin-token spec can reuse
 * the SAME proven Authentik form driving without the PWA-specific
 * glass-pane/Flutter bootstrap. Behavior is unchanged: locate fields by
 * accessible label/role (Playwright pierces the lit web components' shadow DOM),
 * tolerating a two-step (identify → password) flow. The caller is responsible
 * for getting the page onto the IdP first (clicking its own app's Sign in).
 */
export async function submitAuthentikForm(page: Page, user: string, pass: string) {
  // The app redirects to Authentik; its login form (lit web components) also
  // needs a beat to render on a cold stack. Wait for the identifier field to
  // be visible before interacting, so we don't click through a half-rendered
  // page. fillIfPresent already tolerates absence, but this makes the wait
  // explicit and generous for the OIDC redirect + Authentik first paint.
  // ── Step 1: identifier (username/email) ───────────────────────────────
  await fillIfPresent(page.getByLabel(/username|email/i), user);

  // Two-step providers (e.g. Authentik) show the password only after the
  // identifier is submitted; a single-step page already has it, so only click
  // through if the password field isn't visible yet.
  const password = page.getByLabel(/password/i);
  if (
    !(await password
      .first()
      .isVisible()
      .catch(() => false))
  ) {
    await submitButton(page).first().click();
  }

  // ── Step 2: password ──────────────────────────────────────────────────
  await fillIfPresent(password, pass);
  await submitButton(page).first().click();
}

/**
 * Decodes the JWT persisted by the app after a completed login and returns its
 * payload. The app stores the OIDC `id_token` in localStorage under
 * `bk.id_token` (auth_controller.dart, #390) — with
 * `include_claims_in_id_token: true` on the provider it carries the same
 * email/email_verified claims as the access token, so e2e can assert the
 * REAL emitted claim values (#361) without intercepting network traffic.
 * Polls until the token appears: the OIDC callback exchange writes it a beat
 * after the app origin loads.
 */
export async function readIdTokenClaims(page: Page): Promise<Record<string, unknown>> {
  await page.waitForFunction(() => window.localStorage.getItem("bk.id_token") !== null, null, {
    timeout: 60_000,
  });
  const idToken = await page.evaluate(() => window.localStorage.getItem("bk.id_token"));
  if (!idToken) throw new Error("bk.id_token disappeared between poll and read");
  const payload = idToken.split(".")[1];
  if (!payload) throw new Error("stored id_token is not a JWT");
  return JSON.parse(Buffer.from(payload, "base64url").toString("utf8"));
}

/** A page of the provider's sign-in, as its flow executor answers it. */
export interface Challenge {
  component: string;
  config_url?: string;
  device_challenges?: { device_class: string }[];
}

/** Every page the flow executor gives this browser from now on, in order. */
export function watchSignIn(page: Page): Challenge[] {
  const seen: Challenge[] = [];
  page.on("response", async (response) => {
    if (!response.url().includes("/api/v3/flows/executor/")) return;
    const body = (await response.json().catch(() => null)) as Challenge | null;
    if (body?.component) seen.push(body);
  });
  return seen;
}

/** The authenticator apps this worker set up: the key, and the last 30 seconds it used. */
const apps = new Map<string, { key: Buffer; step: number }>();

function base32(text: string): Buffer {
  let bits = "";
  for (const letter of text.replace(/=+$/, "")) {
    bits += "ABCDEFGHIJKLMNOPQRSTUVWXYZ234567".indexOf(letter).toString(2).padStart(5, "0");
  }
  const bytes = bits.match(/.{8}/g) ?? [];
  return Buffer.from(bytes.map((byte) => parseInt(byte, 2)));
}

/** The code an authenticator app shows in the 30-second step `step` (RFC 6238). */
function appCode(key: Buffer, step: number): string {
  const counter = Buffer.alloc(8);
  counter.writeBigUInt64BE(BigInt(step));
  const mac = createHmac("sha1", key).update(counter).digest();
  const number = mac.readUInt32BE(mac[mac.length - 1] & 15) & 0x7fffffff;
  return String(number % 1_000_000).padStart(6, "0");
}

/** The stage's own button: not one of the "Continue with …" buttons of the sources. */
const stageButton = (page: Page) => page.locator('button[type="submit"]:visible').first();

async function typeAppCode(page: Page, user: string) {
  const app = apps.get(user);
  if (!app) throw new Error(`${user} is asked for a code, but this run set no app up for it`);
  const now = () => Math.floor(Date.now() / 30_000);
  // The provider refuses a second code from the same 30 seconds.
  while (now() <= app.step) await page.waitForTimeout(1_000);
  app.step = now();
  await page.locator('input[name="code"]').fill(appCode(app.key, app.step));
  await stageButton(page).click();
}

/** Types the first code of the app whose set-up page is `challenge`, and remembers the app. */
export async function setUpApp(page: Page, user: string, challenge: Challenge) {
  const secret = new URL(challenge.config_url!).searchParams.get("secret")!;
  apps.set(user, { key: base32(secret), step: 0 });
  await typeAppCode(page, user);
}

/**
 * Answers what the provider asks after the password (#896, #964): the set-up of an authenticator
 * app, the recovery codes that follow it, or a code from the app set up earlier. An account that
 * is asked for nothing passes straight through. Returns once the address matches `done`.
 */
export async function finishTwoStep(page: Page, user: string, seen: Challenge[], done: RegExp) {
  const deadline = Date.now() + 90_000;
  let next = 0;
  while (!done.test(page.url())) {
    const challenge = seen[next];
    if (!challenge) {
      if (Date.now() > deadline) {
        const last = seen.at(-1)?.component ?? "nothing";
        throw new Error(`sign-in of ${user} stopped at ${last} (${page.url()})`);
      }
      await page.waitForTimeout(200);
      continue;
    }
    next += 1;
    if (challenge.component === "ak-stage-authenticator-totp") {
      await setUpApp(page, user, challenge);
    } else if (challenge.component === "ak-stage-authenticator-static") {
      await stageButton(page).click();
    } else if (challenge.component === "ak-stage-authenticator-validate") {
      // With codes too, the page asks which one first, unless the app was the one used last.
      const choice = page.getByRole("button", { name: /traditional authenticator/i });
      await choice.or(page.locator('input[name="code"]')).first().waitFor();
      if (await choice.isVisible()) await choice.click();
      await typeAppCode(page, user);
    }
  }
}

/**
 * Drives a full Authorization Code + PKCE login through the ADMIN app and returns
 * once the callback has landed back on the admin origin (so the code exchange is
 * done and oidc-client-ts has persisted the token). Extracted from
 * admin-token.spec.ts (#465) so the claim specs can each run their own login
 * without duplicating the cold-stack tolerance below. Behavior is unchanged from
 * the #460 spec's inline version.
 */
export async function adminSignIn(page: Page, user: string, pass: string) {
  if (!ADMIN_ORIGIN) throw new Error("adminSignIn called without E2E_ADMIN_ORIGIN");

  // Navigate to the admin app, tolerating a cold stack: like the PWA route, the
  // gateway can transiently answer 5xx right after the pod is marked ready
  // (endpoints/first-request not warm). Retry until the SPA's Sign in button
  // paints, not just until goto() resolves.
  const deadline = Date.now() + 120_000;
  const signIn = page.getByRole("button", { name: /sign in/i });
  for (;;) {
    const resp = await page
      .goto(`${ADMIN_ORIGIN}/`, { waitUntil: "domcontentloaded" })
      .catch(() => null);
    const serverError = resp != null && resp.status() >= 500;
    if (!serverError) {
      const painted = await signIn
        .waitFor({ state: "visible", timeout: 20_000 })
        .then(() => true)
        .catch(() => false);
      if (painted) break;
    }
    if (Date.now() > deadline) {
      throw new Error(
        `admin app never rendered its Sign in screen (last HTTP ${resp?.status() ?? "unknown"})`,
      );
    }
    await page.waitForTimeout(3_000);
  }

  // Click the admin app's Sign in → oidc-client-ts signinRedirect: it fetches OIDC
  // discovery from the beekeepingit issuer, then redirects to the auth host. If that
  // discovery/JWKS fetch is CORS-blocked (the admin origin must be an allowed CORS
  // origin on the pwa provider — see the blueprint), the admin app instead shows its
  // own "Sign-in failed" screen and never leaves the admin origin. Wait for the hop to
  // the auth host and surface THAT error fast, rather than hanging the full test budget
  // in submitAuthentikForm waiting for an IdP form that will never appear.
  await signIn.click();
  try {
    await page.waitForURL(/\/\/auth\./, { timeout: 45_000 });
  } catch {
    const detail = await page
      .getByRole("main")
      .innerText()
      .catch(() => "");
    throw new Error(
      `admin sign-in never reached the IdP (still at ${page.url()}): ${detail.replace(/\s+/g, " ").slice(0, 300)}`,
    );
  }
  const seen = watchSignIn(page);
  await submitAuthentikForm(page, user, pass);

  // Back on the admin origin means the code exchange completed; the access token
  // is now persisted by oidc-client-ts. Anchored — an unanchored match would also
  // hit the IdP's flow URLs, whose ?next= embeds the admin origin.
  const back = new RegExp(`^${ADMIN_ORIGIN.replace(/[.*+?^${}()|[\]\\]/g, "\\$&")}`);
  await finishTwoStep(page, user, seen, back);
  await page.waitForURL(back, { timeout: 60_000 });
}

/**
 * Reads the ACCESS token the admin app persists after a completed login and
 * returns its decoded payload (#460). The admin app (react-oidc-context +
 * oidc-client-ts, WebStorageStateStore over localStorage) stores the signed-in
 * User as JSON under `oidc.user:<authority>:<client_id>`; its `access_token` is
 * the credential the domain services actually validate — so asserting on THIS
 * token (not the id_token) pins exactly what the services accept. Scans for the
 * `oidc.user:` key rather than reconstructing the exact authority string, and
 * polls until it appears (the OIDC callback code-exchange writes it a beat after
 * the redirect back to the admin origin).
 */
export async function readAdminAccessTokenClaims(page: Page): Promise<Record<string, unknown>> {
  await page.waitForFunction(
    () => Object.keys(window.localStorage).some((k) => k.startsWith("oidc.user:")),
    null,
    { timeout: 60_000 },
  );
  const accessToken = await page.evaluate(() => {
    const key = Object.keys(window.localStorage).find((k) => k.startsWith("oidc.user:"));
    if (!key) return null;
    const raw = window.localStorage.getItem(key);
    if (!raw) return null;
    return (JSON.parse(raw) as { access_token?: string }).access_token ?? null;
  });
  if (!accessToken) throw new Error("admin oidc.user access_token not found in localStorage");
  const payload = accessToken.split(".")[1];
  if (!payload) throw new Error("stored admin access_token is not a JWT");
  return JSON.parse(Buffer.from(payload, "base64url").toString("utf8"));
}

/** Every Mailpit message ID currently held for `recipient`, newest first. */
export async function messageIdsTo(
  request: APIRequestContext,
  recipient: string,
): Promise<string[]> {
  const list = await request.get(
    `${MAILPIT_URL}/api/v1/search?query=${encodeURIComponent(`to:${recipient}`)}`,
  );
  const body = (await list.json()) as { messages?: Array<{ ID: string }> };
  return (body.messages ?? []).map((m) => m.ID);
}

// Extracts the one-time verification link for `recipient` from the Mailpit
// API. The message body is our account-confirmation template whose
// text part carries the bare flow URL on its own line. (The body renders in
// English here: the test users have no saved locale and the browser asks for
// English — auth.md §8.10 — so no locale-sensitive matching is needed.)
//
// Resolves the newest message NOT listed in `options.notIn` that actually
// carries an IdP flow URL. When several emails can exist for the same address
// (the registration spec's duplicate-email scenario), callers MUST pass a
// `messageIdsTo` baseline captured before triggering the send: a bare
// newest-message poll races the SMTP delivery and can hand back a stale,
// already-consumed one-time link (flow tokens are single-use — exactly the
// #366 e2e squatter failure).
//
// The URL is matched against AUTH_ORIGIN_RE rather than taken as "the first
// link in the newest message" (#641). An invited address now legitimately
// receives TWO kinds of mail — the organization invitation, whose only link is
// the app's own `/login`, and this one-time flow link — and the invitation is
// sent first, at invitation-creation time. Grabbing the first URL of the
// newest message therefore returned the app link and the caller's
// "toContain(auth host)" assertion failed. Matching the origin makes this
// immune to any other mail landing for the address, now or later, and removes
// the ordering race a baseline alone cannot close. Messages come back
// newest-first, so the first one carrying a flow link is the freshest.
export async function pollForVerificationLink(
  request: APIRequestContext,
  recipient: string,
  options?: { notIn?: readonly string[] },
): Promise<string> {
  const excluded = new Set(options?.notIn ?? []);
  const deadline = Date.now() + 90_000;
  for (;;) {
    const list = await request
      .get(`${MAILPIT_URL}/api/v1/search?query=${encodeURIComponent(`to:${recipient}`)}`)
      .catch(() => null);
    if (list?.ok()) {
      const body = (await list.json()) as { messages?: Array<{ ID: string }> };
      for (const message of body.messages ?? []) {
        if (excluded.has(message.ID)) continue;
        const full = await request.get(`${MAILPIT_URL}/api/v1/message/${message.ID}`);
        const text = ((await full.json()) as { Text?: string }).Text ?? "";
        const link = text.match(/https?:\/\/[^\s"<>]+/g)?.find((url) => AUTH_ORIGIN_RE.test(url));
        if (link) return link;
      }
    }
    if (Date.now() > deadline) {
      throw new Error(`no fresh verification email for ${recipient} arrived in Mailpit`);
    }
    await new Promise((resolve) => setTimeout(resolve, 3_000));
  }
}

export async function countMessagesTo(
  request: APIRequestContext,
  recipient: string,
): Promise<number> {
  const list = await request.get(
    `${MAILPIT_URL}/api/v1/search?query=${encodeURIComponent(`to:${recipient}`)}`,
  );
  const body = (await list.json()) as { messages?: unknown[] };
  return body.messages?.length ?? 0;
}

// The app ORIGIN, anchored. An unanchored /app\.beekeepingit\.local/ also
// matches the IdP's own flow URLs: their ?next= embeds the app origin inside
// the percent-encoded redirect_uri, whose dots stay literal — so a wait using
// the unanchored form can "pass" while the page never left the auth host and
// the failure then surfaces later as a confusing id_token-read timeout
// (exactly the #366 registration e2e's squatter symptom).
export const APP_ORIGIN_RE = /^https:\/\/app\.beekeepingit\.local/;

// The IdP ORIGIN, anchored. It serves two guards that both need to know a URL is
// on the auth host rather than the app's:
//   - #641: it tells a one-time verification link apart from any other link that
//     may now reach the same inbox — an invited address also receives the
//     invitation email, whose only link is the app's own /login.
//   - #237: it asserts a sign-in is being HELD at the provider, which is only
//     meaningful if the browser is on the auth host with a credential form in
//     front of it rather than back on the app with an SSO cookie doing the work.
export const AUTH_ORIGIN_RE = /^https:\/\/auth\.beekeepingit\.local/;

/**
 * `page.waitForURL`, but settled on **commit** rather than on `load` (#836).
 *
 * Playwright's default `waitUntil: "load"` waits for the `load` event of the
 * document the matching navigation commits — i.e. for every subresource of the
 * Flutter bundle. That is a stricter condition than "the browser is now on this
 * URL", and this app has already been observed not to meet it: one attempt of
 * the #237 logout e2e failed `waitForURL(/\/login/)` with `waiting for
 * navigation until "load"` while its own failure screenshot showed the app
 * **already on its login screen**, with a freshly bootstrapped Flutter view.
 * The wait, not the app, was what failed there.
 *
 * `gotoAppRoot` above already avoids `load` for the same reason (it navigates
 * with `waitUntil: "domcontentloaded"`); this is that convention applied to the
 * waits. `commit` is the weakest useful condition — the response arrived and
 * the document began loading — so it asserts exactly the thing the caller
 * cares about and nothing else. Callers still assert what must be *rendered*
 * afterwards (`enableSemantics` + a visible-element expectation), which is the
 * check that actually has meaning for a Flutter canvas app.
 *
 * Use this for any wait that follows a **full page load** — the OIDC callback,
 * the post-logout return. In-app route changes (`pushState`) need no lifecycle
 * wait at all, so plain `waitForURL` is fine there.
 */
export async function waitForUrlCommitted(
  page: Page,
  url: RegExp,
  timeout = 60_000,
): Promise<void> {
  await page.waitForURL(url, { waitUntil: "commit", timeout });
}

// A login that completed lands the user back on the app origin — the
// onboarding gate then routes by profile/org state (/profile for a fresh
// user, /home — the Home tab, D-35/#658 — once onboarded/joined). Anything
// still on the auth host means the flow didn't finish.
export async function expectLoginCompleted(page: Page, expectedEmail: string) {
  await page.waitForURL(APP_ORIGIN_RE, { timeout: 60_000 });
  const claims = await readIdTokenClaims(page);
  expect(claims.email).toBe(expectedEmail);
  expect(claims.email_verified).toBe(true);
}

/**
 * Runs an authenticated JSON call against the domain APIs from inside `page`
 * (which must be on the app origin): same-origin fetch, so it rides the
 * browser's host-resolver rules exactly like slice.spec.ts's serverApiary —
 * Playwright's Node-side `request` fixture would not resolve the dev
 * hostnames.
 */
export async function apiJson(
  page: Page,
  token: string,
  method: string,
  path: string,
  body?: unknown,
): Promise<{ status: number; json: Record<string, unknown> }> {
  return page.evaluate(
    async ({ apiURL, token, method, path, body }) => {
      const res = await fetch(`${apiURL}/v1${path}`, {
        method,
        headers: {
          Authorization: `Bearer ${token}`,
          ...(body === undefined ? {} : { "Content-Type": "application/json" }),
        },
        body: body === undefined ? undefined : JSON.stringify(body),
      });
      const json = (await res.json().catch(() => ({}))) as Record<string, unknown>;
      return { status: res.status, json };
    },
    { apiURL: API_URL, token, method, path, body },
  );
}

/** One row PowerSync sent to a device: its table, primary key and columns. */
export interface SyncedRow {
  table: string;
  id: string;
  columns: Record<string, unknown>;
}

/** What a brand-new device gets: the names of its buckets, and the rows in them. */
export interface SyncDownload {
  buckets: string[];
  rows: SyncedRow[];
}

/**
 * Downloads everything PowerSync sends a brand-new device of `token`'s user: a
 * real sync token, then a sync stream with no local buckets, read up to its
 * first complete checkpoint. It reads the stream itself rather than the app's
 * screens, because a row that reaches the device but is never shown is still a
 * leak. `page` must be on the app origin (see apiJson). The request names no
 * streams, so the server sends what it subscribes a device to by itself.
 */
export async function downloadSync(page: Page, token: string): Promise<SyncDownload> {
  const minted = await apiJson(page, token, "GET", "/sync/token");
  expect(minted.status).toBe(200);
  return page.evaluate(
    async ({ apiURL, syncToken }) => {
      const abort = new AbortController();
      const timer = setTimeout(() => abort.abort(), 30_000);
      try {
        const res = await fetch(`${apiURL}/sync-stream/sync/stream`, {
          method: "POST",
          headers: {
            Authorization: `Token ${syncToken}`,
            "Content-Type": "application/json",
            Accept: "application/x-ndjson",
          },
          body: JSON.stringify({
            buckets: [],
            include_checksum: true,
            raw_data: true,
            client_id: crypto.randomUUID(),
          }),
          signal: abort.signal,
        });
        if (!res.ok || !res.body) throw new Error(`sync stream answered ${res.status}`);

        const buckets: string[] = [];
        const rows: Array<{ table: string; id: string; columns: Record<string, unknown> }> = [];
        const reader = res.body.pipeThrough(new TextDecoderStream()).getReader();
        let buffered = "";
        for (;;) {
          const { done, value } = await reader.read();
          if (done) throw new Error("sync stream ended before a complete checkpoint");
          buffered += value;
          const lines = buffered.split("\n");
          buffered = lines.pop() ?? "";
          for (const line of lines) {
            if (!line.trim()) continue;
            const message = JSON.parse(line);
            for (const entry of message.checkpoint?.buckets ?? []) buckets.push(entry.bucket);
            if (message.checkpoint_complete) return { buckets, rows };
            for (const op of message.data?.data ?? []) {
              if (op.op !== "PUT") continue;
              const columns = typeof op.data === "string" ? JSON.parse(op.data) : op.data;
              rows.push({ table: op.object_type, id: op.object_id, columns });
            }
          }
        }
      } finally {
        clearTimeout(timer);
        abort.abort();
      }
    },
    { apiURL: API_URL, syncToken: minted.json.token as string },
  );
}

export async function downloadSyncedRows(page: Page, token: string): Promise<SyncedRow[]> {
  return (await downloadSync(page, token)).rows;
}

/** The status of the org's invitation for `email`, via the admin's session. */
export async function invitationStatus(
  adminPage: Page,
  adminToken: string,
  orgId: string,
  email: string,
): Promise<string | null> {
  const { status, json } = await apiJson(
    adminPage,
    adminToken,
    "GET",
    `/organizations/${orgId}/invitations`,
  );
  if (status !== 200) return null;
  const rows = (json.data ?? []) as Array<{ email: string; status: string }>;
  return rows.find((row) => row.email === email)?.status ?? null;
}

/**
 * Logs `user` in through the real IdP flow in a fresh context and captures a
 * bearer token from the app's own API traffic (the provider disallows direct
 * grant, so a token is only obtainable from a real authenticated run — same
 * technique as slice.spec.ts). Caller closes the returned context.
 */
export async function loginAndCaptureToken(
  browser: Browser,
  user: string,
  pass: string,
): Promise<{ context: BrowserContext; page: Page; token: string }> {
  const context = await browser.newContext();
  const page = await context.newPage();
  let token = "";
  page.on("request", (req) => {
    const auth = req.headers()["authorization"];
    if (auth?.startsWith("Bearer ") && req.url().includes("/v1/")) {
      token = auth.slice("Bearer ".length);
    }
  });
  await submitIdpCredentials(page, user, pass);
  await page.waitForURL(APP_ORIGIN_RE, { timeout: 60_000 });
  await expect.poll(() => token, { timeout: 30_000 }).not.toBe("");
  return { context, page, token };
}

export interface RefreshCredential {
  token: string;
  tokenEndpoint: string;
  clientId: string;
}

/**
 * What the provider answers to the stored refresh token. Runs the request inside the page, which
 * uses the browser's host-resolver rule, unlike Playwright's Node-side request context.
 */
export async function redeemRefreshToken(page: Page, credential: RefreshCredential) {
  return page.evaluate(async ({ token, tokenEndpoint, clientId }) => {
    const res = await fetch(tokenEndpoint, {
      method: "POST",
      body: new URLSearchParams({
        grant_type: "refresh_token",
        refresh_token: token,
        client_id: clientId,
      }),
    });
    const body = await res.json();
    return { status: res.status, error: body.error as string | undefined };
  }, credential);
}
