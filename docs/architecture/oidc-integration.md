# OIDC integration contract (v1) — provider-agnostic identity, deployed on Authentik

> **Status:** Frozen contract — the migration this defined (Keycloak→Authentik) has since
> **shipped across infra, backend, and client** ([auth.md](auth.md) §8.5-8.9 documents each
> workstream as-built). This remains the **seam every workstream builds against**; treat its
> fixed values as authoritative. Intent: [D-7](../../requirements/decisions.md#d-7). Provider-neutral
> design model: [auth.md](auth.md). Decision + rationale: [ADR-0016](../adr/0016-replace-keycloak-with-authentik.md).

**Requirements:** NFR-SEC-1, NFR-ROL-1/2, FR-TEN, FR-OF-1, NFR-ARC-2, NFR-I18N
**Decisions:** [D-7](../../requirements/decisions.md#d-7) (Authentik + boundary), [D-6](../../requirements/decisions.md) (Postgres)
**ADRs:** [0016](../adr/0016-replace-keycloak-with-authentik.md) (this swap), [0004](../adr/0004-authn-authz.md) (model, provider-neutral), [0012](../adr/0012-keycloak-minio-standalone-helmreleases.md) (deploy pattern)
**Validated by:** the migration spikes (Authentik stood up empirically; a live token verified through the repo's `go-oidc` bridge — `VERIFY_OK`).

---

## 1. Principle — the app depends on OIDC, not on a provider

The application depends **only on standard OIDC**: the **discovery document**
(`/.well-known/openid-configuration`), **JWKS**, and **standard claims** (`iss`, `aud`,
`sub`, `email`, `email_verified`, `name`, `groups`). **No** vendor URL scheme, role model,
admin API, or flow specifics live in application code. **Swapping the IdP = changing the
issuer URL**, nothing more. Authentik is the v1 deployment of this contract; the two-layer
authZ + offline model in [auth.md](auth.md) is provider-neutral and unchanged.

## 2. Topology & hosts (replaces the single `keycloak.beekeepingit.local`)

| Host                                | Serves                                                     |
| ----------------------------------- | ---------------------------------------------------------- |
| **`auth.beekeepingit.local:8443`**  | Authentik (issuer + all its paths)                         |
| **`app.beekeepingit.local:8443`**   | PWA (`/`) + Go APIs (`/v1/*`) + PowerSync (`/sync-stream`) |
| **`admin.beekeepingit.local:8443`** | React admin app (`/`) — its own origin (#449)              |

Dedicated auth host: avoids Authentik's broad root paths (`/api`, `/static`, `/media`, `/-`,
`/if`, root files) colliding with the PWA `/` catch-all, and keeps the app origin
**cross-origin-isolated** (COOP/COEP for PowerSync). OIDC redirects are cross-origin-friendly,
so a separate origin is free of cost here.

Dedicated **admin host** (#449, ADR-0016): the React admin app is served from its own origin,
mirroring the app/auth split so it never collides with the PWA `/` catch-all. Being a different
origin from the app-host API, the admin app's browser `fetch()`es are **cross-origin**, so the
Go services answer its CORS preflight and expose `ETag` (`Access-Control-Expose-Headers: ETag`)
so the admin edit path can read the optimistic-concurrency version stamp (FR-TEN-2). CORS lives
in the shared **`services/servicetemplate/cors`** middleware (every service inherits it, so the
gateway stays a plain controller-agnostic Ingress — NFR-ARC-2), with the allowed origin set per
environment via `global.adminOrigin` → `CORS_ALLOWED_ORIGINS`. The IdP audience contract is
unchanged — the admin app is a distinct OIDC **client** (`beekeepingit-admin`, provisioned by
the Authentik blueprint) but services still validate `OIDC_AUDIENCE=beekeepingit-pwa`.

## 3. Provider (Authentik application + OAuth2 provider)

- **Application slug** `beekeepingit` → **issuer** `https://auth.beekeepingit.local:8443/application/o/beekeepingit/` (`issuer_mode: per_provider`, request-host-derived).
- **Client** `beekeepingit-pwa` — **public**, **Authorization Code + PKCE (S256)**, **RS256**.
- **Grant types** — `authorization_code`, `refresh_token`. **Set explicitly** — since Authentik 2026.5 this defaults to `[]` (no grants), which rejects the authorize request with `invalid_request`.
- **Token validity** — access **15m**, refresh **30d** (blueprint uses Django-timedelta strings: `minutes=15`, `days=30`).
- **Redirect URIs** — `http://localhost:5175` (**strict**) and `http://localhost:5174` (**strict**), both only where `global.environment` is `dev` (#835), `https://app\.beekeepingit\.local:8443/.*` (regex), **and** `https://app.beekeepingit.local:8443` (**strict**). The strict bare-origin entry is required because the PWA sends the bare origin as its `redirect_uri`, and Authentik derives **CORS**-allowed origins from `redirect_uris` — an `Origin` has no path, so the `…/.*` regex never matches it.

  The localhost dev origins are **strict literals, one per real dev port** — no regex — per the owner decision on [#822](https://github.com/TiagoJVO/beekeepingit/issues/822). Matching is `re.fullmatch`, so the original `http://localhost:.*` also accepted `http://localhost:@evil.example`, a URL the browser resolves to host `evil.example` with `localhost:` as **userinfo**, leaking the `?code=` to an attacker origin that could redeem it (no client secret on a public client, PKCE not mandatory). Both narrower regexes proposed to replace it are unsafe on their own axis:

  - `http://localhost:\d+(/.*)?` — Python `\d` matches **Unicode** decimal digits, so `http://localhost:٤٥` fullmatches and is allow-listed; and `urlparse` of it yields hostname `localhost` and then **raises** on `.port`, reproducing the `.*` bug where any localhost `Origin` **500s** `/token` and `/userinfo` through `cors_allow`.
  - `http://localhost:[0-9]+(/.*)?` — a **bracketed host**. `urlparse` treats a bracketed netloc as an IPv6 literal: on Python 3.11.0 the hostname is `0-9` (so it grants no localhost CORS at all), and later CPython raises `ValueError: Invalid IPv6 URL`, which 500s the discovery document for any request carrying an `Origin` header.

  A strict literal has no regex metacharacter, so it parses identically on every Python version, has no Unicode-digit surface, and `urlparse` returns a real hostname and port — which is also what finally grants a localhost dev origin CORS on `/token` and `/userinfo`. `5175` is the Flutter client's dev server (`flutter run -d chrome` binds a random ephemeral port, so `client/README.md` pins `--web-port 5175`); `5174` is the admin app's Vite dev server (`admin/vite.config.ts`), present on **this** provider for the same reason as the strict `adminOrigin` entry — the admin app reads this application's discovery + JWKS cross-origin (#460). Adding a dev port is a deliberate edit in both the blueprint and the guard.

  Held by `scripts/check-authorization-redirect-posture.sh` (`task repo:lint`), which allows only those forms plus origins rendered from `global.appOrigin`/`global.adminOrigin`, and **bans `[`, `]` and `\d` in any redirect URI** — on **every** `redirect_uri_type`, because `token.py` derives the /token + /userinfo CORS origins from **all** `redirect_uris`, unfiltered.

- **Registration** — **self-service enrollment since #366** ([auth.md §8.11](auth.md)): blueprint
  flow `beekeepingit-enrollment`, linked from the login page via the default identification
  stage's `enrollment_flow`. Registrations are held **unverified** on an emailed one-time link
  (the #361 machinery) and a UUID `upn` is assigned at creation (§4). **Since #365 registration is
  also open via a federation source** ([auth.md §8.15](auth.md)): blueprint flow
  `beekeepingit-source-enrollment`, referenced by each source's `enrollment_flow`, SSO-gated and
  fed exclusively by the #364 resolver's properties (upstream address strictly verified, UUID
  `upn` at creation, no prompts). The provider/client contract above is unchanged either way —
  enrollment is IdP-side flow config.
- **`platform-operator`** — an Authentik **group** (not a membership role), present in every
  environment; in dev/CI the seed user `test.operator@…` is a member. It is the ops/infra marker **and**, since
  [#465](https://github.com/TiagoJVO/beekeepingit/issues/465), the **platform tier's** authority
  ([D-32](../../requirements/decisions.md), [auth.md §5.3.2](auth.md)) — emitted as the verified
  **`platform_operator`** claim on **`beekeepingit-admin`** tokens only (**§3.2**), under EPIC-18
  ([#463](https://github.com/TiagoJVO/beekeepingit/issues/463)). **Still to build:** the services
  reading it ([#466](https://github.com/TiagoJVO/beekeepingit/issues/466)) — until then the claim is
  minted but nothing acts on it. The frozen pwa contract above is unaffected — no such claim is ever
  emitted for `beekeepingit-pwa`, and the PWA authZ path never reads the group.

### 3.1 Admin app client (`beekeepingit-admin`, #456 — ADDITIVE, the pwa values above are frozen)

The **React Admin App** ([auth.md §3.2](auth.md), NFR-ROL-2) authenticates as its **own** public
client **`beekeepingit-admin`** — **public**, **Authorization Code + PKCE (S256)**, **RS256**,
same authorization/invalidation flows, shared signing key, `sub_mode: user_upn`,
`issuer_mode: per_provider`, `include_claims_in_id_token: true`, and scope mappings
(openid/profile/offline_access + the real-`email_verified` mapping) as the pwa. It is a
**separate `oauth2provider` on its own `application` (slug `beekeepingit-admin`)** — required
because the interactive authorize flow resolves the application via the provider's **primary**
relation (a `backchannel` provider has none and gets no issuer; `issuer_mode: global` would move
_both_ providers off the frozen per-app issuer).

Its session differs from the PWA's ([#891](https://github.com/TiagoJVO/beekeepingit/issues/891),
[auth.md §7](auth.md)): the app requests `offline_access` and uses the `refresh_token` grant, with
`access_token_validity: minutes=15`, `refresh_token_validity: hours=7;minutes=45` and
`refresh_token_threshold: seconds=-60` (no rotation), so it ends 8 hours after sign-in.

> **Why a distinct client at all** (the override is its _price_, not a technical necessity): a
> distinct `beekeepingit-admin` client is a **decided requirement** ([auth.md §3.2](auth.md) client
> table, NFR-ROL-2) — it gives privileged admin logins their own IdP audit/event trail and
> independent client lifecycle. The one alternative that needs no override — pointing the admin app
> at the **existing `beekeepingit-pwa`** client id (public clients allow multiple redirect URIs) —
> is rejected precisely because it collapses that separation. Because Authentik ties the per-provider
> issuer to the application slug, "separate application" and "one frozen issuer" are inherently in
> tension; the claim override is what bridges them.

- **Same issuer, same audience — enforced by a claim-override scope mapping, not a services change.**
  The domain services are pinned to **one** issuer (`OIDC_ISSUER_URL`) and **one** audience
  (`OIDC_AUDIENCE=beekeepingit-pwa`, checked by containment — §4/§6), and that stays **frozen**.
  Authentik would otherwise mint admin tokens under the admin app's _own_ per-provider issuer
  (`…/application/o/beekeepingit-admin/`) with its own client id as `aud`. A scope mapping attached
  **only** to the admin provider (`scope_name: openid`, always requested) **overrides both claims**:
  it returns `iss` by calling the **pwa provider's own `get_issuer(request)`** (the same call the
  services' expected issuer derives from — so the value is byte-identical per environment _and_
  tracks any future issuer-URL-shape change instead of a hardcoded path silently diverging) and
  `aud` = `[beekeepingit-admin, beekeepingit-pwa]`. Authentik merges a mapping's returned claims
  over the token's built-in fields (`IDToken.to_dict` → `id_dict.update(claims)`), and
  `include_claims_in_id_token: true` carries the override into the **access token** the services
  read. Net effect: an admin-minted token has `iss` = the beekeepingit issuer and `aud` containing
  `beekeepingit-pwa`, so the services accept it **unchanged**. The admin client (oidc-client-ts) is
  pointed at the **beekeepingit issuer** (`VITE_OIDC_ISSUER=…/application/o/beekeepingit/`), so the
  overridden id_token `iss` **matches** the discovery issuer the client validates against — the
  override is consistent with the client's own checks, not bypassed by them. This also means the
  admin app fetches the **beekeepingit application's** discovery + JWKS cross-origin, so the admin
  origin must be a CORS-allowed origin on the **pwa** provider (a strict `global.adminOrigin`
  redirect entry there — #460; without it the admin app's discovery fetch is CORS-blocked and admin
  login can't start). The strict validator that matters for acceptance is `go-oidc` in the services
  (§6), which this satisfies via the **shared signing key** (LOAD-BEARING: the admin token verifies
  only because it is signed with the key the beekeepingit discovery/JWKS advertises — the two
  providers' signing keys must **stay shared**, per §8).
- **Redirect URIs** — `http://localhost:5174` (**strict**, the Vite dev server pinned by
  `admin/vite.config.ts`, rendered in dev only, #835; a strict literal per real dev port since #822, same
  reason as the pwa provider above), `https://admin\.beekeepingit\.local:8443/.*`
  (regex), **and** `https://admin.beekeepingit.local:8443` (**strict**, for the redirect-URIs-derived
  CORS origin — same reason as the pwa's strict entry). The admin host is
  `admin.beekeepingit.local:8443` by convention (mirrors `app.beekeepingit.local:8443`), templated
  from `global.adminOrigin`.

### 3.2 Platform-operator claim (`platform_operator`, #465 — EPIC-18 #463)

EPIC-10 built the **organization tier**: an `admin` is a member of **one** org and manages only
that org, resolved per request from `organizations.memberships.role` ([auth.md §3.3/§5.3](auth.md)).
EPIC-18 adds the **platform tier** above it — the app owner who administers **every** organization.
That authority must come from the **IdP**, verified, never asserted by the client, so it is minted
as a claim derived from the caller's real `platform-operator` group membership.

**The claim contract** (services code against exactly this — [#466](https://github.com/TiagoJVO/beekeepingit/issues/466)):

| Property        | Value                                                                                                     |
| --------------- | --------------------------------------------------------------------------------------------------------- |
| Claim name      | **`platform_operator`**                                                                                   |
| Type            | **JSON boolean** — `true` / `false`, never a string, never an array                                       |
| Where           | The **access token** (and the id_token — `include_claims_in_id_token: true` puts the same claims in both) |
| Which clients   | **`beekeepingit-admin` only.** Never present on a `beekeepingit-pwa` token                                |
| Absent          | **Treat as `false`.** Absence is the fail-closed outcome (mapping error, or a non-admin client)           |
| Source of truth | The user's `platform-operator` **group membership** in Authentik, read server-side at token mint          |

Implemented as blueprint scope mapping **`scope-platform-operator`**, attached **only** to
`provider-beekeepingit-admin`. Like the §3.1 override it rides **`scope_name: openid`** (always
requested — `get_claims` only evaluates mappings whose `scope_name` is among the requested scopes),
so a client can neither opt it in nor opt it out.

**Why a dedicated boolean and not the `groups` array.** Our `profile` scope mapping already
emits `groups` on **both** providers, so a **PWA** token for an operator lists `platform-operator`
today. Authorizing on `groups` would therefore hand platform authority to a field-app token — an
offline-cached, long-lived credential on a beekeeper's phone. The distinct boolean, attached to one
provider, keeps "who you are" (`groups`, informational, both clients) separate from "what this token
may do at the platform tier" (`platform_operator`, admin client only). **Services must authorize on
`platform_operator`, never on `groups`.**

**Why it cannot be spoofed.** The value is read from the IdP's own database (`request.user`'s
memberships) inside the token-minting path — no scope, request parameter, prompt or user-writable
attribute feeds it. Group membership is assignable only by an IdP operator: `user_write` denies
`groups` writes, so neither self-service registration (#366) nor the verification flow can grant it
([auth.md §8.11](auth.md)). The token is RS256-signed, so the claim cannot be edited in flight, and
the services validate the signature before reading any claim (§6). Every failure path yields
`false`/absent — there is no error path that produces `true`.

**Guards.** `scripts/check-platform-operator-mapping.sh` (run by `task repo:lint` in CI, sharing its
engine — `scripts/check-scope-mapping-provider.sh` — with the #460 audience guard) asserts the
mapping is attached to **exactly** `provider-beekeepingit-admin`. It matches both reference forms
(`!KeyOf <id>`, token-anchored, and `!Find`-by-name) **and fails closed on anything it cannot
resolve**: on any provider other than the admin one, a `!Find` into
`authentik_providers_oauth2.scopemapping` by a field other than `managed`, or a YAML alias, is
rejected outright — otherwise a `!Find [..., [description, …]]` edit could attach the mapping to the
PWA provider and still read as green (found in the #465 security review). **Blueprint convention this
enforces: custom scope mappings are attached with `!KeyOf`; `!Find` is for upstream `managed`
built-ins.** The live proof is `client/e2e/tests/admin-token.spec.ts`: an operator
login yields `platform_operator: true`, a non-operator login yields `false`, and
`client/e2e/tests/admin-token.spec.ts` also asserts an operator's **PWA** token carries no such claim at
all. Dev/CI-only seeds (`global.seedDevData`, #899): `test.operator@beekeepingit.local` (in the group),
`test.beekeeper@beekeepingit.local` and `non.operator@beekeepingit.local` (not).

## 4. Subject & audience — the two claim decisions

- **`sub` → `sub_mode: user_upn`.** Each user's `attributes.upn` holds an **app-assigned UUID**;
  `sub` = that UUID — **stable, immutable, non-PII, and reproducible** for the dev/CI seed.
  The **seed user's `upn` = `11111111-1111-4111-8111-111111111111`** (continuity: `oidc_sub`
  keeps its prior value). _Rejected: `user_email` (mutable PII as identity key); `user_uuid` /
  `hashed_user_id` (unpinnable / secret-key-derived → not reproducible)._
  **Forward-requirement — implemented by #366 and #365:** every self-service enrollment assigns a
  UUID `upn` per user at creation — #366's flow via an expression policy on its `user_write`
  binding, #365's source enrollment via the resolver's enroll branch with a guard policy on the
  write binding; both fail closed: no account is created without one ([auth.md §8.11/§8.15](auth.md)).
- **`aud` → services expect `beekeepingit-pwa`.** Authentik's default `aud` is the client id, so
  set **`OIDC_AUDIENCE=beekeepingit-pwa`** (no custom audience mapper for the pwa). A stale value =
  silent 401s. The **admin client** (`beekeepingit-admin`, §3.1) is the one exception that needs an
  explicit audience: its override scope mapping adds `beekeepingit-pwa` to the admin token's `aud`
  (and rewrites `iss` to the beekeepingit issuer) so services accept it **without** changing
  `OIDC_AUDIENCE` or `OIDC_ISSUER_URL`.

## 5. Claims

Present: `sub, iss, aud, azp, exp, iat, email, email_verified, name, given_name (=full name),
preferred_username, groups` — plus **`platform_operator`** on **admin-client tokens only** (§3.2).
**Absent by default:** `family_name`, `locale`. `locale` is still collected during onboarding;
since the #365 follow-up the app **does** consume `name` and `email` — **fail-soft**, as seeds for
the profile row at first sight ([auth.md §8.16](auth.md)). That is standard-OIDC consumption, not
an IdP dependency: a provider that omits `name` yields an empty field the user fills, and the
`email` seed is gated on `email_verified`. It does mean the profile scope mapping's `name` is now
**load-bearing contract** rather than incidental — losing it degrades to an empty field, never an
error. Add a `locale` scope mapping only if IdP-sourced locale is later wanted (NFR-I18N) —
optional.

> **`email_verified` is REAL state since #361** ([auth.md §8.10](auth.md), ADR-0019). Authentik's
> built-in email mapping hardcodes the claim (`true` before upstream 2025.10, `false` on the
> pinned 2026.11.1 — either way cosmetic; the hardcoded `false` also meant the invitation
> accept-on-login gate ([auth.md §8.7](auth.md)) could never fire live). The provider now uses a
> **custom scope mapping** emitting the `email_verified` **user attribute**, which a login-time
> email-verification stage in the authentication flow sets on completion of the emailed one-time
> link; self-service email changes are **disabled** (`default_user_change_email` false — upstream
> default at 2026.11.1, e2e-pinned; [auth.md §8.10](auth.md)), so a verified address cannot be
> self-re-pointed. Self-service **registration** (since #366, [auth.md §8.11](auth.md)) rides the
> same machinery — a fresh registration is held on the emailed link and can never start verified.
> **Password reset** is an Authentik recovery flow ([auth.md §8.24](auth.md), #883); its mail
> goes through the same SMTP (`AUTHENTIK_EMAIL__*` from the umbrella's config Secret; dev/CI: the `mailpit` sink;
> staging: Scaleway Transactional Email, #417).

## 6. Backend contract (Go services)

- **Validation unchanged** — `coreos/go-oidc` via discovery + JWKS; the `InsecureIssuerURLContext`
  bridge stays. Fetch discovery from the **internal** Service URL (no forwarding headers) so the
  doc returns an **internal `jwks_uri`** (reachable in-cluster) while trusting the **external** `iss`.
- **Env:**
  - `OIDC_ISSUER_URL` = `https://auth.beekeepingit.local:8443/application/o/beekeepingit/`
  - `OIDC_DISCOVERY_URL` = `http://authentik-server/application/o/beekeepingit/` — the issuer **base**, _not_ the full `.well-known` URL: `go-oidc`'s `NewProvider` appends `/.well-known/openid-configuration` itself (a full URL here double-appends → 404)
  - `OIDC_AUDIENCE` = `beekeepingit-pwa`
- **Identity naming (provider-neutral):** `identity.users.keycloak_sub` → **`oidc_sub`**;
  `GetUserByKeycloakSub` → `GetUserByOidcSub`; regenerate sqlc; `devseed.KeycloakSub` →
  `OidcSub` = the seed `upn` UUID.

## 7. Client contract (Flutter web PWA)

- **Discovery-driven** — one knob **`OIDC_ISSUER`** (the auth-host issuer); every endpoint read
  from the cached `.well-known` doc. `GATEWAY_BASE_URL` (app host) is for APIs/sync only.
- **Library** — `openid_client` **core** (`Flow.authorizationCodeWithPKCE`) behind the existing
  `AuthPlatform` seam. The app fetches the `.well-known` doc itself (`discoverIssuer`), because the
  library's `Issuer.discover` never asks the provider twice and the app needs a real request to
  learn that the provider is unreachable. **Not** `openid_client_browser` (implicit flow).
- **Logout** — persist the **`id_token`**; front-channel **GET** to `end_session_endpoint` with
  `id_token_hint` + `post_logout_redirect_uri` (clear local state **first** for offline-degrade);
  the refresh token is revoked separately at the discovered `revocation_endpoint`, retried until the
  provider confirms (auth.md §8.18, #830). Replaces the Keycloak refresh-token POST. Both parameters are
  load-bearing on the provider side: the hint is **required** once a logout allow-list exists, and
  the redirect URI must be an **exact** member of it (§8, #237) — send the app's own origin, never a
  computed or user-supplied destination. The browser goes there by way of **`OIDC_SIGN_OUT_VIA_PATH`**
  (default `/flows/-/cancel/`, a config value), with the end-session path and query in `next`, because
  authentik ignores a sign-out while a flow is unfinished (auth.md §8.18, #958).
- **Account (password change)** — `OIDC_ACCOUNT_URL` = `https://auth.beekeepingit.local:8443/if/user/#/settings` (a config value, not a derived path).
- **Create account (`OIDC_REGISTRATION_URL`, #647)** — the login screen's second entry point sends the
  browser to the provider's **self-service account-creation** page, a **config value exactly like
  `OIDC_ACCOUNT_URL`** (`https://auth.beekeepingit.local:8443/if/flow/beekeepingit-enrollment/`) — so the
  enrolment **flow slug is a deployment detail, never a constant in client code**, and the app keeps no
  provider knowledge beyond this contract (D-7). The request it carries is the **standard** authorize
  request: `register()` and `login()` run the **same builder** (`_startAuthorize`), so PKCE
  `code_challenge`/verifier, `state`, `scope` and `redirect_uri` are identical and **no new redirect URI
  is registered** — the Authentik allow-list (`scripts/check-authorization-redirect-posture.sh`, #822) is
  untouched. That pending request rides in the return parameter **`next`**, written **origin-relative**
  (`/path?query`) — the same form the provider's own executor stores (auth.md §8.13), and the reason it is
  not an open-redirect vector. `OIDC_REGISTRATION_URL` **must therefore sit on the issuer's origin**; a
  value that does not (or an empty one) falls back to the plain authorize request, whose login page still
  carries the provider's own "Sign up" link — never a dead end. Provider side: `auth.md` §8.11. Client
  side: `kRegistrationReturnParam` and `AuthController.register` in
  `client/lib/core/auth/auth_controller.dart`; both halves pinned by
  `client/test/core/auth/auth_controller_test.dart` and exercised live by
  `client/e2e/tests/registration.spec.ts`.
- **Federation hint (`beekeepingit_idp`, #363)** — the app's "Continue with Google" action sends
  the **same** authorize request as "Sign in" plus one extension parameter,
  **`beekeepingit_idp=<source slug>`** (`google`), asking the provider to go straight to that
  upstream instead of rendering its own login form. **Additive and provider-neutral by
  construction:** it is a query parameter on the standard authorize endpoint, so the client still
  knows nothing but the discovery document (§1) — no vendor URL scheme, no second client id, no
  second issuer, and **nothing about the token contract (§4/§5) changes**. A federated sign-in
  yields the same `iss`/`aud`/`sub` as a password sign-in, which is exactly D-7's boundary. An
  **unknown or unconfigured** hint is ignored and the user lands on the normal login page, so the
  parameter can never dead-end a sign-in — a deployment with no federation source configured needs
  no client change. Provider side: `docs/architecture/auth.md` §8.13. Client side:
  `kIdpHintParam` in `client/lib/core/auth/auth_controller.dart`; both sides are pinned by
  `client/test/core/auth/auth_controller_test.dart`.
- **Token storage & offline-first boot (#390)** — the refresh token + `id_token` persist in
  **`localStorage`** (survives a browser restart); the PKCE `code_verifier`/`state` stay in
  per-tab **`sessionStorage`** (ephemeral, single-flow — no reason to outlive the redirect). A
  first boot after upgrading past #390 migrates a token still sitting in the old sessionStorage
  location into localStorage rather than dropping the session. On boot, a stored session that
  fails to refresh for a **network** reason (offline/DNS/timeout — discovery + the refresh-token
  grant are bounded together by a 5s timeout, `_kAuthNetworkTimeout`) still resolves to a
  **stale placeholder session** (empty access token, forced-expired) so the app opens into the
  local-data shell against already-synced PowerSync data; only a provider-rejected refresh
  (`OpenIdException`, e.g. `invalid_grant`/expired) clears the stored session and routes to
  `/login` — and never wipes the on-device local store (that wipe stays exclusive to explicit
  logout / membership-loss purge, sync.md §3.5). The onboarding gate's profile/organization
  checks (`GET /v1/profile`, `GET /v1/organizations/me`) mirror this: each repository caches its
  last-known-good response and serves it back on a network failure so a previously-onboarded
  user isn't bounced to `/profile`/`/organization/new` while offline. `localStorage` is
  XSS-readable — an accepted, documented trade-off for this offline-first PWA stage ahead of the
  hardened BFF/httpOnly-cookie flow **EPIC-14** owns (auth.md §6.4/§6.5 describe that longer-term
  design; this section describes what ships today).

## 8. Deployment (infra)

- **Authentik = standalone Flux `HelmRelease`** (chart `authentik` @ a **pinned version**, repo
  `https://charts.goauthentik.io`), **not** nested in the umbrella — same pattern as
  [ADR-0012](../adr/0012-keycloak-minio-standalone-helmreleases.md). **No Redis** (dropped in the
  current chart). Its database is, with `global.authentikCnpgCluster`, the CNPG cluster
  `authentik-db` of this repository (`#92`, [ADR-0028](../adr/0028-database-backups-to-object-storage.md)):
  on in dev and CI, set per environment in gitops together with `postgresql.enabled: false`.
  Otherwise the chart's **bundled Postgres** (Bitnami image risk does not bite: the chart pins
  official `postgres`).
- **Wrapper subchart** `infra/helm/beekeepingit/charts/authentik/` generates:
  `Secret beekeepingit-authentik-config` (`secret_key`, bootstrap creds, `AUTHENTIK_POSTGRESQL__*`),
  `Secret beekeepingit-authentik-postgresql` (`password`), with its own database
  `Secret beekeepingit-authentik-db` (`basic-auth`, same password), `ConfigMap beekeepingit-authentik-blueprint`
  (delivered via `blueprints.configMaps` → worker file-discovery), and — since #648 —
  `ConfigMap beekeepingit-authentik-email-templates` (the BeekeepingIT-branded flow email; mounted
  by the external HelmRelease at `/templates/email` — one directory below
  `AUTHENTIK_EMAIL__TEMPLATE_DIR`, so each flat key lands at `email/<name>.html` — on server **and**
  worker via the chart's `global.volumes`/`global.volumeMounts`,
  [#858](https://github.com/TiagoJVO/beekeepingit/issues/858); with nothing mounted Authentik's own
  template renders: unbranded mail, never no mail). Set
  `authentik.existingSecret.secretName: beekeepingit-authentik-config`.
- **Gateway** — `auth.` host → `authentik-server:80`; `app.` host routes unchanged bar the rename.
- **Blueprint** — provider + application + `platform-operator` group, plus the seed users in dev/CI only (`global.seedDevData`, #899; validated to apply
  clean). `version: 1`, timedelta validities, **object-list `redirect_uris`** with `matching_mode: regex`.
  Since #361 it also declares the custom `email` scope mapping (real `email_verified`) and the
  login-time email-verification stages/policies; self-service email change stays disabled by the
  upstream `default_user_change_email` default, deliberately NOT a blueprint entry (the
  system-settings model is not blueprint-manageable) — see [auth.md §8.10](auth.md). Since #366 it additionally
  declares the self-service **enrollment flow** `beekeepingit-enrollment` (prompts + length-only
  password policy, upn-assigning `user_write`, the reused email/stamp stages, the default
  user-login stage) and links it from the default identification stage's `enrollment_flow` —
  see [auth.md §8.11](auth.md). Since #456 it also declares the **admin app client**
  (`beekeepingit-admin` provider + its own `beekeepingit-admin` application) and a claim-override
  scope mapping that rewrites the admin token's `iss`/`aud` to the beekeepingit issuer +
  `beekeepingit-pwa` audience (§3.1) — so admin tokens are accepted by the single-issuer,
  single-audience services with no services change. Since #465 it additionally declares the
  **`scope-platform-operator`** mapping (the verified `platform_operator` claim, §3.2 — admin
  provider only) and the seed users `test.operator@beekeepingit.local`, in the group, and
  `non.operator@beekeepingit.local`, outside it, so both cases of the claim are provable in e2e. Since #363 it declares
  the **Google federation source** (plus the dev/CI stand-in and the `beekeepingit_idp` hint chain),
  and since #364 the **`mapping-federation-account-link`** OAuth-source property mapping every
  federation source attaches — the single place that decides which local account an upstream
  identity may reach ([auth.md §8.14](auth.md)) — with the sources' `user_matching_mode` set to
  `username_link` to route the match through it. Since #365 it also declares the
  **source-enrollment flow** `beekeepingit-source-enrollment` (SSO-gated, guarded `user_write`,
  the reused default user-login stage) that each source's `enrollment_flow` references — the write
  path for the resolver's enroll branch ([auth.md §8.15](auth.md)). Since #237 it additionally
  binds a **`user_logout` stage into the provider invalidation flow** (upstream's flow ships with
  no stages, so RP-initiated logout left the SSO session alive) and declares the **logout
  allow-list** — `redirect_uri_type: logout` entries on both providers, which is what makes
  authentik honour `post_logout_redirect_uri` at all, and validate it strictly
  ([auth.md §8.18](auth.md)).
- **Version pin + revalidation** — pin one Authentik version (align chart `appVersion` with the
  validated blueprint). **WS-A's first cluster task = re-run the OIDC end-to-end validation on the
  pin.** Watch: `end_session` behavior ([authentik#19201](https://github.com/goauthentik/authentik/issues/19201)),
  which since #237 rests on three specific internals a bump must re-verify — that
  `post_logout_redirect_uris` is still the `redirect_uri_type: logout` **filter over
  `redirect_uris`** rather than a field of its own, that `SessionEndStage` still prefers
  `PLAN_CONTEXT_POST_LOGOUT_REDIRECT_URI` over its interstitial, and that a stage bound into the
  provider invalidation flow still runs **before** the appended `SessionEndStage`
  ([auth.md §8.18](auth.md));
  `redirect_uris` object form, the `email_verified` mapping (now blueprint-owned, #361 — a version
  bump must not resurrect the managed built-in on the provider), the default authentication
  flow's stage-binding shape the #361 entries splice into, **`default_user_change_email` staying
  disabled** (upstream `SystemSettings` default `false` at 2026.11.1, `authentik/admin/models.py` —
  not blueprint-pinnable, that model is `InternallyManagedMixin`-excluded from blueprint
  management, so the pin is the version pin + the e2e in
  `client/e2e/tests/verification.spec.ts` asserting the email-change rejection live; if a bump
  flips the default or ops ever enable it deliberately, a reset-on-change policy on the
  user-settings write binding becomes **mandatory** — recover it from PR #411 history and
  re-verify the binding identifiers, which at 2026.11.1 are
  `flow-default-user-settings-flow.yaml`'s write binding, `order: 100`), **`default_user_change_username`
  staying disabled** (same model; checked by `infra/ci/authentik-abuse-probe.py`), the names our
  account prompt looks up in that file (`default-user-settings` stage, its `name`, `email` and
  `locale` fields, `default-user-settings-authorization`; [auth.md §8.14](auth.md)), that
  `EndSessionView` still sends a signed-out visitor back to the app without a sign-in page
  ([auth.md §8.23](auth.md)), the tables the end-every-session script deletes from
  (`infra/cluster/authentik-end-sessions.py`, and the same list in `policy-recovery-proof`), that the
  password-reset flow still gives an unknown name the same pages and never mails an unsaved account
  ([auth.md §8.24](auth.md)). flow-email
  localization (from 2026.11 the recipient's saved locale comes before the request's negotiated one —
  [auth.md §8.10](auth.md),
  [#412](https://github.com/TiagoJVO/beekeepingit/issues/412); the Portuguese
  page titles, which a policy sets through `parser_context["view"].flow` before
  `format_flow_title` reads it — [auth.md §8.27](auth.md); the flow-executor **web**
  catalogs similarly ship `pt-BR` but no `pt-PT`, so Authentik's own page texts are Brazilian for a
  pt-PT browser, [#1083](https://github.com/TiagoJVO/beekeepingit/issues/1083)) — the **bindings of authentik's own that our policies hang on** (password and MFA in
  `default-authentication-flow`, #416, and its identification, #860; the prompt in `default-password-change`, #941): if a release
  changes the `order` of one, or renames its stage, an upgraded database keeps the old row next to the
  new one, and the new one has no policy. A fresh CI cluster cannot show that, so compare those
  upstream blueprint files on every bump — the **paths of authentik's own files that our blueprint
  applies when they are missing**, and the order in which its brand file takes its locks (#953,
  [auth.md §8.17](auth.md)) — and the **enrollment-flow splice points (#366,
  [auth.md §8.11](auth.md))**: the default identification stage's `enrollment_flow` link and
  the reused `default-authentication-login` stage must survive a bump (the identification-stage
  entry also **restates `user_fields: [email, username]`** — the importer validates an update
  entry's own data and the stage serializer rejects "no user fields, no source" without it
  (learned the hard way: omitting it marked the whole blueprint invalid, PR #414's discovery-404
  CI failure), so an upstream change to the default `user_fields` must be mirrored there); the
  email stage's
  per-send uuid4-embedding flow-token identifiers must stay per-send (a regression to a shared
  identifier would make concurrent enrollment/login-verification links clobber each other);
  the prompt serializer admitting only declared fields plus `user_write`'s `groups`/`pk` deny
  and unknown-key discard are the enrollment write-safety boundary (re-verify on bump, the #170
  shape); and identification resolves duplicate emails first-match (accounts registered here
  always have a unique username to identify by — re-check if `user_fields` ever changes). The
  **admin client's `iss`/`aud` override (#456, §3.1)** rides two internals, checked at 2026.11.1: a scope
  mapping's returned claims are merged **over** the token's built-in fields (`IDToken.to_dict`'s
  `id_dict.update(claims)`, no reserved-claim guard) and `get_claims` only evaluates mappings whose
  `scope_name` is in the requested scopes (the override rides `openid`). A bump that adds a
  reserved-claim guard, stops overriding `iss`/`aud` from claims, or changes the scope-gating would
  break admin-token acceptance (the services would see the admin app's own issuer/audience). The
  live pin is the helm-e2e **admin-token claim-shape** e2e (#460,
  `client/e2e/tests/admin-token.spec.ts`): it drives a real admin login and asserts the minted
  ACCESS token's `iss` == the beekeepingit issuer and `aud` contains BOTH `beekeepingit-admin` and
  `beekeepingit-pwa`, so such a bump goes red in CI instead of as a silent prod 401. A companion
  static guard (`scripts/check-admin-audience-mapping.sh`, run by `task repo:lint` in CI) asserts
  the `scope-admin-audience` mapping is attached to ONLY `provider-beekeepingit-admin`, so a future PR
  can't silently widen which clients the services accept. It also makes the **shared signing key load-bearing**: the
  admin provider signs with the same `authentik Self-signed Certificate` as the pwa, so its
  forged-issuer token validates against the JWKS the beekeepingit discovery advertises — giving the
  admin provider its own signing cert (a routine-looking ops change) would silently 401 every admin
  login. Keep the two providers' `signing_key` shared. The **`platform_operator` claim (#465, §3.2)**
  rides the same scope-gating internal plus authentik's `User.all_groups()` membership accessor (with
  a fallback to the raw `ak_groups` M2M if a bump renames it) — a bump that changes either would drop
  the claim, which is fail-closed (the platform tier denies) but locks the platform admin out, so it
  must go red in CI: the live pin is the same `admin-token.spec.ts` (operator ⇒ `true`, non-operator
  ⇒ `false`, and a PWA token never carries it), and the static pin is
  `scripts/check-platform-operator-mapping.sh` (`task repo:lint`).
- **Two-step verification (#896, #964, [auth.md §8.28](auth.md))** rests on these, all checked at
  2026.11.1: the names of the three set-up flows and stages; `auth_method_args.mfa_devices` in the
  flow plan; the session keys `totp_device`, `static_device` and `static_device_tokens`, which the
  set-up stages read whoever is asking; a binding's policies running on every request, and a stage
  picked inside a validation stage running with none; the static set-up stage never checking for
  codes already held; a typed code being tried on the codes first; the set-up flows having no
  `pending_user` when opened by their address; the account page's `/if/user/settings/credentials`
  and its _Enroll_ menu (the app's hint names them); and no email, SMS or Duo set-up stage shipping
  enabled. The sign-in pages test and `two-step.spec.ts` go red on most of these.
- **Upstream federation (#363, [auth.md §8.13](auth.md)) and account linking (#364,
  [auth.md §8.14](auth.md))** add the following to the watch-list, all pinned to
  authentik **2026.11.1** and all
  re-checkable on a version bump:
  - **`BlueprintEntry.conditions` skip validation entirely** (`Importer._validate_single` returns
    before the serializer runs). That is what lets the Google source entry — whose serializer
    performs **live outbound HTTP to `accounts.google.com`** — be absent from a credential-less
    cluster without invalidating the whole blueprint. If conditions ever started evaluating after
    validation, dev/CI bring-up would begin depending on Google's reachability. Static pin:
    `scripts/check-federation-source-posture.sh` (`task repo:lint`) asserts every source entry is
    conditions-gated.
  - **`!Env` must always carry a default** (`!Env [VAR, ""]`, never `!Env [VAR]`). The tag's
    constructor reads `node.value[1]` unconditionally for a sequence node, so the one-element
    spelling raises `IndexError` **while the file is being parsed** — which kills
    `blueprints_discovery` for the **whole file**: no `BlueprintInstance` row is created at all,
    so nothing reports the file as invalid and the only symptom is OIDC discovery 404ing forever
    (the PR #414 shape, reached by a different route). A structural YAML parse does **not** catch
    it, because the tag constructors only run inside authentik. Static pin:
    `scripts/check-federation-source-posture.sh` fails on any single-element `!Env`.
  - **Google's source type drops `verified_email` from the BASE PROPERTIES** — but not from the
    payload. `get_base_user_properties` returns only `email`/`name`, which is why no `email_*`
    matching mode may ever be used; the raw userinfo, which **does** carry `verified_email`, is
    handed to property mappings as `info`. That is what #364 reads
    ([auth.md §8.14](auth.md)). Two things must hold on a bump: `GoogleType.profile_url` stays
    `https://www.googleapis.com/oauth2/v1/userinfo` (the endpoint that returns
    `verified_email`; `GoogleType` is not `urls_customizable`, so nothing in the blueprint can
    compensate if upstream repoints it), and `SourceMapper.build_object_properties` keeps passing
    the raw `info` through to mappings. If either changed, every Google login would be **denied**
    — visibly broken, not silently permissive — and the fix belongs in the resolver, not in a
    matching mode. Same static pin.
  - **Account linking (#364, [auth.md §8.14](auth.md))** rides four more internals (checked at 2026.11.1), all in
    `authentik/core/sources/matcher.py` + `mapper.py`:
    (a) `SourceMatcher.get_action` checks the existing `(source, identifier)` connection **first**,
    before any property — that is the subject match;
    (b) with a non-`identifier` mode, an **empty/absent** matchable property yields `Action.DENY` —
    the fail-closed hinge the whole resolver hangs on — while a **present but unmatched** value
    yields `Action.ENROLL`, which is how #365's generated-username branch opens registration
    without ever letting the upstream pick an account;
    (c) `matching_objects.first()` is used unguarded, which is why the mode must be
    `username_link` (the only **unique** matchable property) and never `email_link` — this
    deployment allows duplicate emails by design;
    (d) `build_object_properties` merges mapping results **over** the base properties (mappings
    ordered by **name**) and then drops `None`-valued keys (`delete_none_values`), which is how the
    resolver both steers and withholds. A bump changing any of these must go red: the live pin is
    `infra/ci/authentik-federation-probe.py` (run by `helm-e2e.yml`), which drives the real
    `SourceFlowManager` through the verified/unverified/history/ambiguous/superuser cases; the
    static pin is `scripts/check-federation-source-posture.sh` (`task repo:lint`), which asserts
    `username_link` **and** that the resolver mapping is attached by `!KeyOf` and is the source's
    only one.
  - **A null FK's loudness is the SERIALIZER's choice, not the model's** (#599,
    [auth.md §8.17](auth.md)). All three of the providers' cross-file references are `null=True` on
    the model, but `OAuth2ProviderSerializer` has `authorization_flow`/`invalidation_flow`
    `required=True, allow_null=False` and `signing_key` `required=False, allow_null=True` — so only
    `signing_key` could be silently nulled by an `!Find` that lost its race (no RS256 key → HS256
    fallback → **empty JWKS**). All three are now reached by `!KeyOf` at identifiers-only pin
    entries, whose lack of `attrs` is what makes a missing target raise. **Two** upstream properties
    must hold on a bump, not one: that nullability table (a relaxation on either flow would make the
    old spelling silent again), **and** that an identifiers-only create still cannot validate — i.e.
    `FlowSerializer` still requires `name`/`title`/`designation` and `CertificateKeyPairSerializer`
    still requires `certificate_data`. If either serializer started defaulting those, a pin would
    _invent_ the object instead of raising: a stage-less authorization flow (which authentik
    auto-completes — a silent consent skip) or a keypair with no key. Static
    pin: `scripts/check-federation-source-posture.sh`; live pin:
    `infra/ci/authentik-federation-probe.py`, which also asserts both providers advertise the **same
    `kid`** — the shared-signing-key property this section calls load-bearing, now structural
    (one pin entry) rather than two lookups agreeing.
  - **The linked-sign-in-method mail** (#563, [auth.md §8.25](auth.md)) rides the `source_linked`
    event (raised by `PostSourceStage` and `handle_existing_link`), its `context.source.name`, and
    `ak_send_email` inside a notification rule's policy. The federation probe goes red if any
    of them changes.
  - **`attributes.known_emails`** is the per-account known-email history (#364). Its **only** writer
    is the `beekeepingit-mark-email-verified` expression policy (#361's stamp, same restored
    flow-token gate); entries are lowercase by construction because the resolver's JSONB `@>`
    lookup is **case-sensitive**. Anything that seeds this attribute by hand must lowercase it.
  - **The `beekeepingit_idp` hint chain** depends on `SESSION_KEY_GET`/`NEXT_ARG_NAME` still being
    how `FlowExecutorView` stores the pending authorize request, and on `xak-flow-redirect` still
    auto-following. A bump that changes either degrades "Continue with Google" to a plain login —
    silently. Live pin: `client/e2e/tests/federation.spec.ts` (one-hop reach + the negative case
    that a plain password login is **not** hijacked by the redirect stage bound into the default
    authentication flow).
  - **The source button's accessible name is a localized template** (`Continue with {name}`,
    msgid `seb6ab868740e4e36`), currently **untranslated** in the shipped `pt-BR` catalog. A text
    selector would therefore pass today for the wrong reason; the e2e pins the locale-independent
    `button[name^="source-"]` attribute instead. Re-check if authentik ever ships a `pt-PT` web
    catalog (that is also what [#1083](https://github.com/TiagoJVO/beekeepingit/issues/1083) tracks).
- **CI** — `helm-e2e`: timeout 20→30m, install `--timeout` →15m, apply the Authentik `HelmRelease`
  - `rollout status` before `helm test`; `helm test` hook curls `/-/health/ready/`. `helm-ci`: swap
    the `codecentric` repo add for the `authentik` repo where a lint/template needs it.

## 9. Cluster access during implementation (coordinator semaphore)

The shared **local dev cluster is a single-writer resource**. Any live-cluster op (`kubectl apply`,
`helm upgrade/install/test`, `flux reconcile`, `k3d` up/down, live Playwright e2e) runs **only**
under the coordinator-held token: agent sends **`CLUSTER-REQUEST`** (purpose + est. duration) and
pauses → coordinator green-lights **one at a time** → agent sends **`CLUSTER-RELEASED`** on
finish/fail. Offline work (code, `helm template`/`lint`, Go testcontainer integration tests, Flutter
unit tests, docs, backlog) needs **no** token.

## 10. Workstream ownership & final gate

| WS                   | Owns                                                    | Touches cluster    |
| -------------------- | ------------------------------------------------------- | ------------------ |
| **A — Infra/Deploy** | `infra/**`, `.github/workflows/helm-*.yml`              | ✅ (semaphore)     |
| **B — Backend**      | `services/**`                                           | ❌                 |
| **C — Client**       | `client/**`                                             | e2e ✅ (semaphore) |
| **D — Docs**         | `docs/**`, `README.md`, `CLAUDE.md`, requirements sweep | ❌                 |
| **E — Backlog**      | GitHub Issues + the session ledger (coordinator-run)    | ❌                 |

Shared files are single-owner to avoid conflicts: `README.md`/`CLAUDE.md`/all `docs/**` → **WS-D**;
the session ledger + GitHub → **WS-E/coordinator**. **Final gate:** `grep -ri keycloak` == 0.
