# Authentication, Authorization & Offline Login

> **Status:** High-Level Design (HLD) for v1 — the target the M0 build realizes; refined toward
> as-built as services land. Builds on
> [service-decomposition.md](service-decomposition.md), [data-model.md](data-model.md) and
> [api-contracts.md](api-contracts.md). Intent lives in [../../requirements/](../../requirements/).

**Issue:** #109 · **Epic:** #103 (EPIC-DESIGN) · **Milestone:** M0
**Requirements:** NFR-SEC-1, NFR-ROL-1, NFR-ROL-2, FR-TEN-1, FR-TEN-2, FR-ONB-1/2/3, FR-OF-1, NFR-AI-4
**Decisions:** [D-7](../../requirements/decisions.md#d-7) (Authentik, IdP-agnostic OIDC boundary),
[D-3](../../requirements/decisions.md) (org creator = admin, invite by email),
[D-5](../../requirements/decisions.md) (Flutter/Go/React), [D-10](../../requirements/decisions.md) (PWA-first),
[D-32](../../requirements/decisions.md) (two administration tiers — §5.3; platform tier **claim built (#465), authorization built (#466, ADR-0021)**, EPIC-18 #463)
**Resolves:** [Q-AUTH](../../requirements/open-questions.md), [Q-ROLE](../../requirements/open-questions.md)
**Depends on:** #104, #105, #108 · **ADR:** [0004-authn-authz](../adr/0004-authn-authz.md),
[0016-replace-keycloak-with-authentik](../adr/0016-replace-keycloak-with-authentik.md)
**Frozen integration contract:** [oidc-integration.md](oidc-integration.md) — the exact issuer,
discovery, `sub`/`aud`, endpoints, blueprint and naming every workstream builds against. This
document is the **provider-neutral design model**; that one pins the **Authentik** values.

---

## 1. Scope

How a user **proves who they are** (authentication) and **what they may do** (authorization) in
v1, plus **offline login**. Concretely, this document specifies:

- the **OIDC provider** (an Authentik application + OAuth2 provider, D-7) and its role model
  (NFR-ROL) — held behind an **IdP-agnostic boundary**: the app depends only on standard OIDC
  (discovery + JWKS + standard claims), so the provider is a **swappable deployment detail**
  ([ADR-0016](../adr/0016-replace-keycloak-with-authentik.md), [oidc-integration.md §1](oidc-integration.md));
- **JWT validation via JWKS** in the shared Go middleware (the authN every service runs);
- the **app-layer, org-scoped authorization** model — membership + resource ownership (FR-TEN) —
  that sits **on top of** the IdP's coarse identity, and **how `organization_id` is derived from the
  token + membership** (the hand-off [ADR-0002](../adr/0002-multi-tenancy.md) and
  [data-model.md §5](data-model.md#5-multi-tenancy-model-fr-ten) defer here);
- **offline-login** token/JWKS caching and the **grace window** (D-7) — a **native-phase** concern
  (D-10), designed now so the architecture everyone depends on is settled;
- the lifecycle pieces that close **Q-AUTH**: email verification, password reset, token lifetimes.

It **does not** build anything — physical provider config, the middleware code, and tests are built in
**EPIC-00 / EPIC-01** ([#24](https://github.com/TiagoJVO/beekeepingit/issues/24),
[#28](https://github.com/TiagoJVO/beekeepingit/issues/28),
[#30](https://github.com/TiagoJVO/beekeepingit/issues/30)) and **EPIC-14**
([#15](https://github.com/TiagoJVO/beekeepingit/issues/15), secrets + SMTP). This design **de-risks**
the authZ middleware every domain service depends on.

> **Provider swap (Keycloak → Authentik).** This design was originally written against Keycloak;
> [D-7](../../requirements/decisions.md#d-7) was revised to **Authentik** behind the same
> provider-agnostic OIDC boundary ([ADR-0016](../adr/0016-replace-keycloak-with-authentik.md)). The
> two-layer authZ + offline model below is **unchanged** — it never depended on the provider. Only
> the concretes moved: a Keycloak _realm_ → an **Authentik application + OAuth2 provider** provisioned
> by a **blueprint**; the `keycloak_sub` projection column → **`oidc_sub`**; logout from a
> refresh-token POST → a **front-channel `end_session` redirect**. The exact fixed values live in the
> frozen [oidc-integration.md](oidc-integration.md); this document describes the model neutrally and
> notes the Authentik specifics inline.

---

## 2. The two-layer model at a glance

Authentication and authorization are **deliberately split** across two systems of record, so each
concern is owned where it belongs:

| Layer                  | Question                                                      | System of record                            | Mechanism                                                                                 |
| ---------------------- | ------------------------------------------------------------- | ------------------------------------------- | ----------------------------------------------------------------------------------------- |
| **AuthN** (identity)   | _Is this a valid, authenticated user?_                        | **OIDC provider** (Authentik, D-7)          | OIDC login → signed **JWT**; services verify it via **JWKS**                              |
| **AuthZ** (org-scoped) | _In which org, with what role, may they touch this resource?_ | **`organizations` service** (`memberships`) | **App-layer** check on every request — derive `organization_id` + role, scope every query |

**Why split it:** an IdP's global roles/groups are **global to a user**, but our access rules are
**per-organization** (a person can be **admin of org A and a plain user of org B** in the multi-org
future, Context [C-1](../../requirements/context.md#c-1--single-organization-now-multi-organization-later)).
Org **membership and resource ownership are domain data** owned by the `organizations` service
([service-decomposition.md §3](service-decomposition.md#3-bounded-contexts--services)) and change
often (invite/remove/promote). Encoding them in the IdP would couple the domain to the provider and go
**stale** against cached/offline tokens. So the IdP does **authN + identity (+ a coarse global
marker)**; the **org-scoped role and tenancy** are resolved in the app from the database — exactly
D-7's _"app-level org-scoped authorization layered on top (FR-TEN)."_

This authZ layer is **the producer of the `organization_id`** that the whole multi-tenancy model
([ADR-0002](../adr/0002-multi-tenancy.md)) consumes: _layer 1 app-scoping_, _layer 2 optional RLS_,
and the _org-scoped sync slice_ all key off the `organization_id` resolved here.

---

## 3. OIDC provider — application, client & roles (D-7, NFR-ROL)

> The concrete values below (issuer, client id, blueprint) are **fixed in the contract**,
> [oidc-integration.md §3–§5](oidc-integration.md#3-provider-authentik-application--oauth2-provider).
> This section explains the **model**; that one is authoritative for the exact strings.

### 3.1 Application & realm-equivalent

The provider is **[Authentik](https://goauthentik.io/)** (D-7), self-hosted on the k8s cluster
([subchart `authentik`](service-decomposition.md#7-single-cluster-topology--helm-subchart-list-nfr-arc-3--d-6)).
Its unit of tenancy is an **application** (slug **`beekeepingit`**) fronting an **OAuth2 provider** —
the analogue of a Keycloak _realm + client_. It serves **all** end users and is **social/SSO-ready
later** (add federation sources without touching services, since services only ever see standard OIDC
tokens) — **now exercised**: #363 added Google as a federation source with **zero** service or token
changes (§8.13). The provider is provisioned declaratively by a **blueprint** (the analogue of a Keycloak
realm import — see §8.5, [oidc-integration.md §8](oidc-integration.md#8-deployment-infra)).
Provider config (login/branding flows, password policy, token lifetimes, SMTP) beyond that blueprint
is managed as infrastructure in **EPIC-14** ([#15](https://github.com/TiagoJVO/beekeepingit/issues/15));
no provider secrets live in the repo (NFR-SEC, EPIC-14).

### 3.2 Clients

| Client               | Type                   | Flow                          | Used by                                                                                                                                                                                          |
| -------------------- | ---------------------- | ----------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| `beekeepingit-pwa`   | **public** (no secret) | **Authorization Code + PKCE** | Flutter **PWA** now, native app later — same flow (`openid_client` core on web, `flutter_appauth` on native, per [tech-stack.md](../../requirements/tech-stack.md#client--flutter-webpwa-first)) |
| `beekeepingit-admin` | **public** (no secret) | **Authorization Code + PKCE** | React **Admin App** (online-only, NFR-ROL-2)                                                                                                                                                     |

The provider client id the services expect is **`beekeepingit-pwa`** — Authentik's default `aud`
is the client id, so `OIDC_AUDIENCE=beekeepingit-pwa` ([oidc-integration.md §4](oidc-integration.md#4-subject--audience--the-two-claim-decisions)).
The **`beekeepingit-admin`** client is provisioned as its own provider/application (#456); a
claim-override scope mapping rewrites its tokens' `iss`/`aud` to the same beekeepingit issuer +
`beekeepingit-pwa` audience, so the services accept admin tokens **without** any per-client change
([oidc-integration.md §3.1](oidc-integration.md#3-provider-authentik-application--oauth2-provider)).

**Domain services are OAuth2 _resource servers_, not login clients** — they **validate** bearer
tokens (§4) and never initiate a login. A **confidential service-account client** would be introduced
**only** where a service must call the provider's **admin API** (e.g. `organizations` triggering a
provider-side invite email, if we ever choose the IdP over our own SMTP for invitations — otherwise not
needed). Public clients + PKCE (no embedded secret) is the correct choice for a SPA/PWA and a mobile
app, where a client secret cannot be kept confidential.

### 3.3 Roles — coarse in the IdP, org-scoped in the app (+ a platform tier)

> **Key decision.** The IdP carries only a **coarse, global** marker; the **admin/user distinction
> that matters is per-organization** and lives in `organizations.memberships.role`, **not** in the
> token. See [ADR-0004](../adr/0004-authn-authz.md). The **platform tier** below
> ([D-32](../../requirements/decisions.md) — EPIC-18
> [#463](https://github.com/TiagoJVO/beekeepingit/issues/463)) is the one authority that _does_
> come from the IdP; it sits **above** membership and does not change the membership role model.
> Its token claim ships in [#465](https://github.com/TiagoJVO/beekeepingit/issues/465); the
> services that **act** on it are [#466](https://github.com/TiagoJVO/beekeepingit/issues/466).

- **IdP groups/roles** are kept minimal: every end user is simply an **authenticated user**. A
  **`platform-operator`** — an Authentik **group** (not a realm role, not a membership role) — is
  declared in the blueprint; in dev/CI the seed user `test.operator@…` is a member, and it is also the **ops/infra marker** (managing the IdP/cluster). The group exists in
  every environment, and every environment starts with one member (#899): the account
  `platform-operator`, created once by the blueprint with a password of its own — see
  [the platform operator account](../../infra/README.md#the-platform-operator-account-899).
  - **Built (#465):** it is the **platform tier's** source of authority
    ([D-32](../../requirements/decisions.md), §5.3.2) — surfaced as the verified
    **`platform_operator`** claim on **admin-app** tokens only
    ([oidc-integration.md §3.2](oidc-integration.md#32-platform-operator-claim-platform_operator-465--epic-18-463)).
    The claim is minted from real IdP group membership and can neither be requested nor injected
    by a client; it is **never** emitted for `beekeepingit-pwa`.
  - **Built (#466, [ADR-0021](../adr/0021-platform-operator-tenancy-carve-out.md)):** the
    `organizations` service's authorization path that **reads** the claim and carves out the
    tenancy rule for seven existing routes (get/update organization, list/remove members, change
    role, member names, create invitation) — `requirePlatformOperatorOrOrgAdmin`/`requirePlatformOperatorOrOrgMember`, additive to
    the pre-existing `requireOrgMember`/`requireOrgAdmin` chokepoint. A caller without the claim is
    unaffected (same 404-not-403, proven by regression tests run unmodified).
  - The group **never** participates in the org-scoped `admin`/`user` decision below, and the
    **PWA**'s authZ path never reads it.
- **The application role `admin` / `user` (NFR-ROL-1) is the _membership_ role** — a property of the
  **(user, organization)** pair in `organizations.memberships` (see
  [data-model.md §3](data-model.md#3-entityrelationship-model)). It is **resolved per request**
  against the **active organization** (§5), never read from the token.
- **Role management (NFR-ROL-1 "assign roles to users")** is therefore **membership management** in
  the **`organizations` service**, surfaced in the **Admin App** (NFR-ROL-2) — not IdP
  role/group assignment for end users. (The IdP's own group admin is an ops/console task.)

This satisfies NFR-ROL-1 ("every user has a role; roles `admin`/`user`; manage role assignment")
while keeping the **org-scoped** semantics FR-TEN needs. NFR-ROL-1's "more roles may exist later"
hook is **now in use**: [D-32](../../requirements/decisions.md) spends it on the **platform tier**
above — a tier, not a third membership role — so the membership enum stays `admin`/`user` and authN
is unchanged. Further expansion (extra membership roles, or ReBAC — §5.5) remains open on the same
hook.

### 3.4 Token & claims

Services consume the **access token** (JWT, **RS256**). We rely on **standard OIDC claims** and
**deliberately keep org/role _out_ of the token**:

| Claim                                          | Use                                                                                                                                                                                                                                                                                                                                                                                                                            |
| ---------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| `sub`                                          | OIDC subject → maps to `identity.users.oidc_sub` ([data-model.md](data-model.md#3-entityrelationship-model)) — the stable user identity. Set via Authentik `sub_mode: user_upn` = an **app-assigned UUID** (contract §4)                                                                                                                                                                                                       |
| `email`, `email_verified`                      | profile (FR-ONB-1); gate on verification if required (`email_verified` caveat below)                                                                                                                                                                                                                                                                                                                                           |
| `preferred_username`, `name`, `groups`         | profile / i18n (EN-PT, NFR-I18N); `groups` carries the `platform-operator` marker but is **informational only** — it is emitted on **both** clients, so services must **never** authorize on it (§3.3)                                                                                                                                                                                                                         |
| `platform_operator`                            | **Admin-client tokens only** (#465): verified `platform-operator` membership as a boolean — the platform tier's authority ([oidc-integration.md §3.2](oidc-integration.md#32-platform-operator-claim-platform_operator-465--epic-18-463)). Absent ⇒ **false**. Emitted, and **read** by the `organizations` service on its platform-path-enabled routes (#466, [ADR-0021](../adr/0021-platform-operator-tenancy-carve-out.md)) |
| `iss`, `aud`/`azp`, `exp`, `nbf`, `iat`, `kid` | validation inputs (§4)                                                                                                                                                                                                                                                                                                                                                                                                         |

**Why no `organization_id` / org-role claim:** membership is **domain data that changes** and a token
is **long-ish lived and cached offline** — an embedded org/role would go **stale** (e.g. a removed
member would keep access until token expiry). The **active org is also a per-request choice** in the
multi-org future. So the app resolves org + role from the **database** on each request (§5), keeping
the `organizations` service authoritative. _(Alternative — an IdP protocol/property mapper that injects
memberships — is weighed and rejected in [ADR-0004](../adr/0004-authn-authz.md).)_

> **`sub` is provider-neutral, UUID-backed.** The app treats `sub` as an opaque stable identifier.
> Under Authentik it is set to each user's `attributes.upn` (an app-assigned UUID), which keeps it
> **stable, immutable, non-PII and reproducible** for the dev/CI seed — the reasoning and the seed
> value are pinned in [oidc-integration.md §4](oidc-integration.md#4-subject--audience--the-two-claim-decisions).
> `family_name`/`locale` are **absent** by default; the app collects profile (name/locale) during
> onboarding (FR-ONB-1) rather than depending on IdP profile claims.

---

## 4. AuthN — JWT validation via JWKS in the shared Go middleware

Every domain service is an **OAuth2 resource server** and validates the bearer token on **every**
request, in the **shared service-template middleware** (so validation is identical everywhere — the
template mandated by [coding-standards](../../.claude/rules/coding-standards.md)). Validation uses
`coreos/go-oidc` over the provider's **OIDC discovery document**
(`/.well-known/openid-configuration` → the `jwks_uri` it advertises), per
[tech-stack.md](../../requirements/tech-stack.md#backend--go-microservices). Nothing in the
middleware is provider-specific — no vendor URL scheme is hard-coded; endpoints are **read from
discovery** ([oidc-integration.md §1, §6](oidc-integration.md#6-backend-contract-go-services)).

**On each request the middleware checks:**

1. **Signature** — RS256 against the provider **JWKS**; keys are **cached** and refreshed periodically
   and **on an unknown `kid`** (so IdP **key rotation** is handled without downtime). The cached
   JWKS is also what makes **offline validation** possible (§7).
2. **Issuer** (`iss` = the provider's issuer URL), **audience** (`aud`/`azp` = the expected client
   `beekeepingit-pwa`), and **time** (`exp`/`nbf`/`iat` within skew).
3. **Required claims present** (`sub` at minimum); optionally **`email_verified`** where a flow
   demands it.

**Internal-discovery / external-issuer split.** A browser token's `iss` is the **external** auth-host
URL, which services can't reach in-cluster over HTTPS. So each service **fetches discovery from the
internal `authentik-server` Service** (plain HTTP, no forwarding headers) — Authentik **derives the
issuer from the request host**, so the internal fetch yields an **internal `jwks_uri`** (reachable
in-cluster) while the token's **external `iss` is still trusted**, bridged by go-oidc's
`InsecureIssuerURLContext`. This is the same split Keycloak needed, but **without any `KC_HOSTNAME`-style
config** — Authentik's request-host issuer removes the extra knob (env: `OIDC_ISSUER_URL` external,
`OIDC_DISCOVERY_URL` internal; [oidc-integration.md §6](oidc-integration.md#6-backend-contract-go-services)).

On success it builds a **security context** (`sub`, `user_id`, email, raw claims) and passes it to
the **authZ** stage (§5). On failure → **401 Unauthorized**.

**Edge + per-service (defense in depth).** The **gateway** may validate the JWT at the edge (fail
fast, NFR-ARC), but **each service still validates** — services **do not trust** the network or the
edge alone (zero-trust between services). This finalizes the "JWT validation at the edge and/or per
service" left open in
[service-decomposition.md §6](service-decomposition.md#6-c4-view--level-2-container).

```mermaid
sequenceDiagram
    actor U as Beekeeper
    participant C as Flutter PWA
    participant KC as Authentik (OIDC IdP)
    participant GW as API Gateway
    participant S as Domain service (Go)
    participant DB as Postgres

    U->>C: open app
    C->>KC: Authorization Code + PKCE (redirect)
    KC-->>C: ID + access + refresh tokens (JWT)
    Note over C: cache tokens (incl. id_token) in secure storage
    C->>GW: REST + Bearer access token
    GW->>S: forward (optional edge JWT check)
    S->>KC: fetch discovery + JWKS (internal Service; refetch on new kid)
    S->>S: verify JWT — sig / iss / aud / exp → sub
    S->>DB: resolve membership (sub → user) → org_id + role
    alt no org membership
        S-->>C: 403 Forbidden
    else member
        Note over S: org_id + role in request context
        S->>DB: org-scoped query (organization_id = org_id)
        S-->>C: 200 (or 404 if target is outside the org)
    end
```

---

## 5. AuthZ — app-layer, org-scoped authorization (FR-TEN)

This is the layer **beyond the IdP's coarse identity** that the issue calls for. It runs **after** a
valid token (§4) and decides org scope, role, and resource access.

### 5.1 Deriving `organization_id` from token + membership

This is the precise mechanism that [ADR-0002](../adr/0002-multi-tenancy.md#follow-ups) and
[data-model.md §5](data-model.md#5-multi-tenancy-model-fr-ten) defer to #109. It also honors the
contract rule that **tenancy is derived server-side, never a client parameter**
([api-contracts.md §9](api-contracts.md#9-auth--tenancy-in-the-contract-d-7-adr-0002)):

1. **Token → user.** The verified `sub` maps to `identity.users` (by `oidc_sub`) → `user_id`.
2. **Resolve the org from membership — server-side.** The caller's `organization_id` is **never a
   client parameter** (not a header, query, or body field). In v1 each user belongs to a **single
   organization** (C-1), so `organizations.memberships` resolves it unambiguously. The one place an
   org id appears in a URL is an org-**management** resource (`/organizations/{orgId}/…`), where the
   service **asserts `{orgId}` matches the caller's membership** — the path never _widens_ scope
   ([api-contracts.md §9](api-contracts.md#9-auth--tenancy-in-the-contract-d-7-adr-0002)). Multi-org
   "active org" selection is a deferred future concern and will still derive scope from membership,
   not a trusted client claim.
3. **Look up membership** for **(`user_id`, `status = active`)** → the authoritative
   **`organization_id`** and **role** (`admin`/`user`). A caller with **no active membership → 403**
   (logged, per [#28](https://github.com/TiagoJVO/beekeepingit/issues/28)); a resource **outside the
   caller's org → 404** (not 403) so the API never confirms its existence (api-contracts.md §9).
4. **Inject org context.** `organization_id` + `role` go into the request context; the **typed query
   layer scopes every query** by `organization_id` (ADR-0002 **layer 1**), optionally setting
   `app.current_org` for **RLS** (ADR-0002 **layer 2**). A query without an org filter is a bug.

Membership resolution is a hot path → **cache** it briefly (short TTL, per-instance) keyed by
(`user_id`, `organization_id`); invalidate on membership change. Whether services call the
`organizations` service or read a replicated membership projection is an
[#108](https://github.com/TiagoJVO/beekeepingit/issues/108)/`#28` build detail — the **rule** (active
membership ⇒ org + role) is fixed here.

A request can name the organization it was made for (`X-Expected-Organization`, offline uploads,
[sync.md](sync.md) §6.2). A cached answer that disagrees is resolved again before the request is
refused with `409` `organization.mismatch`, and the sync service caches nothing (#1124). The header
is never where the organization comes from.

#### Internal endpoints: why they trust their caller (#280)

Services call each other on `/internal/*`. The lookups, identity's `/internal/users/*` and
organizations' `/internal/memberships/active`, take the identifier from the caller and do not compare
it with the token's own user. `/internal` also exists on apiaries, activities, journeys and todos
(sync write-back, and activities' validate), where the organization still comes from the token. Two
controls guard them, and for now they are judged enough:

- **A valid user token**, forwarded by the calling service. The one exception is sync's
  `/internal/sync/jwks.json`, which holds public keys only.
- **The network.** The gateway routes only `/v1/*` to a service, and `charts/networkpolicy` denies
  all traffic by default and names the pods that may reach each service. `helm-ci.yml` fails a render
  that changes either one without changing its list.

What this does not cover:

- A compromised pod on a service's list that holds any valid token can look up any user and any
  user's membership. There is no service-to-service credential.
- That includes the address stored for any user id (`/internal/users/by-id/{id}/email`, #970).
- Every pod in the gateway's namespace can reach the services' pods, so only the routes keep
  `/internal` closed to the internet.
- All of it depends on the cluster enforcing network policies.

### 5.2 The authorization pipeline

```mermaid
graph TD
    A["Request + Bearer token"] --> B{"Valid JWT?<br/>sig · iss · aud · exp (JWKS)"}
    B -- no --> R1["401 Unauthorized"]
    B -- yes --> C["sub → identity.users → user_id"]
    C --> D["Resolve caller's org + role<br/>from membership (server-side)"]
    D --> E{"Active membership?"}
    E -- no --> R2["403 Forbidden (logged)"]
    E -- yes --> F["org_id + role → context;<br/>scope every query"]
    F --> G{"Target resource<br/>in caller's org?"}
    G -- no --> R3["404 Not Found<br/>(scope hides it)"]
    G -- yes --> H{"Role permits action?<br/>admin-only vs shared CRUD"}
    H -- no --> R4["403 Forbidden"]
    H -- yes --> I["execute — org-scoped query<br/>(+ optional RLS)"]
```

### 5.3 Role capabilities — two administration tiers (resolves Q-ROLE)

Administration is **two-tier** ([D-32](../../requirements/decisions.md)). The tiers are distinct in
_who_ grants the authority and _how far_ it reaches:

| Tier                      | Authority comes from                                                            | Reaches                   | Status                                                                                                                                                                                                                                                                                                        |
| ------------------------- | ------------------------------------------------------------------------------- | ------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| **Organization** (§5.3.1) | the caller's **membership role** `admin` in `organizations.memberships` (D-3)   | that **one** organization | **Built** (EPIC-10)                                                                                                                                                                                                                                                                                           |
| **Platform** (§5.3.2)     | membership of the IdP **`platform-operator`** group, as a verified claim (§3.3) | **every** organization    | **Built:** seven existing organization-scoped routes (#466, #922, #1115, [ADR-0021](../adr/0021-platform-operator-tenancy-carve-out.md)), `GET /organizations` (list organizations, #467), and the cross-org membership lookup (#468) — EPIC-18 ([#463](https://github.com/TiagoJVO/beekeepingit/issues/463)) |

They are independent: a platform operator is **not** a member of the organizations it administers,
and an organization admin gains nothing outside its own org.

#### 5.3.1 Organization tier (built) — `admin` vs `user`

**`admin` is org-scoped** (D-3: the org creator is its first admin). Within an organization:

| Capability                                                               | `user` | `admin`            |
| ------------------------------------------------------------------------ | ------ | ------------------ |
| Full CRUD on **apiaries, activities, journeys, todos** (org-shared data) | ✓      | ✓                  |
| Use the **AI assistant**; view **history** (FR-HIS)                      | ✓      | ✓                  |
| Manage **members** — invite / remove (FR-ONB-3, D-3)                     | —      | ✓                  |
| Assign **membership roles** (promote/demote `admin`/`user`)              | —      | ✓                  |
| Edit **organization** settings; manage **invitations**                   | —      | ✓                  |
| Manage **quotas / rate-limits** (NFR-RL-1)                               | —      | ✓ _(deferred D-4)_ |

The **canonical management surface** is the **Admin App** (NFR-ROL-2, web, online-only); the
PWA/native client focuses on field features. **Admin-only operations are rejected for non-admins**
([#28](https://github.com/TiagoJVO/beekeepingit/issues/28) AC) — the **organizations** OpenAPI
contract already encodes this: `role` is the open enum `[admin, user]` and the member/invitation
endpoints are admin-only (`403` for a `user`), with `{orgId}` asserted against membership
([`organizations.openapi.yaml`](../../contracts/openapi/organizations.openapi.yaml)). **One deliberate
exception:** `GET .../members/names` — a least-privilege roster (`user_id` + display `name` only, no
role/status/email) — is readable by **any active member**, not just admins, because per-user
attribution (FR-TEN-2, [#44](https://github.com/TiagoJVO/beekeepingit/issues/44)) must resolve another
member's id to a real name and org data is shared across all members anyway; a non-member still gets
`404` (ADR-0002, never `403`), except a verified platform operator (§5.3.2,
[#922](https://github.com/TiagoJVO/beekeepingit/issues/922)).

#### 5.3.2 Platform tier (EPIC-18 #463 — authority minted, existing routes carved out, both new endpoints built)

> **Claim + enforcement built for this story's scope; one new endpoint now built too.** The
> **source of authority** shipped ([#465](https://github.com/TiagoJVO/beekeepingit/issues/465)): an
> admin-app token carries the verified **`platform_operator`** boolean, minted from real
> `platform-operator` group membership and never emitted for the PWA client
> ([oidc-integration.md §3.2](oidc-integration.md#32-platform-operator-claim-platform_operator-465--epic-18-463)).
> The **organizations service reads it**
> ([#466](https://github.com/TiagoJVO/beekeepingit/issues/466),
> [ADR-0021](../adr/0021-platform-operator-tenancy-carve-out.md)): a verified operator can reach
> `GET`/`PATCH /organizations/{orgId}`, `GET /organizations/{orgId}/members`, and
> `PATCH`/`DELETE /organizations/{orgId}/members/{userId}`, and
> `GET /organizations/{orgId}/members/names`
> ([#922](https://github.com/TiagoJVO/beekeepingit/issues/922)), and
> `POST /organizations/{orgId}/invitations`
> ([#1115](https://github.com/TiagoJVO/beekeepingit/issues/1115)) for an organization it does not belong
> to, additive to the pre-existing membership-derived path (unchanged for everyone else — proven by
> regression tests run unmodified). **Also built:** `GET /organizations`
> ([#467](https://github.com/TiagoJVO/beekeepingit/issues/467)) — a NEW endpoint with no `{orgId}`
> to carve an exception into, so it calls `isPlatformOperator` directly and rejects a non-operator
> with an ordinary **`403`** (not `404` — there is no specific organization's existence to hide
> here; ADR-0021's Follow-ups section). It lists every organization's `id`/`name`/`member_count`
> only — no member roster, no invitation data, nothing from inside any organization. **Also
> built:** the cross-org membership lookup,
> `GET /organizations/platform/memberships?email=|user_id=` ([#468](https://github.com/TiagoJVO/beekeepingit/issues/468))
> — the same `isPlatformOperator`/`403` pattern, returning organization id/name/role/status
> only, never credentials or IdP internals (D-7). **Also built:** the persisted,
> distinguishable history record ([#470](https://github.com/TiagoJVO/beekeepingit/issues/470)) —
> `organizations.audit_log.actor_scope`, derived from `AuthorizedVia` (ADR-0021's
> Follow-ups). The rest of this section records the **intended** model
> ([D-32](../../requirements/decisions.md)) so the org tier above is not read as the whole story.

A **platform operator** — a member of the IdP **`platform-operator`** group (§3.3), typically **not
a member of any organization** — administers the platform **across** organizations: list
organizations, look up their members, and manage membership roles, expanding to further
administration features later. The intended shape:

| Property            | Platform tier                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                       |
| ------------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Source of authority | IdP group membership, surfaced as the **verified `platform_operator` boolean** on **admin-app** tokens only (**built**, [#465](https://github.com/TiagoJVO/beekeepingit/issues/465); shape in [oidc-integration.md §3.2](oidc-integration.md#32-platform-operator-claim-platform_operator-465--epic-18-463)) — never client-asserted, never derived from org membership. **Authorize on that claim, never on the `groups` array** (§3.4): `groups` is emitted on the PWA client too                                                                                                                                                                                                                                                 |
| Scope               | **Built:** seven existing organization-scoped routes (get/update organization, list/remove members, change role, member names, create invitation) — carved out per endpoint, [#466](https://github.com/TiagoJVO/beekeepingit/issues/466)/[ADR-0021](../adr/0021-platform-operator-tenancy-carve-out.md) — `GET /organizations`, the list-all-organizations endpoint ([#467](https://github.com/TiagoJVO/beekeepingit/issues/467)) — and the cross-org membership lookup, `GET /organizations/platform/memberships` ([#468](https://github.com/TiagoJVO/beekeepingit/issues/468)) — all reusing the same `isPlatformOperator(r)` claim check and rejecting a non-operator with `403` (no `{orgId}` to hide) on the two new endpoints |
| May do              | Administer organizations, their members and their **membership roles** (the same `admin`/`user` model, applied on behalf of an org)                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                 |
| May **not** do      | Touch **accounts or credentials** — create/disable, password reset, MFA all stay at the IdP ([D-7](../../requirements/decisions.md#d-7--identity--auth-authentik-self-hosted-behind-a-provider-agnostic-oidc-boundary), unchanged)                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                  |
| Accountability      | Platform actions are recorded in history, attributed to the operator's own identity (not the target org's admin — proven by test); a persisted, **distinguishable** marker on the history row itself is [#470](https://github.com/TiagoJVO/beekeepingit/issues/470) (FR-HIS-1), **done** — `organizations.audit_log.actor_scope`, derived from `AuthorizedVia` (ADR-0021's Follow-ups)                                                                                                                                                                                                                                                                                                                                              |
| Tenancy risk        | ADR-0002 returns **`404`, never `403`**, across org boundaries. The operator carve-out is deliberate, **narrow, per-endpoint and test-proven** — a **non**-operator still gets `404` on every carved-out route (regression-tested, #466). Its ADR is [ADR-0021](../adr/0021-platform-operator-tenancy-carve-out.md)                                                                                                                                                                                                                                                                                                                                                                                                                 |

**The organization tier is unaffected** — customers keep self-service member management exactly as
EPIC-10 shipped. The platform tier sits **above** it.

_This resolves [Q-ROLE](../../requirements/open-questions.md): **two tiers** — org-scoped `admin`
membership (built) plus a cross-organization `platform-operator` (its token claim built in #465,
its services-side enforcement still #466). It **supersedes** the earlier answer that there is no
system-wide application admin ([D-32](../../requirements/decisions.md))._

### 5.4 Resource ownership (FR-TEN-2)

Isolation is at the **organization** level, not per user (Q-TEN, settled in
[FR-TEN-2](../../requirements/functional-requirements.md#tenancy--data-ownership-fr-ten)): **all
members share the org's data**. So a member may **edit another member's** apiary/activity — but every
change **records the actor** in history (FR-HIS-1), and each activity is still stamped with the
**performing user** (`activities.performed_by`). The org-scoping in §5.1 is itself the primary
ownership control: a resource from another org **isn't visible**, so cross-org access returns
**`404`** (not `403` — the API doesn't confirm the resource exists;
[api-contracts.md §9](api-contracts.md#9-auth--tenancy-in-the-contract-d-7-adr-0002)). A stricter
_per-record_ rule (e.g. only the performer or an admin may edit a given activity) is **not v1** but
fits this model as a future per-resource policy.

### 5.5 When app-layer scoping isn't enough (future)

If fine-grained **sharing** appears (e.g. sharing one apiary across orgs, per-resource ACLs,
relationship-based access), adopt a dedicated **ReBAC** service — **OpenFGA / Ory Keto** — already
flagged in [tech-stack.md](../../requirements/tech-stack.md#identity--authentik-behind-a-provider-agnostic-oidc-boundary).
It slots **after** authN as an extra authZ check; the org-scoping here remains the baseline. **Not
needed for v1.**

---

## 6. Offline login — token & JWKS caching + grace window (D-7)

> **Phase note (D-10).** Offline _data capture_ works in **every** phase via the replicated slice
> (§6.4). Offline **login** — opening the app with **no connectivity at all** — is a **native-phase**
> concern (the PWA still needs an online redirect for a _fresh_ login). Per the issue, it is
> **designed now** so the token/JWKS handling everyone builds on is settled.

### 6.1 PWA phase vs native phase

- **PWA (now):** login is an **OIDC redirect to the provider → online**. Once authenticated, the
  **refresh token** + replicated data let the app **work offline**, but a **cold first login** needs
  connectivity. Browser/PWA **token persistence** (IndexedDB/OPFS, weakest on iOS) is the risk to
  validate — tracked with **SP-1** PWA-persistence in
  [tech-stack.md](../../requirements/tech-stack.md#open-spikes).
- **Native (later):** full **offline login** via secure on-device token + JWKS caching, below.

### 6.2 What is cached, and where

On a successful **online** login the client caches, in **platform secure storage**
(Keychain / Keystore via `flutter_secure_storage`) — **never** plain local storage:

- the **refresh token**, current **access token**, and the **`id_token`** (needed as the
  `id_token_hint` for front-channel logout, §7);
- the **OIDC discovery document + JWKS** (the provider's **public** signing keys);
- the **user identity** (`sub`, profile, last-known **membership/role** for the active org).

### 6.3 Grace window & refresh

- **App open, online:** silently **refresh** the access token (refresh-token rotation) and re-pull
  **JWKS**. Normal path.
- **App open, offline:**
  - **valid (unexpired) access token** → use it;
  - **expired but within the offline grace window** → **validate the cached token's signature against
    the cached JWKS locally** and check the cached identity; treat the session as valid for
    **reads + local writes** (writes **queue** to the sync engine, D-6).
  - **grace window exceeded, or refresh token expired/revoked** → **require interactive online
    re-login**.
- **Grace window (proposed default ≈ 14–30 days, configurable).** Field trips can be long
  (FR-OF-1, FR-UX), so the window is generous, balanced against security; tune in **EPIC-14** with
  security review. **JWKS** is refreshed whenever online; offline, an old key keeps validating within
  the window (IdP signing keys rotate slowly — acceptable).

### 6.4 Offline ≠ a server-authorization bypass (the security rule)

The grace window is a **local UX affordance, not server authorization.** Queued offline writes are
**re-authorized by the server at sync time** against the **then-current** token + membership — the
**server stays authoritative** ([ADR-0002](../adr/0002-multi-tenancy.md); atomic write-back D-12,
[#106](https://github.com/TiagoJVO/beekeepingit/issues/106)). Consequences:

- **Revocation is eventual:** a removed/disabled member retains **local** access until the grace
  window lapses or they reconnect, but **gains nothing server-side** — the next sync re-checks
  membership and **rejects** unauthorized pushes (notify-and-fix, FR-OF-2). This trade-off is
  explicit and acceptable for a field-first app.
- Tokens live **only** in the secure enclave; a compromised device is the threat model EPIC-14 owns.
  (Today, ahead of that EPIC-14 hardening: the refresh/id token persist in browser `localStorage`,
  not yet a secure enclave — an accepted interim trade-off for the offline-first boot flow, #390,
  oidc-integration.md §7.)
- **The local-data replica is bounded separately from the token grace window:** losing org
  membership also **purges the on-device local store** (not just the cached token) at the next
  app start or reconnect — [sync.md §3.5](sync.md#35-local-data-lifecycle--purge-on-logout--membership-loss-125)
  (#125). The two mechanisms are independent: a token can still be within its grace window while
  the replicated data it would have unlocked is already gone.

### 6.5 Tenancy holds offline

Offline, the client reads its **replicated org slice**, which the sync engine already publishes
**org-scoped** (and user-scoped where activity ownership requires) — ADR-0002 **layer 3**. So **no
cross-org data is on the device** to begin with, and the **last-synced membership/role** governs the
offline UI; changes reconcile on the next sync. Tenancy is preserved **without** a server round-trip.

```mermaid
sequenceDiagram
    actor U as Beekeeper
    participant C as Flutter app (native)
    participant SS as Secure storage
    participant L as Local SQLite (org slice)

    U->>C: open app (offline)
    C->>SS: read cached access token + JWKS
    alt token valid OR within offline grace window
        C->>C: verify token signature vs cached JWKS; check identity
        C->>L: read replicated org-scoped slice
        C-->>U: app usable — reads + local writes
        Note over C,L: writes queue locally;<br/>server re-authorizes at next sync
    else grace window exceeded / refresh expired / revoked
        C-->>U: require online re-login
    end
```

---

## 7. Lifecycle details (closes Q-AUTH)

The remaining open items in [Q-AUTH](../../requirements/open-questions.md) (beyond the D-7 mechanism)
are settled by **using the provider's built-in flows** plus the token policy above — **no custom auth
build**. Under Authentik, **email verification + SMTP (#361, §8.10) and self-service registration
(#366, §8.11) are built**;
recovery/password-reset remains **provider flow config in EPIC-14**; the fixed contract values are in
[oidc-integration.md §5, §7](oidc-integration.md#7-client-contract-flutter-web-pwa):

| Item                          | Decision                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                            |
| ----------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| **Email verification**        | **Built (#361, §8.10):** a login-time **email stage** in the authentication flow gates unverified, non-superuser users on an emailed one-time link; completion stamps the `email_verified` user attribute, and a **custom scope mapping** emits that genuine state as the `email_verified` claim (replacing the built-in's hardcoded constant — `true` before Authentik 2025.10, `false` since, either way cosmetic). SMTP is wired via `AUTHENTIK_EMAIL__*` (dev/CI: the Mailpit sink; prod: a real relay, credentials as infra config). App flows gate on `email_verified` (§3.4) — it now means something.                                                                                                                                                                                                                                                                                                                                                       |
| **Password reset**            | **Built (#883, §8.24):** an Authentik **recovery flow**, "Forgot password?" on the sign-in page: an emailed one-time link, a new password, then sign-in. Signed out only. Changing a password while signed in asks for the current one (#947, §8.11).                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                               |
| **Registration**              | **Built (#366, §8.11):** self-service username/email/password **enrollment flow** at the provider, linked from the login page. A fresh registration is held **unverified** on an emailed one-time link (§8.10's machinery) — no session, and no invitation match, before inbox control is proven; "registration disabled" is no longer the control, the **real `email_verified` signal is**. **First login** (unchanged) triggers **profile creation** (FR-ONB-1, `identity`) and **org create/join** (FR-ONB-2/3, D-3, `organizations`) — which creates the **membership** authZ depends on. Creating an organization is **open to any self-registered user with a verified email**, with no invitation or approval gate (D-3/#362, §8.12).                                                                                                                                                                                                                        |
| **Upstream federation**       | **Built (#363, §8.13):** Google as an Authentik **OAuth source**, offered as "Continue with Google" on the app's sign-in screen and on the provider's own login card. Credentials are infrastructure config (an out-of-band Secret env-mounted into the worker, read by the blueprint's `!Env`), never repo values or ConfigMap contents. **Self-service registration via Google is open (#365, §8.15)**: a strictly-verified upstream address matching no local account enrolls through a dedicated, SSO-gated flow; everything else still creates nothing. Domain services are unchanged: the minted token's `iss`/`aud`/`sub` are identical to a password login's (D-7).                                                                                                                                                                                                                                                                                         |
| **Account linking**           | **Built (#364, §8.14):** an already-linked identity resolves on the upstream's stable **subject** alone. A first, unlinked sign-in links **only** when the upstream's own verification flag is strictly `true` **and** exactly one active, non-superuser, already-`email_verified` local account claims that address — as its current address or in `attributes.known_emails`, the per-account history of addresses this deployment has itself seen verified (written solely by §8.10's stamp). Every ambiguity — unknown, duplicate, unverified either side — is the same `DENY`, creating nothing. No claim, contract or service changes; no user's `sub` ever changes.                                                                                                                                                                                                                                                                                           |
| **Account / password change** | The client links out to Authentik's user settings — **`OIDC_ACCOUNT_URL` = `https://auth.beekeepingit.local:8443/if/user/#/settings`** (a config value, not a derived path), replacing Keycloak's `/account` console. The app's two-step verification button opens `/if/user/settings/credentials` on the same host (§8.28).                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                        |
| **Create account**            | **Built (#647, §8.11):** the login screen's own **"Create account"** action (secondary; "Sign in" keeps the one honey primary) starts the **same** authorize request as sign-in and enters the enrolment flow at **`OIDC_REGISTRATION_URL`** = `https://auth.beekeepingit.local:8443/if/flow/beekeepingit-enrollment/` — a config value like `OIDC_ACCOUNT_URL`, so the flow slug stays a deployment detail (D-7) — carrying the pending request in an origin-relative `next`. Replaces #366's instructional copy ("New here? Tap Sign in…"). No new redirect URI, no change to the token contract.                                                                                                                                                                                                                                                                                                                                                                 |
| **Access-token lifetime**     | **short, ≈ 15 min** (limits exposure; forces refresh). Blueprint validity **`minutes=15`** (Django-timedelta string). _Exact value still tuned/security-reviewed in EPIC-14._                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                       |
| **Refresh token**             | **≈ 30 days** (field convenience). Blueprint validity **`days=30`**. It does not depend on the login session below. _Exact value still tuned/security-reviewed in EPIC-14._                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                         |
| **Login session**             | **8 hours from sign-in** for the session at authentik: `session_duration` **`hours=8`** on both login stages, so password, enrollment and Google sign-ins alike. Nothing extends it (§8.18).                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                        |
| **Admin session**             | **8 hours from sign-in** (#891), for the privileged, online-only admin app. Blueprint: `refresh_token_validity` **`hours=7;minutes=45`** plus a last access token of `minutes=15`, and `refresh_token_threshold` **`seconds=-60`**, so the refresh token is never rotated. A public client should rotate refresh tokens (RFC 9700 §2.2.2); this one does not, because authentik gives each rotated token a full new validity, which would extend the session for as long as a tab stays open, and its refusal of a reused token does not revoke the successor, so rotation would not end a stolen session either. The cap is on these tokens. The login at authentik has its own 8 hours (row above).                                                                                                                                                                                                                                                               |
| **Offline grace window**      | **≈ 14–30 days** (native, §6.3). _Proposed; tune in EPIC-14._ Native-phase (D-10) — out of scope for the PWA-phase hardening pass.                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                  |
| **Logout**                    | **Front-channel `end_session` redirect** — a **GET** to the provider's `end_session_endpoint` with `id_token_hint` (the persisted `id_token`, §6.2) + `post_logout_redirect_uri`. Local state is cleared **first** so offline logout still degrades to locally-logged-out. This **replaces Keycloak's refresh-token POST**. Logout also invalidates the local PowerSync database so a second user on the same shared device doesn't see the previous session's replicated rows before the next sync. The client half is only half the guarantee: clearing the **server-side SSO session** and returning to the app both take **provider-side** configuration, which is what **§8.18 (#237)** builds — a `user_logout` stage bound into the provider invalidation flow, and `post_logout_redirect_uri` allow-listed as a logout-typed redirect URI. Before that the SSO cookie survived Sign out and the browser stopped on the provider's session-end interstitial. |

> Lifetimes are **starting points**, to be confirmed against a **security review** (EPIC-14, #15) and
> field-UX testing — not hard requirements. The blueprint sets these as concrete validities rather
> than provider defaults, but they remain **subject to EPIC-14 sign-off**.

---

## 8. Open questions, risks & hand-offs

| Item                                           | Effect on this design                                                | Resolved / built in                                                                                                     |
| ---------------------------------------------- | -------------------------------------------------------------------- | ----------------------------------------------------------------------------------------------------------------------- |
| [Q-AUTH](../../requirements/open-questions.md) | mechanism (D-7) + offline login, token lifetimes, verification/reset | **Resolved here** (§4, §6, §7)                                                                                          |
| [Q-ROLE](../../requirements/open-questions.md) | admin org-scoped vs system-wide; capability split                    | **Resolved here** (§5.3) — **two tiers** (D-32): org-scoped `admin` **built**, platform operator **planned** (#463)     |
| **Token-lifetime / grace values**              | exact minutes/days need security sign-off                            | EPIC-14 ([#15](https://github.com/TiagoJVO/beekeepingit/issues/15))                                                     |
| **PWA token persistence (iOS)**                | durability of cached session in a PWA                                | SP-1 (PWA persistence), [#54](https://github.com/TiagoJVO/beekeepingit/issues/54)                                       |
| **Membership read path**                       | services call `organizations` vs read a replicated projection        | [#108](https://github.com/TiagoJVO/beekeepingit/issues/108) / [#28](https://github.com/TiagoJVO/beekeepingit/issues/28) |
| **Offline revocation latency**                 | removed member keeps **local** access within grace window            | accepted (§6.4); server re-auth at sync                                                                                 |
| **Fine-grained sharing**                       | per-resource / cross-org ACLs                                        | future — OpenFGA/Keto (§5.5), not v1                                                                                    |

**Hand-off to build (this design de-risks them):**
[#24](https://github.com/TiagoJVO/beekeepingit/issues/24) (provider application/client + OIDC login),
[#28](https://github.com/TiagoJVO/beekeepingit/issues/28) (roles + org-scoped middleware),
[#30](https://github.com/TiagoJVO/beekeepingit/issues/30) (tenancy enforcement),
[#15 EPIC-14](https://github.com/TiagoJVO/beekeepingit/issues/15) (secrets, provider flow config, SMTP,
security review). The middleware here is also the **producer** of the `organization_id` consumed by
[#30](https://github.com/TiagoJVO/beekeepingit/issues/30) /
[data-model.md §5](data-model.md#5-multi-tenancy-model-fr-ten).

---

## 8.5 As built (Authentik) — and the #24 Keycloak baseline it replaced

> **As built on Authentik (D-7 → Authentik, [ADR-0016](../adr/0016-replace-keycloak-with-authentik.md)).**
> #24 originally hardened this slice **against Keycloak** (a realm import, an RP-initiated
> refresh-token-POST logout). The provider swap re-lands the same guarantees on **Authentik**, now
> merged across all three code workstreams — **infra** (WS-A blueprint), **backend** (WS-B `oidc_sub`
> rename), and **client** (WS-C discovery-driven OIDC + front-channel logout). The rows below reflect
> the Authentik reality; the frozen values are in [oidc-integration.md](oidc-integration.md).

| §7/§3.3 item                                    | Where it landed                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                    |
| ----------------------------------------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| **Logout — server-side SSO revoke (NFR-SEC-1)** | [`client/lib/core/auth/auth_controller.dart`](../../client/lib/core/auth/auth_controller.dart) `logout()` performs a **front-channel `end_session` GET** to the **discovered** `end_session_endpoint` with `id_token_hint` (the persisted `id_token`, §6.2) + `post_logout_redirect_uri`, clearing local state first so it degrades to local-only clearing offline (D-10) — driven off OIDC discovery, not a hard-coded path (replacing #24's refresh-token POST to Keycloak's logout endpoint). Sending that request is all the client can do; whether it actually **revokes the server-side SSO session** is decided provider-side, and only became true with **#237 (§8.18)**   |
| **PowerSync disconnect on logout**              | Same `logout()` invalidates [`powerSyncProvider`](../../client/lib/core/sync/powersync_service.dart) (its existing `onDispose` already calls `disconnect()`+`close()`) so a second user on shared hardware doesn't see stale replicated rows before the next sync                                                                                                                                                                                                                                                                                                                                                                                                                  |
| **Defensive local-session sweep**               | `logout()` clears all local session-storage keys (PKCE verifier, OAuth state, tokens), not just the refresh token, covering an abandoned mid-flow login                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                            |
| **`platform-operator` group**                   | The Authentik **blueprint** ([`charts/authentik/files/beekeepingit.blueprint.yaml`](../../infra/helm/beekeepingit/charts/authentik/files/beekeepingit.blueprint.yaml)) declares a `platform-operator` **group** — ops-only, per §3.3 (**not** an app role, and **not** literal `admin`/`user` roles — see the AC note below). With **seeding on**, the dev/CI seed user has been a member since the Authentik cut-over (#191), and since **#465** that membership is surfaced to the admin app as the verified `platform_operator` claim (EPIC-18's platform tier — [oidc-integration.md §3.2](oidc-integration.md#32-platform-operator-claim-platform_operator-465--epic-18-463)) |
| **Email verification (mapping)**                | ~~Cosmetic default mapping~~ → **real state since #361 (§8.10)**: a custom scope mapping emits the `email_verified` **user attribute** the login-time verification flow sets; self-service registration (since #366, §8.11) reuses the same stages, so the attribute's only writer stays the restored-flow-token stamp                                                                                                                                                                                                                                                                                                                                                             |
| **Token lifetimes (blueprint validities)**      | Provider validity **`minutes=15`** (access) / **`days=30`** (refresh) in the blueprint (Django-timedelta strings) — the §7 proposed defaults, now concrete values; still subject to EPIC-14 security sign-off                                                                                                                                                                                                                                                                                                                                                                                                                                                                      |
| **Branding (narrow scope)**                     | Blueprint application title/branding; a custom login-flow theme is **out of scope** (design-owned effort, follow-up if needed)                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                     |
| **TLS to the IdP**                              | Local k3d dev serves the auth host over HTTPS at the gateway (`auth.beekeepingit.local:8443`, self-signed); some redirect URIs still allow plain `http://localhost` for dev. Trusted-CA TLS is EPIC-14                                                                                                                                                                                                                                                                                                                                                                                                                                                                             |
| **Client-side tests**                           | [`client/test/core/auth/auth_controller_test.dart`](../../client/test/core/auth/auth_controller_test.dart) (login/PKCE, code exchange incl. CSRF-state rejection, token refresh, refresh-rejected, logout incl. session-revoke + offline-degrade); logout widget interaction in `client/test/widget_test.dart`; logout e2e in [`client/e2e/tests/slice.spec.ts`](../../client/e2e/tests/slice.spec.ts)                                                                                                                                                                                                                                                                             |

**AC note (roles).** Issue #24's acceptance criteria literally reads "`admin` and `user` roles are
defined." Per §3.3's already-settled design (and ADR-0004), `admin`/`user` is the
**`organizations.memberships.role`** app-layer value, deliberately kept **out of** the IdP and out
of the token (staleness argument, §3.4) — adding them as literal IdP roles/groups would
contradict that design without adding capability. The AC's **intent** (a role model that supports
the admin/user distinction) is satisfied via the already-decided mechanism: only the ops-only
`platform-operator` group exists at the IdP layer; `admin`/`user` remains membership-scoped,
resolved server-side per request (§5.1).

---

## 8.6 As built (#26)

Organization creation (FR-ONB-2, FR-TEN-2, NFR-ROL-1) landed per §7's "Registration" row —
`POST /v1/organizations` creates the org and the creator's active `admin` membership in one DB
transaction (D-3), and `GET /v1/organizations/me`/`GET /v1/organizations/{orgId}` read it back.
One implementation detail worth recording here since it looks like it should use the shared
middleware but deliberately doesn't:

- **None of `organizations`' own `/v1` routes run behind `authn.NewOrgResolver`.** That
  middleware's second call (§5.1 step 3) is `GET /internal/memberships/active` on the
  **`organizations` service itself** — for every other domain service that's the correct
  east-west hop, but here it would be `organizations` calling back into its own process over
  HTTP to ask a question its own database already answers directly. Each handler instead
  resolves `sub → user_id` via one internal call to `identity` (§5.1 step 1) plus a direct
  `sqlc` lookup of `organizations.memberships` (step 3) — the same two facts, minus the
  redundant hop. See [`services/organizations/api/organizations.go`](../../services/organizations/api/organizations.go)'s
  package doc.
- This also sidesteps a real blocker: `NewOrgResolver` 403s a caller with **no** active
  membership, but `POST /organizations` must succeed for exactly that caller (a brand-new user
  onboarding). `GET /organizations/me` returning **404** (not 403) for "no org yet" is likewise
  deliberate — it's the signal the client's org-completion gate (mirrors the profile
  completeness probe, FR-ONB-1) distinguishes from every other failure.
- Membership invitations (FR-ONB-3, D-3's "invites others by email") land in #27 — see §8.7.

## 8.7 As built (#27)

Since #506 sign-in does not accept an invitation marked `requires_acceptance`, and a person with a
membership can switch explicitly (§8.29).

Org membership listing + email invitations (FR-ONB-3, FR-TEN-2, NFR-ROL-1, D-3) landed as
`organizations.invitations` (new table, `data-model.md` §3's `INVITATIONS` shape) plus four
admin-only routes and one accept-on-login step:

- `GET /v1/organizations/{orgId}/members`, `GET`/`POST /v1/organizations/{orgId}/invitations`,
  `DELETE /v1/organizations/{orgId}/invitations/{invitationId}` — all require the caller to be
  an **active admin of exactly that org**: a different org (or no org at all) is 404 (§5.1's
  scope-hiding rule, unchanged), a same-org non-admin caller is 403 (§5.3's already-declared
  contract behavior — the OpenAPI spec listed this before either #26 or #27 had handlers).
- **Accept-on-login, not a separate "accept" endpoint.** FR-ONB-3's AC ("an invited user who
  logs in is joined to the inviting organization rather than prompted to create a new one") is
  implemented as a fallback inside `getMyOrganization` (§8.6): when the caller has no active
  membership, `organizations` looks up a pending invitation matching the caller's own email
  and, if found, accepts it and creates the membership at the invitation's role in one DB
  transaction — the same atomicity pattern as #26's create-org-and-membership. No client-visible
  "accept" operation exists; polling `GET /organizations/me` (which the org-completion gate
  already does) is what surfaces it.
- **The matched email is the JWT's verified `claims.Email` (+ `claims.EmailVerified` gate),
  never `identity.users.email`.** An earlier version of this matched against the internal
  `identity` resolve response's `email` field — but that field mirrors
  `identity.users.email`, the mutable profile value `PATCH /v1/profile` (#25) lets any caller
  set to an arbitrary string with no tie back to the IdP-verified identity. Matching on it would let a caller
  self-edit their profile email to someone else's pending invitation and auto-join that org at
  the invited role (including `admin`) without ever controlling that address — an
  unauthorized-org-join / privilege-escalation path found in #170 review. Fixed to use the
  token's verified `email` claim (§3.4) instead, gated on `email_verified` per §3.4's "gate
  sensitive flows on it" guidance: an unverified email is treated identically to "no pending
  invitation" (falls through to the ordinary 404), not a distinguishable error, so verification
  state isn't observable through this endpoint.
- **Single-org-per-user invariant, closed on both sides.** `POST /organizations` now checks
  for an existing active membership first and 409s rather than letting a direct API call give
  one user two active memberships (the client router gate already prevents the normal UI path
  from re-reaching org creation, but that's not a server-side guarantee by itself). The
  accept-on-login path only ever runs from the "caller has **no** active membership" branch,
  so it can't create a second membership for an already-a-member caller either.
- Member **removal**, invitation **expiry**, and admin **transfer** were **not** built here
  (removal landed with #290, re-invite with #459, below). `DELETE .../invitations/{id}` only
  revokes a still-**pending** invitation (not a way to remove an active member).
- **Re-inviting a removed member (#459).** Removal keeps the membership row
  (`status = 'removed'`), so accepting a later invitation **reactivates** that row at the
  invitation's role, with an `update` history row, instead of inserting a second one. Only a
  `removed` row is reactivated; an `active` one is returned unchanged.
  - **An invitation older than the removal never brings the same account back.** An active member can
    hold a pending invitation (creating one does not check membership), and accepting it would
    undo the removal. Both the pending-invitation
    lookup and the accept transaction, under the organization lock, ignore an invitation
    created at or before the removal (`memberships.updated_at`, stamped with
    `clock_timestamp()`). Such an invitation stays `pending`, so inviting the address again
    answers **409** until an admin revokes it; a resend does not refresh it. The check is by
    account (`user_id`). An invitation's `created_at` is also `clock_timestamp()`, so one that
    waited behind a removal counts as newer than it.
  - **The removal withdraws the invitation itself (#970).** It revokes the organization's
    pending invitation to the member's address in the same transaction, with a history row, so a
    **new account** with that address cannot use it and the address can be invited again. The
    address is `identity`'s stored copy (`GET /internal/users/by-id/{id}/email`). That copy must
    not decide access, with this one exception: it may **withdraw** an invitation, never match or
    grant one. It may be empty or differ from the invited address, and then only the date check
    above applies (also to invitations left by removals made before #970). An empty address or
    `identity`'s own `404` lets the removal go on, with a warning in the log. Anything else,
    such as an `identity` older than this route during a rollout, is a `502` with nothing
    written, because a repeated removal is a `404` and could not retry.
  - **The caller is checked again under the organization lock.** Creating, resending and
    revoking an invitation, changing a role, removing a member and editing the organization all
    re-read the caller's membership inside the transaction: an admin removed or demoted while
    the request was in flight gets the same 404 or 403 as any later request. A platform operator
    has no membership and is exempt on the routes that admit one.
- History recording (FR-HIS-1) for invite/accept/revoke landed with #165 (closed) — audit
  rows are written for these events; the deferral this bullet originally recorded is done.

### 8.7.1 Updated by #641 — the invitation is actually **emailed**

Everything above still holds; one thing it described was incomplete in a way that mattered.
#27 built the invitation **record** and the accept-on-login **claim**, and nothing in between:
**no email was ever sent**. The invited person was never told anything — the admin had to
reach them by some other channel and tell them to register with exactly that address — while
the admin's own screen showed `Pendente`, which everywhere else in the product means _sent,
awaiting response_ (FR-ONB-3 says the admin "can invite members by email"; #641).

- **The send lives in `organizations`, not in Authentik.** The IdP already sends mail
  (§8.10, ADR-0019) and it was still the wrong home: an invitation names an organization and
  an inviter that Authentik has never heard of, it fires on an app API call rather than
  inside a flow, and its per-invitation outcome has to land in a column this service reads
  back to the admin. Routing it through Authentik would have meant custom template volume
  mounts on the external gitops HelmRelease (a cost ADR-0019 §5 already records) plus a way
  to report the result back across the boundary. **The relay is shared infrastructure; the
  message is ours** — `services/shared/mail` (SMTP transport, header-injection rejection,
  RFC 2047 headers, multipart/alternative) plus
  `services/organizations/api/invitation_email.go` (the EN/PT catalogs).
- **The mail (#1084, #971).** The HTML part sits in the same frame as the sign-in server's mails
  (§8.19), from `api/email_frame.html`; the posture check keeps the two copies equal. The
  organisation and the inviter come first, under the heading; one honey button opens the sign-in
  page, and the address is also under the card. The text part says the same without markup.
  Portuguese guesses nobody's gender. A name written right to left does not reorder its line: the
  subject and every text line with a name start with our own words and end with the name, the HTML
  also wraps each name in `dir="auto"`, and no direction mark is added, since a mail app that does
  not know one shows a box. The subject is "Invitation to join {organisation}".
- **Two independent states, not one.** `invitations.status` stays the **lifecycle** the
  invitee drives (`pending`/`accepted`/`expired`/`revoked`); migration 00008 adds
  `delivery_status` (`pending`/`sent`/`failed`), `delivery_error`, `delivery_attempts` and
  `last_delivery_at` — what the **system's own send** did. Collapsing them would have made
  "accepted" and "the email bounced" mutually exclusive, which they are not. The client shows
  the lifecycle once it has resolved and the delivery state while it has not, so `Pendente`
  now only ever means what it means everywhere else. The migration also **backfills every
  pre-existing pending invitation to `failed` / `never_sent`**, because that is the truth
  about them.
- **Create commits first, then sends.** The row is committed, the email is attempted
  synchronously with a bounded timeout, and the outcome is written back. A failed send is
  therefore a **201 with `delivery_status: failed`**, never a 5xx — the invitation exists,
  and reporting the create as failed would leave a real row behind an error message. Delivery
  never gates acceptance either: `GetPendingInvitationByEmail` deliberately ignores
  `delivery_status`, so an invitee told by phone can still be joined (the claim is still the
  verified `email` claim, unchanged from above).
- **Retry.** `POST /v1/organizations/{orgId}/invitations/{invitationId}/resend` — admin-only
  and org-scoped like every other invitation write, `pending`-only, guarded by a
  per-invitation cooldown and a total-attempts cap. No `audit_log` row: a delivery attempt
  changes none of the invitation's own fields (history.md §3), and the attempt is recorded on
  the row's delivery columns instead.
- **Every send claims its attempt before the mail leaves (#854).** Both send paths take the
  per-org `FOR UPDATE` lock, count the hourly budget, and then spend the attempt with one
  conditional `UPDATE` (`ClaimInvitationDeliverySlot`) that checks still-`pending`, the
  attempts cap and the cooldown in the same statement that increments
  `delivery_attempts` and stamps `last_delivery_at`; only then does the SMTP conversation
  start, and `RecordInvitationDeliveryOutcome` writes back the outcome alone. Three
  consequences, all deliberate: concurrent resends of one invitation cannot both pass the
  cooldown; **resends spend the same hourly budget as creations**, because what is bounded
  is mail leaving on behalf of one organization rather than one endpoint; and the
  bookkeeping **fails closed** — an outcome write that is lost costs the admin an accurate
  status line, never a free attempt after mail has already gone out (the claim also resets
  `delivery_status` to `pending`, so a row whose outcome never landed reads _unknown_, not
  the previous attempt's result).
- **The budget counts messages, not invitations (#864).** Migration 00009 adds
  `invitations.delivery_attempt_times`, one timestamp per claimed attempt (at most ten), and
  `CountInvitationDeliveryBudgetSince` counts the ones inside the window, so resending an old
  invitation costs one slot. The budget 429's `Retry-After` is the time until the oldest
  counted message leaves the window, rounded up to five minutes. The send path reads its
  clock from the database, after the organization lock. `invitations` is already in the
  PowerSync publication, so the column enters it too, but no sync rule selects the table and
  it reaches no device. During a rollout (ADR-0023) new pods cannot create or resend an
  invitation until the migration has run, and sends made by old pods after it are not counted,
  for at most an hour; the per-invitation attempt cap and cooldown still hold.
- **Language (FR-ONB-3 AC 3, NFR-I18N-1).** The recipient's `identity.users.locale` when
  identity knows the address, otherwise `organizations.organizations.locale` — a new column
  seeded at org-creation time from the creating admin's own locale (D-3: the creator is the
  first admin). Both narrow to `en-GB`/`pt-PT`; anything else degrades to English rather than
  failing a send. This message is our own template in both languages, not a Django catalog.
- **Security posture.** The invited address, the organization name and the inviter name are
  all user-typed. Names are scrubbed of control characters and direction marks and length-capped
  before reaching the Subject, `html/template` escapes them in the HTML part, and `services/shared/mail`
  **rejects** (never sanitizes) any CR/LF that still reaches a header. The sign-up link is
  `APP_BASE_URL` + a constant `/login` path — no request input, so no open-redirect surface,
  and deliberately **no token**: acceptance is still accept-on-login, so a forwarded or
  logged link grants nothing. The message wording is byte-identical whether or not the
  address already has an account, so it is not an account-existence oracle. Both send
  endpoints are rate limited per organization, on one shared hourly budget (an admin session
  must not be an open relay), and the delivery reason stored and shown is a short code, never
  relay text. Where `INVITATION_DAILY_CEILING` is set, all organizations together also have a
  daily ceiling (#417). The subject names the organization and no person, because the relay keeps
  subjects.
- **Environments.** Dev/CI point at the in-cluster Mailpit sink (ADR-0019 §4), so the whole
  path is exercisable end to end and no test mail can reach a real inbox
  (`client/e2e/tests/invitation-email.spec.ts` proves it against the deployed stack). Staging
  sends through Scaleway Transactional Email (#417, `infra/README.md`). `delivery_status: sent`
  means the relay accepted the email, not that it arrived. An environment without a usable relay
  records `failed` with `not_configured` or `relay_unavailable`, which the admin can see and
  retry. The service never refuses to start over it.

## 8.8 As built (#28)

Roles & permissions + the shared org-scoped authorization middleware (NFR-ROL-1, FR-TEN) landed
as a small addition on top of what #24–#27 already built, not a rebuild: §5.1's "role resolved per
request" was already implemented by `authn.NewOrgResolver` (`sub → user → active membership →
organization_id + role`, cached), and #27's `organizations/api/invitations.go` had already proved
out the role/org-scope check pattern (`requireOrgAdmin`) for its own admin-only routes. #28's job
was generalizing that pattern into a genuinely **shared** mechanism and closing the one real gap
— **denial logging** (§5.2's "403 Forbidden (logged)" was previously unimplemented; nothing in the
codebase logged an authz denial anywhere before this issue).

- **`authn.RequireRole(...roles)`** ([`services/servicetemplate/authn/authz.go`](../../services/servicetemplate/authn/authz.go)) —
  reusable role-gating middleware mounted after `NewOrgResolver`. Rejects a caller whose resolved
  `Claims.Role` isn't in the allow-list with `403` (§5.3: "admin-only operations are rejected for
  non-admins"); a request reaching it with no resolved role at all is a **wiring bug**, not a
  legitimate caller, and fails closed as `500` rather than silently admitting anyone. Every denial
  is logged via the request-scoped logger (`servicetemplate/logging.FromContext`), satisfying the
  AC's "the denial is logged" for the role dimension.
- **`authn.RequireOrgPath(orgIDParam, urlParam)`** (same file) — the generalized form of
  `requireOrgAdmin`'s "does `{orgId}` match my own resolved org" assertion (§5.1 step 2), for any
  future service exposing an org-management path parameter. Parses both sides as UUIDs before
  comparing (not a raw string match), matching every existing `{orgId}` handler. A mismatch is
  `404`, not `403` (ADR-0002 scope-hiding — the API never confirms another org's existence), and
  is logged the same way `RequireRole` is. `organizations/api/invitations.go`'s own
  `requireOrgAdmin` is left as-is (out of this issue's file ownership) — this is the mechanism new
  and future services build on, not a forced refactor of already-shipped, working code.
- **Denial logging also added to `NewOrgResolver` itself**
  ([`resolver.go`](../../services/servicetemplate/authn/resolver.go)): the two existing 403 cases
  (unknown user, no active membership) are now logged with the caller's verified `sub` and the
  problem detail — closing §5.2's "403 Forbidden (logged)" gap for the org-resolution step, not
  just the new role/path checks layered on top of it.
- **`services/apiaries`** wires `RequireRole("admin", "user")` into its middleware chain
  (`main.go`). Apiary CRUD is shared by both roles in v1 (§5.3 — there is no admin-only apiary
  operation), so this isn't gating any behavior differently than before; it's the explicit,
  auditable "the caller's role resolved to a known value" check the AC calls for, and it closes a
  latent gap where a wiring regression leaving `Role` unresolved would otherwise pass through
  unnoticed (the pre-existing `requireOrg` helper only ever checked `OrganizationID`).
  Cross-organization access attempts against `apiaries` — a second org's caller reading another
  org's apiary by id, listing apiaries, and attempting a sync-apply batch against another org's
  apiary id — are covered by new tests in
  [`services/apiaries/main_test.go`](../../services/apiaries/main_test.go)
  (`TestApiariesSlice_CrossOrg_*`); `apiaries` had org-scoped queries already (from the M0 slice)
  but no test had exercised the cross-org case before.
- **What #28 deliberately does not do:** it does not touch tenancy enforcement's own scope —
  `organization_id` on every owned row, the RLS decision, and tenancy-context propagation through
  the data layer are #30 (§8's hand-off table), tracked separately and building on the same
  `RequireRole`/`RequireOrgPath` mechanism where relevant.

## 8.9 As built (#30)

Tenancy enforcement (FR-TEN-2) closes out EPIC-01: confirming/automating what #28 already relied
on rather than building it fresh, and making the one call this design left open.

- **Every owned row carries `organization_id` — now automated, not just manually reviewed.**
  `dbaccess.UnscopedTables` ([`services/shared/dbaccess/tenancy.go`](../../services/shared/dbaccess/tenancy.go))
  queries `information_schema` for a service's schema and flags any base table missing the column
  (an exemption list covers the documented exceptions — a global identity table, or the tenant
  root itself). `services/apiaries`'s own test suite asserts this against its real migrated
  schema (`TestApiariesSchema_EveryOwnedTableCarriesOrganizationID`), so a future migration
  regresses in CI, not in a manual read. `identity`/`organizations` weren't touched (outside this
  issue's file ownership) — both were manually reviewed and are correctly scoped/exempt already
  (data-model.md §5's tenancy exception), but haven't yet adopted the automated check themselves;
  tracked in [#175](https://github.com/TiagoJVO/beekeepingit/issues/175).
- **Tenancy context propagation, end to end:** the verified token's `sub` → `authn.NewOrgResolver`
  → `Claims.OrganizationID` (§5.1) → each handler's own `requireOrg`-equivalent → an explicit
  `organization_id` parameter on every sqlc query. This path was already real (built alongside
  #23/#26–#28); #30's job was confirming and documenting it precisely, not introducing a new
  abstraction — a generic cross-service wrapper type would duplicate what sqlc's per-service
  generated params already enforce at compile time, for no added safety.
- **The RLS decision is made, not left silent:** deferred for v1, with the rationale recorded in
  [ADR-0002's RLS decision](../adr/0002-multi-tenancy.md#rls-decision-layer-2-resolved-in-30) and
  summarized in [data-model.md §5](data-model.md#5-multi-tenancy-model-fr-ten) — every service's
  DB role both owns its tables and runs its own queries (D-6's per-service role), so plain RLS
  would silently no-op for exactly the role executing every query; making it bind needs
  `FORCE ROW LEVEL SECURITY` plus separating table ownership from the query role, work this issue
  doesn't do given app-layer scoping (layer 1) and the sync publication (layer 3) are both already
  implemented and tested.
- **Cross-organization tests:** `services/apiaries/main_test.go`'s `TestApiariesSlice_CrossOrg_*`
  (added in #28, read/list/write) plus `services/organizations`'s existing
  `TestGetOrganization_OtherOrg_Returns404` together satisfy #30's "a user in organization A
  cannot read or modify organization B's data" AC across the services that own real domain data
  today. `activities`/`journeys`/`todos` don't exist yet (future EPICs) — their own cross-org
  tests land with those services, following this same pattern.

## 8.10 As built (#361) — real `email_verified` + outbound email

Closes §7's email-verification caveat (NFR-SEC-1, NFR-CMP-1, NFR-I18N-1; [ADR-0019](../adr/0019-outbound-email-and-real-email-verified.md)).
The forcing fact: on the pinned Authentik 2026.11.1 the built-in email scope mapping hardcodes
`email_verified: false` (changed from `true` in Authentik 2025.10 upstream) — so the #170
invitation accept-on-login gate (§8.7), which only matches invitations for a **verified** token
email, could never fire in a live environment. Either hardcoded constant is cosmetic; this issue
makes the claim mean something and revives that gate.

- **Claim = genuine state.** A custom scope mapping in the blueprint
  ([`charts/authentik/files/beekeepingit.blueprint.yaml`](../../infra/helm/beekeepingit/charts/authentik/files/beekeepingit.blueprint.yaml))
  replaces the managed `scope-email` on the provider and emits
  `request.user.attributes.get("email_verified", False) is True` — a strict boolean check, so
  attribute junk fails closed. The Go side already parsed the claim fail-closed
  (`servicetemplate/authn`); `TestMiddleware_EmailVerifiedClaim_FailsClosed` now pins that a
  missing/non-boolean claim parses as unverified.
- **No `picture` claim (#1003).** Both providers use our own `profile` mapping: `name`, `given_name`,
  `preferred_username`, `nickname` and `groups`, as Authentik sent up to 2026.5. From 2026.11 the
  managed one adds `picture` from the avatar, which can ask gravatar.com about a hash of the email.
  The chart also sets `AUTHENTIK_AVATARS=initials`, which switches that lookup off everywhere else
  (the password step, the user pages) on a new database.
- **Verification happens at login, for existing accounts.** When #361 shipped, registration was
  disabled and accounts were invite/admin-provisioned, so verification couldn't ride an enrollment
  flow. (#366 has since added a self-service enrollment flow that **rides these same stages** —
  §8.11 — and this login-time gate doubles as its abandoned-registration recovery path: the next
  login attempt re-sends a fresh link.) Instead the default
  authentication flow gains an **email stage** (order 40) + **user_write stage** (order 45), both
  policy-gated at stage time: an unverified, non-superuser login is held on an emailed one-time
  link (our account-confirmation template, §8.19, 30-min token), and the write stage
  stamps `attributes.email_verified: true` — **only** when the plan carries the restored
  flow-token evidence (`is_restored`) that the link was actually used, so no partial failure can
  mark an address verified without inbox control. Superusers bypass the stage (operator-lockout
  guard if SMTP is down; they never log into the PWA). The write holds **only** what the stamp
  sets: authentik's executor merges the browser session's earlier plan into the restored one, so
  whatever else the plan holds is dropped before it can reach the account. For the same reason the
  write loads the account again and marks only the address the link was sent to, and the login
  stage signs in only the account the link belongs to (`policy-login-own-account`).
- **Self-service email change is disabled — the #170-shape guard.** A verified user re-pointing
  their own IdP email at a victim's pending invitation while keeping `email_verified: true` (the
  #170 shape one layer down) is blocked at the source: the default user-settings flow's own
  validation policy rejects any email change ("Not allowed to change email address.") unless
  `SystemSettings.default_user_change_email` is enabled, and on the pinned 2026.11.1 that setting
  **defaults to false** (`authentik/admin/models.py`; before 2026.11 the model was `Tenant` — found live by this PR's
  e2e, whose email-change attempt was rejected by exactly this control). The setting **cannot be
  pinned in the blueprint**: that model subclasses `InternallyManagedMixin`, which
  `blueprints/v1/importer.py`'s `is_model_allowed` excludes from blueprint management; it exists
  on neither the Brand model nor any `AUTHENTIK_*` env at this version. The pin is therefore the
  **version pin + the live e2e** (which asserts the rejection through the real flow executor and
  that a same-email submit still completes) + the [oidc-integration.md §8](oidc-integration.md)
  watch-list. An earlier revision carried a reset-on-change policy on that flow's write binding
  (upstream identifiers verified: order 100 at 2026.11.1); it was removed as dead config — the
  validation rejects the change before the write stage could ever see a different address. If
  `default_user_change_email` is ever deliberately enabled, that reset policy becomes mandatory
  again (recover from PR #411 history; re-verify the binding identifiers first). **Accepted
  operator-trust boundary:** admin-driven email changes (admin API/UI) bypass the settings flow
  and do not reset verification — admins on this deployment are ops who could equally set the
  attribute directly; re-provisioned addresses verified out-of-band follow the documented seeding
  escape hatch.
- **SMTP as config, secrets out of git (NFR-SEC-1).** The upstream Authentik chart env-mounts every
  key of the `beekeepingit-authentik-config` Secret, so the umbrella's authentik subchart now
  renders `AUTHENTIK_EMAIL__*` connection keys from per-environment values — no change to the
  external gitops HelmRelease. Relay **credentials** are never values: when the out-of-band
  `beekeepingit-authentik-email-credentials` Secret exists in the namespace (created by ops for a
  real relay), the template merges `username`/`password` in via `lookup`, the same
  cluster-state-not-git idiom as the generated credentials. It does so only when TLS is on, so
  the Secret can exist before an environment leaves Mailpit (#417).
- **Dev/CI mail sink.** New `charts/mailpit` subchart (SMTP `:1025`, message API/UI `:8025`,
  in-cluster only) captures all outbound mail — the flow is exercisable end to end with zero risk
  of dev/CI mail reaching real inboxes. Staging and prod disable it and use a real relay (#417,
  `environments/*.yaml`). NetworkPolicy grew an `ingressOnly` edge kind for
  it (Authentik's pods are excluded from default-deny, so only the sink-side ingress allow may
  render — the mirror of `egressOnly`).
- **EN/PT email content (NFR-I18N-1).** The words of the confirmation mail are ours, in both
  languages (§8.19). Its subject is Authentik's catalog msgid `Account Confirmation`; for a
  Portuguese reader `policy-mail-subject` replaces it with "Confirmação de Conta" (§8.27). Mail uses the
  recipient's saved locale (`attributes.settings.locale`, set on the account page), and without one
  the language of the request.
  **~~Limitation (deliberate):~~ closed by #648, live since #858** — the mail is
  BeekeepingIT-branded now (§8.19): the chart ships the template as a ConfigMap, the external
  HelmRelease mounts it at `/templates/email`, and Django finds it through
  `AUTHENTIK_EMAIL__TEMPLATE_DIR`.
- **Seed users (dev/CI only, #899).** They exist only where `global.seedDevData` is on, which the
  values schema allows only in dev; everywhere else the blueprint **deletes** them, with their
  sessions and refresh tokens. A JWT already issued stays valid to the services until it expires
  (15 minutes). `test.beekeeper@…` is seeded **verified** (a dev/CI-provisioned trusted account;
  the walking-skeleton e2e login stays linear) — also the documented escape hatch for
  ops-provisioned, out-of-band-verified accounts. A second seed user `unverified.beekeeper@…`
  stays unverified for the verification-flow e2e.
- **Tests.** Go: the fail-closed claim-parsing table test (above) plus the existing #170
  verified/unverified invitation-gate suites (`organizations/invitations_test.go`) — unchanged,
  still green, now backed by a claim that reflects reality. Live e2e (`helm-e2e.yml`): the
  walking-skeleton spec asserts the seed user's id_token carries `email_verified: true` (proof the
  custom mapping applied); `verification.spec.ts` drives the full unverified journey — login held
  at the email stage → link fetched from Mailpit's (port-forwarded) API → flow completes →
  id_token claim true → a second fresh login sails through with no new email — **integrated with
  the invitation accept-on-login path** (the seeded admin invites the unverified address up
  front; the invitation stays `pending` while the login is held, and is auto-claimed by the first
  verified `GET /v1/organizations/me`, which the same run asserts from both sides), and a second
  test **attempts an email change through Authentik's real user-settings flow executor** (session
  - CSRF, the same API the settings UI posts to) and asserts it is **rejected** by the
    `default_user_change_email` control while a same-email submit completes — the live pin on the
    disabled-self-service-email-change control — and that a fresh login afterwards is untouched
    (still verified, no re-verification email). A workflow step additionally
    delivers a probe message through Authentik's configured Django email path (`ak shell` in the
    worker) and asserts Mailpit received it, isolating SMTP wiring from flow logic.

## 8.11 As built (#366) — self-service registration (verified-email gated)

Completes the registration story for users who don't use Google federation (FR-ONB-1/2/3,
FR-AU-1, NFR-SEC-1, NFR-I18N-1, NFR-TST-1): sign up with username/email/password at the IdP,
prove inbox control, then onboard exactly like any first sign-in. §7's "Registration" row is
updated accordingly — "registration disabled" is **no longer the control**; the control is the
**real `email_verified` signal** #361 built (§8.10): nothing issues a session, and nothing
matches an invitation, before the emailed one-time link is used.

- **Enrollment flow, config-as-code.** The blueprint
  ([`charts/authentik/files/beekeepingit.blueprint.yaml`](../../infra/helm/beekeepingit/charts/authentik/files/beekeepingit.blueprint.yaml))
  declares flow `beekeepingit-enrollment` (designation `enrollment`, open to anyone and signing out
  whoever is signed in first, §8.23):
  a prompt stage (username / email / password / repeat, with a **length-only ≥ 12** password
  policy — deterministic static rule; HIBP/zxcvbn deliberately off, and the final strength
  policy is EPIC-14 [#15](https://github.com/TiagoJVO/beekeepingit/issues/15) security-review
  scope) → `user_write` in `always_create` mode → the **same email stage** as §8.10's login-time
  verification (safe to share: at the pinned 2026.11.1 each send mints a flow token whose
  identifier embeds a fresh uuid4, so enrollment and login-time links never collide) → the
  **same policy-gated `user_write` stamp** (`attributes.email_verified: true` only on
  restored-flow-token proof) → the default user-login stage (session behavior identical to a
  normal login). Surfaced by setting the default identification stage's `enrollment_flow`: the
  login page renders "Need an account? Sign up.", and at 2026.11.1 that link **preserves the
  executor's stored `?next`** (`reverse_with_qs`), so a registration started from the app's
  OIDC redirect finishes **back in the app**, straight into onboarding.
  - **The app now enters that chain directly (#647, FR-ONB-1/FR-UX-1).** As #366 shipped it, the
    client kept a single sign-in action and pointed new users at the provider's link with
    instructional copy — a new user was told to press the button labelled the opposite of what
    they wanted. The login screen now carries its own **"Create account"** action (secondary
    emphasis; "Sign in" keeps the screen's one honey primary), and that copy is gone. It changes
    **no provider state and no chain**: the action builds the **same** authorize request as
    "Sign in" and puts the browser on `/if/flow/beekeepingit-enrollment/?next=<that authorize
path, relative>` — the same URL `reverse_with_qs` produces for the "Sign up" link, because
    `FlowExecutorView.dispatch` stores `?next` for **whichever** flow it is serving. The entry
    point is client **config** (`OIDC_REGISTRATION_URL`), so the slug stays a deployment detail
    (D-7; oidc-integration.md §7). The provider's own link is unchanged and still works — it is
    the fall-back for a deployment that configures no entry point.
  - **`next` is now written by the client, so it is pinned live, not argued from upstream
    source.** Everywhere else in this document the `?next` chain is server-written: the
    unauthenticated authorize view puts it there (§8.13). This is the first path where the app
    composes it, so `client/e2e/tests/registration.spec.ts` was moved onto the new button and
    asserts, against the running stack, that the URL reaches
    `/if/flow/beekeepingit-enrollment/` carrying a relative `next` whose authorize request still
    has `response_type=code`, `code_challenge_method=S256`, a `code_challenge` and a `state` —
    and the rest of that spec then proves enrolment still finishes back in the app. Treat a
    version bump that breaks it as the signal, rather than re-reading upstream (the
    oidc-integration.md §8 watch-list).
  - **One ordering consequence, deliberate.** The browser no longer visits
    `/application/o/authorize/` **first**, so `check_redirect_uri` and the `client_id` check now
    run at the **end** of the chain rather than before enrolment. No check is removed or
    weakened — they still run when the browser lands on the authorize URL — but a deployment
    with a misconfigured client would strand a user who has already created an account, instead
    of failing before they started.
- **Unverified at creation, guaranteed.** The prompt stage's declared field list is the write
  boundary: the prompt serializer only admits declared `field_key`s, and `user_write` blocks
  `groups`/`pk` writes and discards unknown keys (both source-verified at the pinned version).
  No declared field is an `attributes.*` key, so a registrant cannot inject
  `attributes.email_verified` (the #170 shape at enrollment); the upn policy strips it
  defensively anyway. The account is created **active but unverified** — deliberately not the
  upstream example's inactive-until-verified: an abandoned registration self-heals through
  §8.10's login-time gate (the next login re-sends a link) instead of dead-ending an account
  that can neither log in nor re-register (there was no password reset yet; §8.24). The
  session gate is the email stages, not `is_active` — both paths hold until the link is used.
- **`sub` assignment — closes [oidc-integration.md §4](oidc-integration.md)'s
  forward-requirement.** An expression policy on the enrollment `user_write` binding assigns
  `attributes.upn = uuid4()` at creation (the provider's `sub_mode: user_upn` reads it). Fail
  closed: a policy error skips `user_write`, so no account is ever created without a `upn`.
  (Relying on Authentik's silent `user.uuid` fallback instead would let a later admin-set `upn`
  change the user's `sub` and orphan their app identity.)
- **Collision posture (AC 2).** Duplicate **usernames** are rejected by the prompt's `username`
  field type — the account-existence signal that leaks is Authentik's own default for the field,
  accepted as-is. Duplicate **emails** are allowed (also the upstream default; adding a
  uniqueness policy would only create a NEW existence signal): the result is a second, unrelated
  account that can never produce a verified session without inbox control, and — with account
  linking not built ([#364](https://github.com/TiagoJVO/beekeepingit/issues/364)) — it never
  links to or merges with the original. E2e-pinned (below), including that the original account
  stays untouched. Known upstream caveat, watch-listed in [oidc-integration.md §8](oidc-integration.md):
  with duplicate emails, identification by email resolves first-match; accounts registered here
  always have a unique username to identify by.
- **The emailed link ends in the app (#1105).** A mail app opens the link in another tab or
  another browser, which does not hold the PKCE verifier and `state` of the sign-in that sent it
  (they belong to one tab, and stay there). The app never sends the code of such a callback
  anywhere. It cleans the address and, when this browser holds no session of its own, starts one
  new ordinary sign-in, which the session made by the link answers. Without that session the
  provider shows its sign-in form. The `state` of that sign-in starts with `restart.`, and a
  callback that carries it is never restarted, so it cannot loop. A callback that does not match
  a sign-in under way in this tab is still refused. The same holds for the link of §8.10.
- **A link never replaces a session, and the app says so (#1116).** When such a callback opens
  where a session is stored, the app keeps that session, even offline, and covers itself with a
  notice. It names the account in use, from the `email` claim of the stored id token, never from
  the address. "Continue" stays signed in; it is the main button, because "Sign out" is the
  ordinary sign-out and drops unsent changes (the notice says so). The notice is held in memory
  only, so a reload does not bring it back. The app cannot tell whose link it was, so a
  re-verification link of the same account shows it too. The browser's provider session may by
  then belong to the link's account. "Sign out" sends the kept account's `id_token_hint`, and
  the provider ends the session the browser has, so the next "Sign in" shows the form. One
  limit remains: after "Continue", if the kept account's refresh token is later refused, the
  next "Sign in" can be answered by the other account's provider session, and the local store
  of the kept account is then cleared (D-38). `registration.spec.ts` covers the notice and the
  sign-out against the live provider.
- **Abuse posture (#416).** Registration is throttled per mailbox and, where the gateway sees real
  client addresses, per IP. Where `authentik.email.dailyCeiling` is set, all verification email of
  the environment also has a daily ceiling (#417). Limits, behavior and residual risks: §8.21.
- **Onboarding (AC 4).** After verification, the ordinary first-sign-in path takes
  over: `identity` creates the profile row on first sight (FR-ONB-1), and the org gate
  auto-claims a pending invitation for the now-verified address (FR-ONB-3, §8.7) or routes to
  org creation (FR-ONB-2; creator becomes `admin`, D-3). **No Go service code changed for
  #366** — the gates already keyed on the real claim. One client-side fix was needed for the
  brand-new-user case this issue made reachable: at boot the router's org fetch
  (`GET /v1/organizations/me`) races the identity-row-creating first `GET /v1/profile`, and the
  organizations service answers "can't resolve caller" with the same 404 as "no org" — a
  resolved answer the app caches, which permanently routed a freshly-registered invitee to org
  creation instead of auto-joining (trace-evidenced by the registration e2e's first red run).
  `profile_screen.dart`'s save now invalidates `organizationProvider` on completion — the first
  moment the identity row is guaranteed — so the org gate always recomputes from a resolvable
  caller (widget-tested; the e2e proves the journey). Org-creation
  policy for self-registered users is deliberately NOT restricted (spike
  [#362](https://github.com/TiagoJVO/beekeepingit/issues/362) exists but does not block this).
- **i18n (NFR-I18N-1).** Prompt labels, placeholders and flow titles are DB strings Authentik
  renders without a gettext lookup, and the flow executor UI's own strings translate only into the
  shipped **web** catalogs, which at the pinned 2026.11.1 include `pt-BR` but **no `pt-PT`**. So for a
  pt-PT browser the registration screens show titles (§8.27) and field names (§8.26) in European
  Portuguese, and Authentik's own texts in Brazilian Portuguese
  ([#1083](https://github.com/TiagoJVO/beekeepingit/issues/1083); re-check on version bumps). The
  verification email does have Portuguese (§8.10). The app's own screens (login copy, onboarding)
  are fully EN/PT via gen-l10n.
- **A11y (D-18).** The registration UI is Authentik's flow executor (PatternFly) — the same
  surface as §8.10's verification pages; its conformance is upstream's, documented as the
  accepted posture rather than re-audited per release. The app-side changes are copy plus a
  non-visual org-state refresh (no new tap targets; the login screen's single 56px primary
  action stands).
- **Account page (#895).** Authentik creates enrolled users as `external` by default and refuses them
  `/if/user/`, the page behind the app's "Manage account". Both enrollment stages (this one and
  §8.15's) therefore create `internal` users, like the seed users. Someone who registered before that
  becomes `internal` at their next sign-in, by password or Google. Read from the source at 2026.11.1,
  `internal` opens three things and grants no permission: Authentik's user pages, including its list
  of applications (the admin app is hidden from it for everybody, `meta_hide`, #940; that does not
  change who may sign in there, and the admin app still refuses them),
  `/if/admin/`, which sends anyone without admin permissions back to the user pages, and a link to
  those user pages after sign-out. With an enterprise licence, which we do not have, these users would
  count as internal seats.
- **Changing a password (#941).** Behind "Manage account" the new password needs 12 characters, the
  registration rule. Authentik's own prompt accepts 8 if they are hard to guess; ours, like
  registration, checks only the length. The blueprint therefore always skips authentik's and puts one
  with registration's fields and rule in its place (`beekeepingit-password-change-prompt`). An
  operator who sets somebody's password in Authentik's admin interface is not held to the rule.
- **The current password comes first (#947).** A password stage
  (`beekeepingit-current-password`) runs before the new-password prompt, also when the flow is opened
  by its own address. Wrong guesses count for the sign-in lockout (§8.21). An account with no usable
  password, such as one that only uses Google, goes straight to the new password. So whoever holds an
  open session of such an account can still set a first password, and that password keeps working
  after the session ends; the account then also opens with a password. Somebody who forgot theirs
  signs out and resets it (§8.24). A session from an operator's `ak create_recovery_key` link needs
  the current password too. Live checks:
  [`infra/ci/authentik-sign-in-pages-test.py`](../../infra/ci/authentik-sign-in-pages-test.py) and
  [`infra/ci/authentik-abuse-probe.py`](../../infra/ci/authentik-abuse-probe.py).
- **Tests (NFR-TST-1).** Live e2e
  ([`client/e2e/tests/registration.spec.ts`](../../client/e2e/tests/registration.spec.ts), run
  by `helm-e2e.yml` with the Mailpit port-forward; shared plumbing extracted to
  `client/e2e/tests/helpers.ts`): **(1)** register with no invitation → held at the email stage
  → a pre-created pending invitation stays `pending` and a plain login attempt with the new
  credentials is also held (and re-sends a link — the recovery path, proven live) → the emailed
  link completes enrollment → the id_token carries the real `email_verified: true` → profile
  onboarding → the invitation is auto-claimed (`role: user`, asserted from both the user's and
  the admin's side); **(2)** register → verify → full onboarding to a **new** organization →
  `role: admin` (D-3); **(3)** register with an existing account's email → distinct `sub`,
  `GET /v1/organizations/me` 404 (nothing inherited), and the original account still logs in
  unchanged (same `sub`, no forced re-verification). Go tests are unchanged (no service code
  touched); the #170 invitation-gate suites keep pinning the server side.

## 8.12 As built (#362) — organization-creation policy for self-registered users

The policy question §8.11 deliberately left open is decided in
[`requirements/decisions.md` D-3](../../requirements/decisions.md#d-3) (extended 2026-07-28,
user-confirmed) and lands here as one server-side change plus one recorded limitation.
**Organization creation is unrestricted** — a self-registered user creates an organization with no
invitation prerequisite, no operator approval and no pending/limited organization state (FR-ONB-2,
D-3). What bounds the surface is what already ships:

- **A verified email is the precondition, and `POST /v1/organizations` now asserts it itself.**
  The handler rejects a caller whose token lacks `email_verified: true` with `403`
  (`auth.forbidden`, RFC 9457 envelope; the contract documents it), checked **before** the request
  body is decoded or any identity/DB work happens. Nothing reaches this route unverified today —
  §8.10/§8.11 hold every session behind the emailed one-time link — which is exactly why the check
  is **defense in depth**: a precondition that lives only in IdP flow configuration is one
  blueprint edit, or one new federation source (#363/#365), away from silently disappearing, and
  an unverified-address account-takeover path is the same shape as the #170 invitation escalation.
  Unlike §8.7's accept-on-login gate (where unverified is deliberately **indistinguishable** from
  "no pending invitation", so verification state can't be probed), this answers a plain `403`: the
  caller is asking about their **own** account state, not another organization's existence, and
  the client's onboarding needs a distinguishable "verify your address first" signal.
- **One organization per account stays the cap** — `idx_memberships_one_active_per_user`
  (organizations migration `00004`, §8.7) makes it 1 at a time by construction. Since #506 an
  organization can be deleted, so creating is also refused (`429
organization.too_many_deletions`) while 3 of the account's deletions wait to be erased (§8.29).
- **Abuse response is the platform tier, not a new gate** — an operator lists every organization
  with its member count (#467, D-32) and disables the offending account at the IdP (D-7).
  Per-address organization caps and disposable-address policy are NFR-RL-1's mechanism, deferred
  by D-4; revisit at public launch. Throttling the **sign-up endpoint** itself is a separate
  concern, built in [#416](https://github.com/TiagoJVO/beekeepingit/issues/416) (§8.21).
- **An invitation to somebody who already belongs to an organization** waits until they accept it
  explicitly, leaving theirs in the same step, and a member can leave (#506, §8.29).
- **Tests (NFR-TST-1).** `services/organizations/organization_creation_email_verified_test.go` —
  a table test over a verified and an unverified caller (`201` vs `403`, the `403` validated
  against the OpenAPI contract), plus a regression that a rejected create writes **no**
  organization and **no** membership row. The service's own test fixture now defaults every
  subject to a verified claim (the ordinary caller), with unverified subjects named explicitly —
  the #170 invitation-gate suites keep pinning the accept-on-login side unchanged.

## 8.13 As built (#363) — Google federation

Google is added as an **upstream federation source** on Authentik, and the app's sign-in screen
gains its own **"Continue with Google"** action (FR-ONB-1, FR-TEN-1, NFR-SEC-1, NFR-I18N-1,
NFR-TST-1, D-7, D-18). **No Go service changed, and no token changed** — that is the point, not a
convenience: a federated login still resolves to a **local Authentik user**, and the provider
still mints the same standard OIDC token from **our own** issuer with `sub` = that user's
`attributes.upn` (`sub_mode: user_upn`, §3.4). Services validating `iss`/`aud`/`sub` cannot tell
the two paths apart, which is precisely the "social/SSO-ready later" property D-7 reserved
(§3.1). Everything below is config-as-code in the blueprint
([`charts/authentik/files/beekeepingit.blueprint.yaml`](../../infra/helm/beekeepingit/charts/authentik/files/beekeepingit.blueprint.yaml)).

- **The source.** An `authentik_sources_oauth.oauthsource` with `provider_type: google`,
  `promoted: true` (a prominent block button on the login card rather than a small icon), bound
  onto the default identification stage's `sources`. Authentik's `GoogleType` hardcodes the
  authorization/token/profile/JWKS URLs and is not `urls_customizable`, so the blueprint sets
  none of them. The upstream's OAuth client must be configured to redirect to
  **`https://<auth-host>/source/oauth/callback/google/`** (trailing slash included — the same
  reverse authentik uses when building the outbound request and when rebuilding it for the token
  exchange; a mismatch fails the exchange). Ops steps: [`infra/README.md`](../../infra/README.md).
- **Credentials: not in git, and not in a ConfigMap either (NFR-SEC-1).** The client id/secret
  reach Authentik as **process environment**, read by the blueprint's own `!Env` tag in the worker
  at import time. They are deliberately **not** Helm-interpolated: the blueprint renders into a
  **ConfigMap**, and a ConfigMap is not a Secret — an interpolated client secret would be readable
  by anything in the namespace and visible in `helm get manifest`. Instead
  `charts/authentik/templates/config-secret.yaml` merges the out-of-band Secret
  `beekeepingit-authentik-google-credentials` (keys `client-id`, `client-secret`) into
  `beekeepingit-authentik-config` via `lookup` — the identical cluster-state-not-git idiom §8.10
  uses for the SMTP relay — and the upstream chart env-mounts every key of that Secret on the
  server and the worker. **Side effect worth naming:** because the condition lives in the
  blueprint rather than in Helm, the blueprint file stays **static**, so `helm template` renders it
  byte-for-byte and the posture guard below can assert on the real thing.
- **Absent credentials must deploy cleanly, and that is load-bearing.** The source entry (and the
  entry binding it to the login card) carry `conditions:` on both variables. `BlueprintEntry`
  conditions are evaluated by `Importer._validate_single` **before** the model is resolved or the
  serializer runs, so a credential-less cluster skips the entry outright. Two failures avoided:
  `consumer_key`/`consumer_secret` are non-blank-required, so a rendered-but-empty entry would
  raise — and **one invalid entry invalidates the whole blueprint**, meaning nothing in the file
  applies (the PR #414 failure mode: OIDC discovery 404s forever, with the only evidence on the
  `BlueprintInstance` status). And `OAuthSourceSerializer.validate` performs **live outbound HTTP**
  for a `google` source — it falls back to `GoogleType`'s own `oidc_well_known_url`/`oidc_jwks_url`
  constants even when the blueprint sets neither — so dev/CI bring-up would otherwise depend on
  Google being reachable.
- **Account posture.** _(**Superseded by §8.15** — #365 opened self-service registration via the
  source; the historical posture below is why it was closed at the time.)_ As #363 shipped,
  `enrollment_flow` was **deliberately unset**: at the pinned 2026.11.1,
  `SourceFlowManager.handle_enroll` returns
  `bad_request_message("Source is not configured for enrollment.")` — an **HTTP 400** — _before_
  `_prepare_flow`, and the connection row is only ever persisted later by `PostSourceStage`, so an
  unknown Google identity created **no `User` row and no connection row**. #363 changed _how an
  existing user authenticates_, not _who may obtain an account_; opening registration via Google
  was gated on #361/#362/#364 and landed as
  [#365](https://github.com/TiagoJVO/beekeepingit/issues/365) (§8.15).
- **Identity keys on the provider's stable subject, never the email.** _(Matching mode
  **superseded by §8.14**; the reasoning below is why, and still holds.)_ `user_matching_mode:
identifier` is stated explicitly because it is a security decision, not a default to inherit:
  authentik's Google type returns **only** `{email, name}` from userinfo — Google's
  `verified_email` is **dropped** — so any `email_*` matching mode would link an existing local
  account from an **unverified** upstream address. That is the #170 account-takeover shape one
  layer out, and the epic's own rule ("an email match links only when that address is genuinely
  verified") cannot be satisfied with the data this source type surfaces. Subject-keyed linking
  plus a known-email history is [#364](https://github.com/TiagoJVO/beekeepingit/issues/364).
- **So how does anyone get linked today?** _(**Superseded by §8.14** — #364 opened the
  verified-email first link; the native path below still works and is still the only way to link
  an account this deployment has never seen verified.)_ Through Authentik's **native "Connected
  services"** page (`/if/user/#/settings;page-sources` — already the app's `OIDC_ACCOUNT_URL`
  target, §7): `get_action` returns `LINK` for an already-authenticated session and
  `handle_existing_link` saves the connection. **Consequence, stated plainly:** until #364 lands,
  "Continue with Google" works only for a user who has connected Google there first; everyone else
  lands on the normal login form. That is the deliberate, issue-scoped posture — not an oversight —
  and it is what keeps invitation-only intact without inventing an unverified-email link.
- **`email_verified` and the #361 gate.** _(The flow's **provenance** is **superseded by §8.16** —
  #594 replaced this `!Find` at upstream's slug with an in-blueprint copy the file owns, because the
  `!Find` raced authentik's own default blueprints and landed **null**, silently. Everything the
  paragraph says about the flow's **shape** — user_login at order 0, no `user_write` — still holds,
  and is now enforced rather than inherited. Since #896 the second step's stages come before the
  login, §8.28.)_ The source's `authentication_flow` is upstream's
  `default-source-authentication`, **unchanged**. It is not extended with §8.10's login-time email
  stage, and the reason is structural rather than an omission: its `user_login` stage sits at
  **order 0**, and `unique_together (target, stage, order)` means a blueprint cannot move an
  upstream binding (an upgrade would re-assert it anyway). It does not need extending — reaching
  the linking page requires a **completed password login**, which is exactly what already passes
  the #361 gate, so a federated login is by construction only ever available to an account that
  already proved inbox control. _(**That last argument expires with §8.14**, which links accounts
  the browser never password-authenticated. #364 replaces it with an explicit precondition inside
  the resolver — an account is only linkable if it already carries `attributes.email_verified:
true` — so the invariant survives without extending this flow.)_ That flow also has **no
  `user_write` stage**, which is the property
  guaranteeing Google can never overwrite the local user's `email`, `attributes.upn` (the app-facing
  `sub`) or `attributes.email_verified`. Nothing writes the verification attribute but §8.10's
  restored-flow-token-gated stamp.
- **One hop from the app, without putting a vendor URL in client code.** Authentik has **no
  IdP-hint parameter**, and its source login URL cannot carry the return context by itself:
  `OAuthRedirect.get_redirect_url` reads no `?next`, and the post-login landing comes from
  `request.session[SESSION_KEY_GET]["next"]` — session state only `FlowExecutorView.dispatch`
  writes. A browser sent straight to `/source/oauth/login/<slug>/` therefore dead-ends on the IdP's
  user page. The built chain instead is: the app appends **one extension parameter**
  (`beekeepingit_idp=google`) to the **standard** authorize request
  ([oidc-integration.md §7](oidc-integration.md#7-client-contract-flutter-web-pwa)) → the
  unauthenticated authorize view redirects into the authentication flow with
  `next=<the authorize path, relative>` → an expression policy reads that stored `next`, resolves
  the slug **against enabled sources in Authentik's own database**, and sets
  `redirect_stage_target` → a `RedirectStage` at order 5 emits an `xak-flow-redirect` challenge the
  web executor **auto-follows** → after the upstream returns, `SourceFlowManager` restores the same
  `next` and the user lands back on the pending authorize request, in the app. The client stays
  discovery-only: no vendor URL scheme, no second client id, no second issuer, **no change to the
  token contract**.
  - **The hint is honoured when the authentication flow is _planned_, not on every request.**
    `FlowExecutorView.dispatch` **continues** an existing plan for the same flow rather than
    re-planning it, so a browser that already has a half-finished login in flight resumes at the
    stage it had reached and never revisits the order-5 redirect stage — the user simply gets the
    normal login page. Benign (never an error, never a wrong redirect) and invisible in the app,
    where either button starts a fresh authorize; but it is real, and it is what made the e2e
    flaky until the spec was fixed to start from a clean session. Worth knowing before adding a
    "retry with Google" affordance mid-flow.
  - **Rejected alternative**, recorded so it isn't re-litigated: Authentik's native
    `AutoRedirectController` (fires when an identification stage has empty `user_fields`, exactly
    one source and no passwordless flow) driven by a **second OAuth2 provider** whose
    `authentication_flow` points at such a flow. It needs no policy — but a second provider means a
    second `client_id` and a second per-provider issuer, so its tokens would carry the wrong
    `aud`/`iss` unless the admin-client-style iss/aud override mapping (§3.2) were duplicated onto
    it. That is a change to the **frozen** token contract plus another public client, traded for a
    UX detail. Declined.
  - **Safety.** This binds a stage into the **default authentication flow**, so a mistake would
    hijack every login. Four independent guards: `evaluate_on_plan: false` +
    `re_evaluate_policies: true` (the policy runs at stage time — `SESSION_KEY_GET` does not exist
    at plan time; same flags and rationale as §8.10's email bindings); the policy returns **false
    on any doubt** and a raising expression policy evaluates to the binding's `failure_result`
    (false), which **skips** the stage; `target_static` is a deliberately unresolvable path, dead
    config by construction, so a lost override 404s rather than redirecting somewhere useful; and
    **CI proves the negative case live** — the stand-in below makes this stage real in dev/CI,
    and every password-login spec runs through it.
- **The app side (D-18, NFR-I18N-1).** `login({String? idpHint})` in
  [`auth_controller.dart`](../../client/lib/core/auth/auth_controller.dart) passes the hint through
  `openid_client`'s `additionalParameters`; PKCE, `state`, scopes, redirect URI and the code
  exchange are **byte-identically** the password path's, which is why the resulting token is the
  same. The login screen gains a `SecondaryActionButton` (`login-google-button`) beside the
  unchanged honey primary — same 56px gloves-friendly target and the same
  `Semantics`+`ExcludeSemantics` wrapper (WCAG 2.2 AA). The label is externalized EN/PT
  (`loginWithGoogleButton` — "Continue with Google" / "Continuar com a Google").
- **i18n limitation, the same as for the registration screens (§8.11).** The **provider-rendered** button is labelled
  `Continue with {source.name}`: `source.name` is a DB string Authentik never runs through gettext,
  and the surrounding template translates only into the web catalogs Authentik ships — which at
  2026.11.1 include `pt-BR` but **no `pt-PT`** — so for a pt-PT browser the IdP's own login card shows
  Brazilian Portuguese. Tracked in
  [#1083](https://github.com/TiagoJVO/beekeepingit/issues/1083); re-check on version bumps. The app's
  own screens are fully EN/PT via gen-l10n.
- **Sign-out is unaffected (verified, not assumed).** Logout is a front-channel `end_session` GET
  with `id_token_hint` (§8.5), and federation changes neither the token nor the session model —
  the Authentik SSO session a federated login creates is the same session object a password login
  creates — a `UserLoginStage` with `session_duration: hours=8` either way (§8.18). _(The parenthetical
  this line originally carried — "the same stage object the default flow uses" — was **wrong even
  in #363**: upstream's `default-source-authentication` binds its own
  `default-source-authentication-login` stage, not the default flow's `default-authentication-login`.
  Since §8.16 the stage is `beekeepingit-source-authentication-login`, ours, with the same duration.
  The session claim is unaffected — it never depended on the stage row's identity.)_ The local
  PowerSync invalidation is client-side and untouched. The §7
  "Logout" row is unchanged. **Not** verified end-to-end through a real Google round-trip — see
  the honesty note below.
- **Testing (NFR-TST-1) — three layers, because no single one can cover this.** A live e2e through
  real Google is not automatable (consent screen + bot detection) and must never run in CI, so the
  path is proven in parts:
  1. **Config, offline.** [`scripts/check-federation-source-posture.sh`](../../scripts/check-federation-source-posture.sh)
     (`task repo:lint` → CI) asserts on the blueprint source that every federation source is
     `!Env`-credentialed and conditions-gated, and that no identification-stage entry is left with
     empty `user_fields` (which would trip `AutoRedirectController` and remove every route to the
     password form). _(As #363 shipped it also asserted enrollment-closed and `identifier`-matched;
     those assertions evolved with §8.14 — `username_link` + resolver attachment — and §8.15 —
     enrollment open only via the guarded source-enrollment flow.)_
  2. **The inbound half, live.** A **dev/CI stand-in source** — a generic `openidconnect` source
     with the **identical** posture, hermetic at apply time (with both `oidc_*` URL fields empty
     the serializer makes zero outbound calls) — plus
     [`infra/ci/authentik-federation-probe.py`](../../infra/ci/authentik-federation-probe.py), run
     by `helm-e2e.yml` through `ak shell` in the worker (the same idiom as §8.10's SMTP probe). It
     drives the **real `SourceFlowManager`**; as #363 shipped it asserted an unknown upstream
     identity's `Action.ENROLL` dead-ended in **HTTP 400 with no `User` and no connection row
     created** _(superseded: §8.14 grew it into the linking test bed, §8.15 into the enrollment
     one)_, while a linked identity yields `Action.AUTH` resolving to the existing seed user with
     an unchanged `upn`.
  3. **The outbound half, live.** [`client/e2e/tests/federation.spec.ts`](../../client/e2e/tests/federation.spec.ts):
     both actions render on the app's sign-in screen; a plain "Sign in" is **not** hijacked by the
     redirect stage; a hinted request reaches the upstream **in one hop** with a well-formed
     authorize request (`client_id`, `response_type`, the `/source/oauth/callback/<slug>/`
     redirect URI, `state`, `openid` scope); and an unknown hint falls through to the normal login
     form rather than erroring or redirecting anywhere a crafted value chose.
     Plus Flutter unit/widget tests for the hint parameter, the button, its EN/PT label and its tap
     target/semantics.
- **What is NOT tested, stated plainly.** No automated test completes a sign-in through a real
  Google account: the token exchange, Google's userinfo shape, the real callback and the
  end-to-end sign-out after a _federated_ login are covered only by the **manual verification
  checklist** in [`infra/README.md`](../../infra/README.md), which must be run once against a
  cluster with real credentials. The probe's "`upn` unchanged" assertion is also narrower than it
  looks — `get_action()` never touches the `User` row, so it proves the flow-manager path is
  non-mutating, not that a full federated login leaves `upn` alone; the guarantee there rests on
  `default-source-authentication` having no `user_write` stage, which the probe does not enforce.
  _(**Closed by §8.16**: the flow is now the blueprint's own, and both the offline guard and the
  probe assert its exact stages, none of them a `user_write` (§8.28).)_

## 8.14 As built (#364) — subject-keyed account linking, with a known-email history

§8.13 shipped federation with a deliberate hole: `user_matching_mode: identifier` links **only**
on a `UserSourceConnection` that already exists, so "Continue with Google" reached an account only
after the user had connected Google from Authentik's own Connected-services page. This closes that
(FR-ONB-1, FR-TEN-1, NFR-SEC-1, NFR-ROL-1, NFR-TST-1, D-7) **without** reintroducing the
unverified-email link #363 refused. **Again: no Go service changed, no client changed, and no token
changed** — the whole decision lives at the IdP, which is the only place it can gate session
issuance. Everything is config-as-code in the blueprint
([`charts/authentik/files/beekeepingit.blueprint.yaml`](../../infra/helm/beekeepingit/charts/authentik/files/beekeepingit.blueprint.yaml)).

- **The correction #363 did not need to make.** §8.13 states that Authentik's Google source type
  "drops" `verified_email`. That is true of `GoogleType.get_base_user_properties`, which returns
  `{email, name}` — but it is **not** true of the payload. `SourceFlowManager.__init__` hands the
  **raw** upstream userinfo to every attached **property mapping** as `info`
  (`SourceMapper.build_object_properties(..., **self.user_info)`), and Google's hardcoded
  `profile_url` (`https://www.googleapis.com/oauth2/v1/userinfo` — `GoogleType` is not
  `urls_customizable`) **does** return `verified_email`. An OIDC upstream returns `email_verified`
  in the same place. So the genuine verification signal the epic's rule requires **is** reachable;
  it is just not reachable through a matching **mode**. That is the whole design: use the provider's
  native matching for the lookup, and put the decision in a property mapping that can see what the
  mode cannot.
- **One resolver, `mapping-federation-account-link`.** An `oauthsourcepropertymapping` attached to
  every federation source. It returns `{"username": <the resolved local account's username>}` or
  `{"username": None}`, and **nothing else ever decides**. It refuses unless **all** of:
  the upstream's own flag is **strictly boolean `True`** (a string `"true"`, a `1`, a missing key
  and junk all refuse — §8.10's house pattern); the payload carries a plausible address; **exactly
  one** local account claims that address; that account is **active**, **not a superuser**, not a
  service account, and itself carries `attributes.email_verified: true`.
- **Why the mode is `username_link` and why that is not what it sounds like.** Read it as _"look
  the account up by its unique key"_, not _"trust the upstream's username"_. `SourceMatcher`
  (`authentik/core/sources/matcher.py`) resolves in a fixed order: an existing
  `UserSourceConnection` for `(source, identifier)` → `Action.AUTH` **before any property is
  consulted at all** — that is the subject match, and it is why an upstream address change never
  loses the account; otherwise it requires the mode's matchable property to be **non-empty (empty ⇒
  `Action.DENY`, not enroll)** and matches it with `__exact`. `username` is the **only** matchable
  property Django declares **unique**, so `matching_objects.first()` can never pick an arbitrary
  account out of several. `email_link` demonstrably can: this deployment **allows duplicate emails
  by design** (§8.11), so an `email_link` source would hand a matched address to `.first()`. And
  because Google's source type emits **no** `username` at all, a Google source whose resolver was
  ever detached **denies every login** rather than falling back to something upstream-controlled —
  fail-closed by construction. (The dev/CI stand-in is an `openidconnect` source, which _does_ emit
  a username from `preferred_username`; it would **not** fail closed the same way, which is exactly
  why the attachment is asserted statically rather than assumed.)
- **The known-email history lives in the IdP, and that is not a D-7 violation.** It is
  `attributes.known_emails` on the Authentik user — a bounded (10), de-duplicated,
  lowercase-normalized list of addresses **this deployment has itself seen verified**. Two reasons
  it cannot live app-side: the decision must happen **before** a session exists, and by the time any
  Go service sees a token the account has already been chosen and the session already issued —
  app-side state cannot gate that; and it is the same category of data as
  `UserSourceConnection.identifier` and `attributes.upn` (the app-facing `sub`), both already
  IdP-side. D-7's boundary is that **the app** depends only on standard OIDC — no service, no
  client, no claim and no contract value changes here, and swapping the IdP means re-implementing
  account linking exactly as it already means re-implementing `sub_mode: user_upn` and the
  verification flow.
- **One writer, at the one moment the proof exists.** `known_emails` is written **only** by §8.10's
  `beekeepingit-mark-email-verified` policy — the same expression, gated on the same restored
  flow-token evidence, that stamps `attributes.email_verified`. So an entry exists **only** for an
  address whose inbox control was actually proven. Nothing an upstream asserts can add one; the
  federated path never writes to the user at all (the source-authentication flow still has no
  `user_write` stage — §8.13, and §8.16 for where that flow now comes from). The two dev/CI seed users that are seeded verified without running the
  stage have their history seeded too — the same documented escape hatch, one level down.
- **What the history actually buys, precisely.** The **subject** covers "my Google address changed
  after I linked" (the connection carries it; the email is never consulted). The **history** covers
  the other direction: my **local** address changed since I verified it, so a federated sign-in at
  the address I originally proved still reaches me. **What it deliberately does not cover:** a user
  whose upstream address changed **before they ever linked**, to an address this deployment has
  never seen verified. There is nothing tying those two identities together, and guessing is the
  takeover shape. Such a user links through Connected services (§8.13) exactly as before.
- **Changing an email address never unlinks Google — in either direction.** Once a
  `UserSourceConnection` exists, `SourceMatcher` returns `Action.AUTH` on `(source, identifier)`
  **before any property is consulted at all**, so no address is read on that sign-in: not the
  upstream's, not the Authentik account's `email`, and not `identity.users.email` — which the IdP
  never sees and which authorizes nothing anyway (§8.7, #170). Editing any of them leaves the link
  intact; only deleting the connection from the provider's **Connected services** page unlinks it.
  The address matters **exactly once**, on the **first, unlinked** sign-in, where it is what finds
  the account (above) or enrolls a new one (§8.15).
- **Every refusal is the same refusal — `Action.DENY`.** Ambiguous address, unverified upstream,
  unverified local account, superuser: all identical from outside, and each renders Authentik's own
  `AccessDeniedResponse` instead of #363's raw 400. _(Amended by §8.15: an **unknown** verified
  address is no longer a refusal — it enrolls. The account-existence-oracle posture shifts
  accordingly: a deny now implies "exists but is not reachable this way", a signal inherent to any
  open registration and of the same class §8.11's duplicate-username rejection already accepted.)_
  As #364 shipped, `enrollment_flow` stayed unset and the resolver denied every no-candidate case —
  its own note recorded that opening registration needed a deliberate change in **both** places,
  which is exactly what [#365](https://github.com/TiagoJVO/beekeepingit/issues/365) then did
  (§8.15).
- **Authorization is untouched (NFR-ROL-1, FR-TEN-1).** Linking picks **which account** a sign-in
  reaches; it never touches `organizations.memberships`. Org scope and role still resolve
  server-side per request (§5.1) from the same `sub` → `identity.users.oidc_sub` → membership
  chain, and the resolver has no write path to any of it. `attributes.upn` is never written by the
  federated path, so no existing user's `sub` can change (the frozen contract,
  [oidc-integration.md §4](oidc-integration.md#4-subject--audience--the-two-claim-decisions)).
- **The residual risk this buys, named rather than left implicit (NFR-SEC-1).** Before #364 a
  Google identity could only reach an account whose **subject** it already owned, so an address
  changing hands upstream was irrelevant. The acceptance criterion "a user who signs in with Google
  using the address of an existing account reaches that account" **requires** an address-based
  path, and that path trusts exactly one thing: _the upstream reports this address as verified
  right now_. Address ownership is not permanent — a Workspace domain can **reassign a departed
  employee's mailbox to a new hire**. If that person's account here was never deactivated, the new
  mailbox holder links into it: via `email__iexact`, or via a `known_emails` entry that outlives an
  admin later repointing `email`. Every guard above holds and none of them helps, because the
  account legitimately passed active / locally-verified / non-superuser while its original owner
  held it.
  - **Why it is accepted.** This is the standard trade of every "sign in with Google finds my
    account" flow, it is what the issue asks for, and the compensating control is operational:
    **deactivate the account when the person leaves** — the same class of accepted precondition as
    §8.10's "an admin changing a user's email does not reset `email_verified`".
  - **The detection signal.** The owner gets a mail when a sign-in method is linked (§8.25), so
    a real owner can notice a takeover. It detects, it does not prevent: whoever holds the mailbox
    reads that mail too.
- **The guard evolved rather than weakened.**
  [`scripts/check-federation-source-posture.sh`](../../scripts/check-federation-source-posture.sh)
  no longer asserts `identifier` — it asserts `username_link` **plus** that the resolver is attached
  by `!KeyOf` and is the source's **only** property mapping (a second one merges after it, in name
  order, and could re-set `username`), plus that the resolver entry exists exactly once as an
  `oauthsourcepropertymapping`. Everything #363 asserted — enrollment-closed, `!Env` credentials,
  `conditions:`-gated, non-empty `user_fields`, two-element `!Env`, no YAML anchors — was unchanged
  as #364 shipped. _(§8.15 later **inverted** the enrollment-closed assertion — a source must now
  reference the guarded source-enrollment flow — and added the two gate-policy assertions; the rest
  still stands.)_ Each new assertion was mutation-tested against a deliberately drifted copy of the
  blueprint before the blueprint was changed (mode flipped to `identifier` and to `email_link`,
  resolver detached, resolver referenced by `!Find`, a second mapping added, the resolver entry
  renamed, `enrollment_flow` set — all seven went red at the time; the last of those became the
  required state in §8.15, which mutation-tested its own seven in turn).
- **i18n / a11y — nothing new.** No new user-facing string and no new UI: the app's sign-in screen
  is unchanged (#363's `loginWithGoogleButton`, EN/PT, 56px target, WCAG 2.2 AA) and every refusal
  renders Authentik's own access-denied page, which carries the same upstream-owned localization
  posture already documented in §8.11/§8.13 and tracked in
  [#1083](https://github.com/TiagoJVO/beekeepingit/issues/1083).
- **Testing (NFR-TST-1) — the probe is where this actually gets proven.** A live e2e through real
  Google remains unautomatable, so [`infra/ci/authentik-federation-probe.py`](../../infra/ci/authentik-federation-probe.py)
  (run by `helm-e2e.yml` through `ak shell` in the worker) grew from a posture check into the real
  test bed. It creates transient fixture accounts, drives the **real `SourceFlowManager`** — hence
  the real matcher and the real deployed resolver — and asserts, live:
  1. **Subject wins (AC1).** A linked identity resolves to its account by identifier alone, asserted
     with a **different and unverified** upstream email in the payload, and with `upn` unchanged.
  2. **Verified-email first link (AC4)** and **changed-address match via history (AC2/AC5)** —
     including Google's `verified_email` spelling as well as OIDC's `email_verified`.
  3. **Unverified never links (AC3)** — `false`, the string `"true"`, and an absent flag each
     `DENY`, creating no `User` and no connection row.
  4. **Every other ambiguity fails closed** — two accounts sharing the address, an account that
     never proved inbox control itself (which also makes email squatting harmless rather than a
     denial of service), a superuser. _(An **unknown** verified address now enrolls instead — the
     #365 cases are listed in §8.15.)_
  5. **The adversarial `username_link` case** — the upstream asserts a **real local username** in
     `preferred_username`; the resolver replaces it, so the attempt is denied (unverified email)
     or enrolls under a **generated** username (verified unknown email, §8.15) — never linked to
     the asserted account. Without the resolver this is precisely the link the mode's name
     suggests.
  6. **The history is really written** — the deployed `beekeepingit-mark-email-verified` policy is
     evaluated for real and asserted to append, de-duplicate, lowercase and bound the list, and to
     write **nothing** without the restored-flow-token proof.
  7. **The link is persisted.** One sign-in is driven to the **end** through the real
     `FlowExecutorView`, then the database is read: the connection row exists and points at the
     matched account, no second account appeared, and a **completed** federated login left
     `attributes.upn` and the local `email` untouched.

  > **Why the positive cases carry the weight.** The resolver's body runs inside a blanket
  > `except: return {"username": None}`, and `username_link` with no username **denies** — so _any_
  > fault in it is indistinguishable from a correct refusal, and every negative assertion still
  > passes. Points 2, 3 and 7 are the only ones that separate a working resolver from a broken one.
  > That is not theoretical: this probe originally crashed before reaching them, building a fixture
  > with `User(is_superuser=…)` — a read-only **property** on authentik's model, derived from group
  > membership, not a column. Behind that crash the resolver was filtering on the same non-existent
  > column, so `FieldError` was being swallowed into "deny", and **every federated login was
  > refused** while the suite looked healthy. Both are fixed; the probe is now the regression guard
  > for it, verified by re-introducing the defect and watching points 2 and 3 go red.

  The static guard above pins the config offline in `task repo:lint`, and #363's browser spec
  ([`client/e2e/tests/federation.spec.ts`](../../client/e2e/tests/federation.spec.ts)) still covers
  the outbound half unchanged.

- **What is NOT tested, stated plainly.**
  - **No automated test completes a sign-in through a real Google account.** Everything above runs
    against the dev/CI stand-in source with a **synthesized** userinfo payload. That the field
    Google actually returns is `verified_email` (and that it is a JSON boolean) is
    **source-verified against the pinned 2026.11.1 and Google's documented v1 userinfo shape, not
    observed**. If Google's payload differed, the resolver would deny every Google login — visibly
    broken, not silently permissive — but it is unverified until the manual checklist in
    [`infra/README.md`](../../infra/README.md) runs against a real Google client
    ([#510](https://github.com/TiagoJVO/beekeepingit/issues/510)). **That checklist now has more
    to cover than #363 left it**: a first sign-in that links by verified email, a second that
    resolves by subject — and, since #365, a registration through a real Google account (§8.15).
  - ~~**`Action.LINK` returns an _unsaved_ connection.**~~ **Now covered** by point 7 above: the
    probe drives one sign-in through the real flow executor and reads the persisted connection row,
    so "the link is remembered next time" is a live assertion rather than an appeal to upstream
    code. The same case is what proves a **completed** federated login leaves `upn` alone — which
    the earlier `get_action()`-only assertion could not, since it never touches the `User` row.
  - **The changed-address journey is proven at the resolver, not end to end.** A real Google address
    cannot be changed in CI, and #361 deliberately disabled self-service email change at the
    provider — so the "returning user whose address changed" case is exercised by seeding a history
    entry and asserting the resolver reunites it, plus by driving the real stamp policy that writes
    such entries. The two halves are each genuinely tested; the seam between them (a real user
    verifying at address A, an operator later changing them to B, then signing in with Google at A)
    is **not** exercised by any single run.
  - **The `is_superuser` and service-account exclusions are belt-and-braces**, not load-bearing:
    nothing in this deployment gives such an account an org membership, so linking one would not
    widen authorization. They are probe-covered but exist to shrink blast radius, not to close a
    known path.

## 8.15 As built (#365) — self-service registration via a federation source

§8.14 closed "reach an **existing** account"; this opens "create a **new** one" (FR-ONB-1/2/3,
FR-AU-1, FR-TEN-1, NFR-SEC-1, NFR-I18N-1, NFR-TST-1, D-7, D-3, D-18): a user with no invitation
registers with Google and reaches a usable account. **Again: no Go service changed, no client
changed, and no token changed** — everything is config-as-code in the blueprint, exactly where D-7's
amendment said it should be ("prefer the provider's native federation; build app-side only what it
cannot express").

- **The two deliberate changes §8.14 named.** (1) The resolver's no-candidate branch: **zero**
  candidates **and** a strictly-verified upstream address now return a **generated,
  collision-checked username** — under `username_link` a value matching no account is
  `Action.ENROLL`, while a colliding one would silently **link** (the takeover shape), so
  non-existence is proven before returning and the absurd UUID collision fails closed. Every other
  refusal branch is byte-identical to §8.14. (2) `enrollment_flow` on **both** sources now points at
  a dedicated flow, `beekeepingit-source-enrollment`.
- **The resolver authors everything the enrollment writes.** Alongside the generated username, the
  enroll branch returns the normalized email, a display name, a fresh `attributes.upn` (the
  app-facing `sub`, the same forward-requirement §8.11's upn policy satisfies for password
  enrollment) and `attributes.email_verified: true` carried from the upstream's **strict boolean**.
  Both upstream-derived strings are sanitized before they become account data: the address must be
  structurally sound (exactly one `@`, non-empty local and domain parts, printable, no whitespace,
  ≤ 320 octets) and the display name is bounded to 200 characters with every non-printable
  codepoint dropped — control, bidi-override and zero-width characters are all
  `not isprintable()`, so an upstream profile name cannot enter the account as control or bidi
  text. That is cosmetic-impersonation defense in depth; it confers no authority either way, since
  roles are app-side (NFR-ROL-1).
  Nothing upstream-controlled survives: the resolver is the source's only property mapping
  (statically guarded), and it replaces the `username` the stand-in's source type would otherwise
  emit from `preferred_username`.
  - _Scope correction ([#582](https://github.com/TiagoJVO/beekeepingit/issues/582)):_ the name
    filter guards **one writer at one moment** — enrollment. It is **not** where a member list's
    guarantee comes from, and reading it that way is the mistake #582's review caught.
    `PATCH /v1/profile` is a second, self-service writer over the same `identity.users.name`
    column. The guarantee for every writer is in the identity service
    ([#824](https://github.com/TiagoJVO/beekeepingit/issues/824),
    `services/identity/api/display_name.go`): the first-seen seed and `PATCH` store the name with
    blank characters folded to one space and invisible ones dropped, keeps at most four stacked
    combining marks per letter ([#844](https://github.com/TiagoJVO/beekeepingit/issues/844)), and
    the profile and name lookups clean rows stored earlier. A name is **at most 200 characters** everywhere, the same
    number the blueprint's `MAX_NAME_LENGTH` uses. The field app (`member_display.dart`) and the
    admin app (`memberIdentity.ts`) apply the same rules when drawing a name, and
    `contracts/validation/display-name.corpus.json` runs against all three; they can still differ
    on the mark cap for recently added marks, because of each runtime's Unicode version.
- **`email_verified` gains a second writer — deliberately, and user-confirmed.** §8.10's
  restored-token stamp policy was the single writer; the enroll branch is now the second. The
  justification: §8.14 already trusts the upstream's strict boolean for the **stronger** operation
  of linking into an existing verified account, and #365 was gated (D-7 amendment) precisely on
  that signal being genuine (#361). The fail-closed direction is preserved — an **unverified**
  upstream address cannot register at all (deny, not enroll-unverified), so no unverified federated
  account ever exists, and `POST /v1/organizations` still asserts the claim itself (D-3, §8.12).
  `attributes.known_emails` is **not** seeded: it records addresses **this deployment** proved, and
  its single writer stays §8.10's stamp policy.
- **The flow writes once, gated twice.** `beekeepingit-source-enrollment` has **no prompt stage**
  (every property is resolver-authored, via the plan's `prompt_data` — the documented `user_write`
  contract) and **no email stage** (the address arrived verified or the attempt was denied). Gate 1:
  an SSO-only policy on the flow (`return ak_is_sso_flow`, the upstream `default-source-enrollment`
  idiom) denies a browser that walks straight into `/if/flow/beekeepingit-source-enrollment/` —
  e2e-pinned. Gate 2: a guard policy on the `user_write` binding re-checks the plan carries a
  resolver-shaped payload (non-empty username/email, an assigned upn, `email_verified` strictly
  `True`) and otherwise **skips the write** — the same `failure_result` mechanics §8.11's upn
  policy relies on, leaving no account created and so no pending user for the login stage to seat.
  Fail closed. The guard's refusals are asserted directly by the probe, since the real flow cannot
  produce a malformed plan to drive it with; both gates are additionally pinned **by policy id and
  by the load-bearing term of each expression** in the static guard, so an always-true rewrite
  cannot read as a gate. The write-safety
  boundary of §8.13 is unchanged: the source **authentication** flow still has no `user_write`
  stage, so a returning federated login can never overwrite `email`/`upn`/`email_verified`;
  enrollment writes exactly once, at creation. The flow manager's own post-source stage persists the
  `UserSourceConnection`, so every later sign-in resolves on the **subject** (§8.14's invariant now
  holds for enrolled accounts too).
- **Onboarding and invitations need nothing new.** A Google-enrolled account's first token carries
  `email_verified: true` and the Google-verified address, so `GET /v1/organizations/me` runs the
  same accept-on-login as any verified user: a **pending invitation matching that address joins the
  inviting organization** (FR-ONB-3) — the registrant is never prompted to create one — and
  otherwise the client's onboarding gate walks profile creation (FR-ONB-1) then organization
  create (FR-ONB-2, open to any self-registered verified user per D-3/#362, §8.12). The
  single-active-membership invariant is untouched — it is the partial unique index plus the
  accept-on-login precondition (§8.12), neither of which this touches.
- **i18n / a11y — no new client surface (NFR-I18N-1, D-18).** The registrant's interactive surface
  is #363's "Continue with Google" button (EN/PT, 56px, WCAG 2.2 AA), Google's own consent screen,
  and the existing EN/PT, a11y-tested onboarding screens. The dedicated flow renders no prompts;
  its title carries the same upstream localization posture as every flow title
  ([#412](https://github.com/TiagoJVO/beekeepingit/issues/412)).
- **Guards evolved with the posture.**
  [`scripts/check-federation-source-posture.sh`](../../scripts/check-federation-source-posture.sh)
  **inverted** its enrollment assertion: every source must now reference exactly
  `!KeyOf flow-source-enrollment` (absent, different, or `!Find`-resolved all fail), the flow entry
  must exist exactly once, and **both gates are pinned by policy id** — the SSO-only policy bound to
  the flow, the write guard bound to the `user_write` binding, each existing exactly once and each
  still containing its load-bearing test (`ak_is_sso_flow`; `email_verified` + `upn`). A binding
  carrying some _other_ policy is an error rather than a pass, so neither an always-true rewrite nor
  a swapped-in unrelated binding can read as a gate. Mutation-tested the same way §8.14's assertions
  were: seven drifted blueprints — enrollment flow removed, swapped for §8.11's password flow,
  resolved by `!Find`, either gate's binding pointed at another policy, the SSO test rewritten to
  `return True`, the guard's `email_verified` check removed — each go red.
  [`infra/ci/authentik-federation-probe.py`](../../infra/ci/authentik-federation-probe.py) grew the
  #365 cases: a verified unknown address resolves to `ENROLL` with a generated, collision-free
  username (never the upstream-asserted one); an enrollment driven **end to end** through the real
  `FlowExecutorView` creates exactly one active, non-privileged account with `upn`,
  `email_verified: true`, no `known_emails`, and a persisted connection row; a second sign-in
  resolves on the stored subject even with a changed, unverified upstream address; an unverified
  unknown address still denies, creating nothing; and the **write guard is evaluated directly**
  against the plan shapes the resolver would never author (missing `upn`, a string `"true"`, absent
  `prompt_data`, …), each of which must refuse.
  [`client/e2e/tests/federation.spec.ts`](../../client/e2e/tests/federation.spec.ts) pins the
  direct-entry denial in a real browser.
- **What is NOT tested, stated plainly.** The same boundary as §8.13/§8.14: no automated test
  registers through **real** Google — the probe synthesizes the userinfo payload against the
  stand-in source. The manual checklist in [`infra/README.md`](../../infra/README.md) (run once per
  environment, [#510](https://github.com/TiagoJVO/beekeepingit/issues/510)) now covers a real
  registration: a Google account matching no local account reaches onboarding with a **new**
  account, rather than #363's refusal.

## 8.16 As built (#594) — the source-authentication flow is ours, not a lookup

§8.13 wired both federation sources' `authentication_flow` with
`!Find [authentik_flows.flow, [slug, default-source-authentication]]` — a lookup of a flow
**authentik's own bundled blueprints** create. That is a cross-file dependency with no ordering
guarantee and a **silent** failure mode, and it red-lit `helm-e2e` on unrelated PRs. This replaces
the lookup with a flow the blueprint **owns** (NFR-TST-1, NFR-SEC-1). No Go service, no client, no
token and no requirement changed — only
[`charts/authentik/files/beekeepingit.blueprint.yaml`](../../infra/helm/beekeepingit/charts/authentik/files/beekeepingit.blueprint.yaml)
and its two guards.

- **The defect, precisely — and why nothing reported it.** authentik's defaults are ordinary
  blueprint **files** (`/blueprints/default/flow-default-source-authentication.yaml`), discovered by
  the same `blueprints_discovery` pass as our ConfigMap-mounted one, and each is applied by a
  **separate async actor** (`apply_blueprint.send_with_options`, `blueprints/v1/tasks.py`). Nothing
  orders theirs before ours. On the local cluster's own first boot the seventeen `default/*.yaml`
  files carry `last_applied` timestamps that are **interleaved and spread over ~2 minutes**
  (08:33:26 → 08:35:20), which is what a queue of independent actors looks like. When ours won that
  race, `Find.resolve` (`blueprints/v1/common.py`) returned **`None` with no exception and no log
  line**, the entry still validated because `authentication_flow` is an **optional** FK, and the
  source was created with no authentication flow. It stayed that way for the cluster's life —
  authentik skips a re-apply while the file hash is unchanged. The only symptom appeared two steps
  later: `handle_auth` → `_prepare_flow` 400s with "Configured flow does not exist.".
- **The fix is ownership, not ordering.** The blueprint now defines
  `beekeepingit-source-authentication` itself — a faithful copy of upstream's flow: designation
  `authentication`, `require_unauthenticated`, an `ak_is_sso_flow` policy binding on the flow, and
  one `user_login` stage (`beekeepingit-source-authentication-login`) at order 0. Since #896 the
  second step's stages come before it (§8.28). Both sources reference it with `!KeyOf`. The **login stage is owned too**, for the same reason the flow
  is: an `!Find` at upstream's stage would have put the same race straight back into the fix.
- **`!KeyOf` is the loud spelling, and that is the point.** `KeyOf.resolve` **raises**
  `EntryInvalidError` when the referenced entry is missing or failed to apply, where `Find.resolve`
  returns `None`. `apply_blueprint` records that as `BlueprintInstanceStatus.ERROR` — either via the
  `except (…, EntryInvalidError)` arm or via `validate()` returning false — and, because
  `last_applied_hash` is written **only** on success, the file is retried on the next discovery
  pass. A genuinely missing flow is therefore a reported failure that heals, never a silently
  half-wired source.
- **Owning an authentication flow put the DEFAULT one in play — so the brand now pins it.**
  `ToDefaultFlow.get_flow` (`flows/views/executor.py`) is what `/flows/-/default/authentication/`
  resolves — where the OIDC authorize endpoint sends every unauthenticated sign-in. It returns
  `brand.flow_authentication` when set and otherwise falls back to `flow_by_policy`, which scans
  every `designation: authentication` flow **ordered by slug** and takes the first whose policies
  pass. `beekeepingit-source-authentication` sorts **before** `default-authentication-flow`, and
  upstream's own `default-brand.yaml` sets the brand field with an `!Find` under `state: created` —
  i.e. it can be null for exactly the same reason this section exists. The SSO gate denies a plain
  browser so the fallback would still land correctly, but that would make the gate load-bearing for
  the whole login page. The brand entry now sets `flow_authentication: !KeyOf
flow-default-authentication` (the existing "Sign in" title entry, given an id and moved above the
  brand), so the fallback never runs. `Importer.apply()` is atomic, so a missing
  `default-authentication-flow` cannot leave a null committed: the file's other, required `!Find`s
  on that slug abort the whole apply.
- **Two security properties became enforceable.** §8.13 rested "Google can never overwrite the local
  `email`, `attributes.upn` or `attributes.email_verified`" on the flow having no `user_write`
  stage, and admitted nothing checked it. Owning the flow makes it checkable, and both layers now
  do. [`scripts/check-federation-source-posture.sh`](../../scripts/check-federation-source-posture.sh)
  asserts offline that every source sets `authentication_flow: !KeyOf flow-source-authentication`;
  that the flow keeps its slug, `designation: authentication` and `require_unauthenticated`; that it,
  its login stage and its SSO policy each exist exactly once; that its gate is bound exactly once and
  its expression is **exactly** `return ak_is_sso_flow` (a substring test passed
  `return ak_is_sso_flow or True`); that **every** stage binding on it is the login stage at order
  0 or one of the second step's three at their orders; that the brand pins `flow_authentication`; and — file-wide — that nothing reaches a
  `beekeepingit-source-*` object by `!Find`, which was how a `user_write` binding slipped past the
  first version of the stage-list assertion.
  [`infra/ci/authentik-federation-probe.py`](../../infra/ci/authentik-federation-probe.py) asserts
  the same properties **live**, on the deployed objects, replacing the old "`authentication_flow` is
  set" check that could not tell which flow it was, and adds `attributes.email_verified` to the
  fields a completed federated login must leave untouched.
- **How it was proven, not assumed.** Against the local k3d cluster, with authentik's
  `default-source-authentication` **renamed away in the database** — the race, deterministically
  forced — three things were observed. (1) The pre-#594 spelling reported `valid`, `applied`, and
  left `authentication_flow` **null**: the defect, reproduced on demand rather than waited for. (2)
  The fixed blueprint, applied under the identical condition, produced
  `authentication_flow = beekeepingit-source-authentication` with one `UserLoginStage` at order 0 and
  the SSO binding present — and the **whole federation probe passed**, including the sign-in driven
  end to end through the real `FlowExecutorView` and the persisted `UserSourceConnection`. (3)
  Pointing `!KeyOf` at an entry that is not in the file raised
  `EntryInvalidError: KeyOf: failed to find entry with id …`, which the apply path records as
  `error` and does not store a hash for. The offline guard was mutation-tested: twelve drifts —
  reverting to `!Find`, binding a `user_write` onto the flow by `!KeyOf` **and** by `!Find`,
  weakening either SSO expression to `or True`, flipping the designation, dropping
  `require_unauthenticated`, renaming the slug, a second gate binding, deleting the flow entry,
  deleting the login stage, un-pinning the brand — each go red.
- **What this deliberately does NOT fix, stated plainly.** `!Find` against an **optional** FK is a
  defect _class_, and three more instances survive in the same file, all on the OAuth2 providers:
  `signing_key` (nullable; a null means no RS256 key and an HS256 fallback — worse than a 400),
  `invalidation_flow` and `authorization_flow` (both `null=True` at 2026.11.1, both resolved against
  objects authentik's own bundled blueprints create). They are untouched here because each has a
  different blast radius and needs its own verification, not because they are safe; the
  self-signed certificate in particular comes from `authentik/crypto/apps.py` at boot rather than
  from a blueprint, so it is a different race with a different fix. Worth an issue of its own.
  → **Closed by #599, [§8.17](#817-as-built-599--the-providers-cross-file-references-are-pinned-not-looked-up)**, which also
  narrows the claim above: only `signing_key` was in fact silently null. The
  `null=True` checked here is the **model** field, and the blueprint importer validates through the
  **API serializer**, where the two flows are `required=True, allow_null=False` — see §8.17. The
  `!Find`s at the two `user_login` stage bindings (`flow-enrollment`, `flow-source-enrollment`) are
  the same _ordering_ dependency but on **required** FKs, so they fail loudly and self-heal; they
  were left alone to keep this change scoped to the silent one. There is also still no browser-level
  test that a direct `/if/flow/beekeepingit-source-authentication/` is denied — the gate is covered
  statically and by the probe, and the existing password-login specs would fail loudly if the new
  flow ever hijacked the default one.

## 8.17 As built (#599) — the providers' cross-file references are pinned, not looked up

§8.16 closed one instance of a defect class and listed three survivors, all on the OAuth2
providers: `signing_key`, `authorization_flow`, `invalidation_flow`, each reached with
`!Find` at an object **authentik itself** creates. This closes them (NFR-SEC-1, NFR-TST-1,
D-7). Only
[`charts/authentik/files/beekeepingit.blueprint.yaml`](../../infra/helm/beekeepingit/charts/authentik/files/beekeepingit.blueprint.yaml)
and its two guards changed — no Go service, no client, no token, no requirement.

- **One of the three was genuinely silent, and §8.16 over-counted — corrected here.** All three
  FKs are `null=True` on the **model** (`core/models.py` 645/654, `providers/oauth2/models.py` 308),
  which is what #594/#599 checked. But the blueprint importer validates through the **API
  serializer**, and on `OAuth2ProviderSerializer` at 2026.11.1 that is where they part company —
  measured on the deployed serializer, not read off the source:

  | field                | `required` | `allow_null` | a null `!Find` therefore…                  |
  | -------------------- | ---------- | ------------ | ------------------------------------------ |
  | `signing_key`        | `False`    | `True`       | **validates** — silent, permanent null     |
  | `authorization_flow` | `True`     | `False`      | is rejected: `This field may not be null.` |
  | `invalidation_flow`  | `True`     | `False`      | is rejected: `This field may not be null.` |

  So `signing_key` was the real instance of §8.16's class, and the other two were already loud —
  by **upstream's serializer choice**, not by anything in this blueprint. They are pinned anyway:
  `signing_key` proves upstream is willing to leave such a field nullable, and if either flow were
  ever relaxed the `!Find` spelling would go silent with nothing here noticing.

- **The blast radius of the one that was silent.** `OAuth2Provider.jwt_key` returns
  `(client_secret, HS256)` when `signing_key` is null, and `JWKSView.get_keys` yields nothing, so
  the endpoint serves `{}`. A provider in that state looks configured in the admin UI and issues
  tokens happily — but every relying party that verifies signatures against the JWKS (the shared Go
  middleware §4, PowerSync, the admin app) is broken, permanently, with a `BlueprintInstance` row
  reporting `successful`. Reproduced exactly that way on the local cluster (below).

- **The fix is a PIN, not ownership — because these three cannot be owned.** #594 could copy the
  flow it needed. Here:
  - the certificate is created by `authentik/crypto/apps.py` at **boot** (`self_signed`, a
    `reconcile_tenant` hook), never by a blueprint. Owning it would mean committing a **private
    key** into a file that renders into a namespace-readable ConfigMap (NFR-SEC-1 forbids it —
    the same reason the federation credentials arrive via `!Env`), and generating one per Helm
    render would rotate the JWKS on every upgrade, invalidating every live token;
  - a second `designation: invalidation` flow would **re-arm §8.16's own second-order trap**:
    `ToDefaultFlow.get_flow` falls back to scanning that designation **ordered by slug** when the
    brand field is null, upstream's `default-brand.yaml` sets `flow_invalidation` with its own racy
    `!Find` under `state: created`, and any `beekeepingit-*` slug sorts ahead of
    `default-invalidation-flow`. Pinning adds **no flow**, so no designation's slug ordering
    changes and no new brand pin is needed — checked deliberately, because that is exactly the
    trap #594 hit;
  - copying the authorization flow would fork upstream's consent behaviour for no gain.

  The blueprint therefore carries three **identifiers-only** entries —
  `flow-default-provider-authorization`, `flow-default-provider-invalidation`,
  `cert-authentik-self-signed` — that declare nothing, and both providers reference them with
  `!KeyOf`. Same shape as `flow-default-authentication`, which #594 introduced for the brand pin.

- **Why an entry with no `attrs` is the loud spelling.** `Importer._validate_single` attaches the
  serializer to an **existing** row with `partial=True` — with no attrs, a no-op update — and
  otherwise validates a **create** in full. With no attrs a create can never validate:
  `FlowSerializer` requires name/title/designation, `CertificateKeyPairSerializer` requires
  `certificate_data`. A missing target is therefore `EntryInvalidError` →
  `BlueprintInstanceStatus.ERROR` → **no `last_applied_hash`** → retried on the next discovery
  pass, where `!Find` wrote a null once and never looked again. `Importer.apply()` is atomic, so
  nothing half-wired is committed in between. **The absence of `attrs` is load-bearing**, and the
  guard asserts it (along with the absence of `state:` — `absent` would _delete_ authentik's
  certificate, and `signing_key` is `on_delete=SET_NULL`); on the certificate the empty entry is also
  what keeps a private key out of the ConfigMap. That makes the two serializers' **required** fields
  a version-bump dependency in their own right: if either started defaulting them, a pin would invent
  the object rather than raise. Recorded on the watch-list in
  [oidc-integration.md §8](oidc-integration.md) next to the nullability table.

- **What "retried" costs, and why it is not a new bring-up risk.** `blueprints_discovery` is
  scheduled hourly (`ScheduleSpec(crontab=f"{fqdn_rand('blueprints_v1_discover')} * * * *")`) with
  `send_on_startup=True`, and a watchdog `Observer` watches the blueprint directory. Discovery applies
  a file again only when its hash differs from `last_applied_hash`, which is written only on success.
  So new content that fails is tried again within the hour, and a file stays in `error` only when the
  same content succeeded before (until the content changes or it is applied by hand). It does mean a
  file that references a not-yet-created object does not apply at all until it exists. That is **not** new: both flows were already `required=True`, so a lost race against
  authentik's bundled blueprints already failed the whole file (verified below, on the pre-fix
  spelling). The only behaviour this change alters is the certificate's — from "apply, silently
  broken, forever" to "fail, retry, correct". And the certificate is the least racy of the three: it
  comes from a `reconcile_tenant` hook that runs in-process at app-ready, ahead of the startup
  discovery task the worker picks up.

- **Applied in any order (#953).** Two things could still leave a fresh cluster without a login for up
  to an hour:
  - _A file applied too early._ The blueprint now starts by applying those of authentik's own files that
    it builds on, when what they create is missing (`authentik_blueprints.metaapplyblueprint` under a
    `!Condition`). Only when missing: applying a file locks its rows until ours has finished.
  - _A deadlock._ Since #941 our file updated the login flow first and a binding of
    `default-password-change` last; authentik's brand file updates the same two in the opposite order,
    and PostgreSQL cancelled ours. That binding is now `state: created`, so it is looked up and never
    written.

  `infra/ci/authentik-blueprint-order-test.sh` (Helm CI) forces these cases with the real image, and
  checks that a dependency which cannot be met is still an error.

- **The first-run deadlock (#956).** Authentik's first-run file (`flow-oobe.yaml`) takes the login
  stage and then the password-change write stage. Its login and brand files take them the other way
  round, and so does ours when it applies those files. PostgreSQL then cancels one of the two
  (`deadlock detected`). With a real worker on an empty database it happened in 3 of 24 first starts.
  No order in our file can avoid it, because authentik's own files disagree.
- **Our file against itself.** A first start can queue our file twice, and the worker has two threads,
  so the two runs can deadlock with each other (1 of the same 24 starts).
- **Cache rows.** Authentik keeps its cache in PostgreSQL, so saving a flow, group or policy binding
  also deletes cached flow plans and cached application lists inside the same transaction. With warm
  caches, as on a running cluster that is upgraded, ours and authentik's login or brand file can
  deadlock on those rows. With empty caches the same overlap does not.

  The order test forces the first and the third. `scaleway-up.sh` ends by applying our file once more
  if a deadlock stopped it
  ([`scw-blueprint-retry.sh`](../../infra/cluster/scw-blueprint-retry.sh)). That step runs only on a
  bring-up, not on an upgrade that Flux applies.

- **One worker thread (#956).** The chart sets `AUTHENTIK_WORKER__THREADS: "1"` for every
  environment, so no two worker tasks overlap and the three deadlocks above cannot happen between
  them. What runs outside the worker (a sign-in, the admin API, `ak` commands) can still collide with a
  task, and the retry step stays as a safety net.
  - _Cost._ Background tasks wait for each other. During an upgrade a mail can wait up to about 50 s
    (measured once, with the worker at half a CPU: median 15 s, longest 51 s; idle, 0.1 s), and a
    first start can take about twice as long.
  - _Restart._ A change to the Secret does not restart pods, so a running Authentik takes it only
    after its server and worker restart.
  - _Look at it again_ before setting up a SCIM, Google Workspace or Entra sync provider, an LDAP
    source or the enterprise account-lockdown stage. Their tasks wait for other tasks, and with one
    thread they would stall.

- **A second-order benefit, now structural.** Both providers reference **one** pin entry for the
  signing key. [oidc-integration.md §8](oidc-integration.md) records that the shared key is
  load-bearing — the admin app overrides `iss` to the beekeepingit issuer, so its tokens only
  verify against the beekeepingit JWKS — and that was previously two independent `!Find`s happening
  to agree. The probe now asserts both providers advertise the **same `kid`**.

- **How it was proven, on the cluster, with the race forced.** Against the local k3d cluster, by
  renaming the target away in the database and nulling the field — i.e. the state a cluster reaches
  when our file wins the apply race — driven through byte-for-byte the handling `apply_blueprint`
  performs (`blueprints/v1/tasks.py` 204–238), on the **rendered** ConfigMap content of both the
  pre-fix and post-fix blueprint:
  1. **Defect reproduced.** Certificate hidden, pre-fix file applied: `valid=True`,
     `applied=True`, status `successful`, `last_applied_hash` **stored** (so authentik would never
     re-apply it) — and `signing_key` null on both providers, `jwt_key` → `HS256`, and the live
     `JWKSView` for `/application/o/beekeepingit/` returning **`{}`**.
  2. **Fix verified in that identical state.** The post-fix file records
     `BlueprintInstanceStatus.ERROR` with **no** `last_applied_hash`, on
     `Serializer errors {'certificate_data': ['This field is required.']}` — the pin refusing to
     invent a certificate — and commits nothing.
  3. **Both flows checked separately**, with them hidden too: the pre-fix spelling was already loud
     there (the serializer's `may not be null`), and the post-fix one is loud on the **missing
     object itself**.
  4. **The retry an ERROR buys.** With the targets back, the post-fix file applies cleanly, and all
     six references resolve: both providers on the boot-created certificate, RS256, one RS256 `sig`
     key in each JWKS, **same `kid`**.
  5. **Loudness proven for each pin**, by pointing each `!KeyOf` at an entry id that is not in the
     file: `EntryInvalidError`, ERROR recorded, no hash, nothing committed — three for three.
  6. **The full federation probe passes** — 92 assertions, `PROBE OK` (79 before this change).
- **Both guard layers extended, and mutation-tested rather than assumed.**
  [`scripts/check-federation-source-posture.sh`](../../scripts/check-federation-source-posture.sh)
  now requires every OAuth2 provider entry to reach all three by `!KeyOf` at the pins **and to
  declare each of the three exactly once** (PyYAML takes the last of a duplicate key with no error,
  so `signing_key: !KeyOf …` followed by `signing_key: null` would otherwise pass while shipping the
  null); requires each pin to exist exactly once, identify the right object **inside its
  `identifiers:` block**, and carry no `attrs` and no `state:` (`absent` would _delete_ authentik's
  certificate, and `signing_key` is `on_delete=SET_NULL`); requires the pins to sit **above** the
  providers, since `!KeyOf` resolves backwards only; fails on any `!Find` reaching a pinned object;
  and fails on any `certificate_data`/`key_data` literal. The two `!Find` bans and the literal ban
  were widened after review: the former now match the **joined entry body** (this file already wraps
  long `!Find [` calls across lines, which a line-scoped rule read as clean) and the latter tolerates
  a quoted or flow-mapping key. A second security pass added two STRUCTURAL bans, both of which
  had let an entry evade the guard entirely rather than fail one assertion: an entry whose first key
  is not `model:` (YAML mapping keys are unordered, so `- id: … / model: …` is a valid entry
  authentik applies normally, and this guard — which splits on `^  - model:` — folded it into the
  previous entry and skipped it), and a mixed-case model name (`apps.get_model()` lowercases it, so
  `authentik_providers_oauth2.OAuth2Provider` applies normally while matching none of the
  `model ~ /^authentik_…$/` tests). Both `!Find` bans are now case-insensitive for the same reason,
  and the certificate pin — identified by a `name`, not a slug — must match up to its closing quote,
  since a bare boundary accepted `authentik Self-signed Certificate 2`. **45 drifts, 45 caught** —
  #599's 33 (each field reverted to `!Find` on either provider, in both the one-line and wrapped
  spellings; each pin deleted, duplicated, repointed or given attrs, including a private-key literal
  and a quoted one; `signing_key` dropped, mistyped, pointed at the wrong pin, shadowed by the longer
  key `jwt_signing_key:` — what `keyof()`'s new **left** boundary rejects — and overridden by a
  duplicate `signing_key: null`; `state: absent` on a pin; the pins moved below the providers; a
  provider and a source hidden behind an `id:`-first entry; a Django-cased model with a Django-cased
  `!Find`; the certificate pin repointed at a longer name) **plus #594's original 12 re-run**,
  because `keyof()` and the entry split both changed here and had to be shown not to weaken any
  assertion they already carried.
  [`infra/ci/authentik-federation-probe.py`](../../infra/ci/authentik-federation-probe.py) asserts
  the same properties **live** on both deployed providers — the certificate's identity, `RS256`
  (not the HS256 fallback), both flow slugs, exactly one RS256 `sig` key per JWKS, and the shared
  `kid` — and those assertions were themselves verified non-vacuous: with `signing_key` nulled on
  the cluster, **7 of them fail**; restored, they pass.
- **A wrinkle worth knowing on a version bump.** When an entry that contains a `!KeyOf` tag fails
  validation, the `EntryInvalidError` that surfaces names the **first** `!KeyOf` in that entry, not
  the one that failed: `_apply_models` logs the failing entry, structlog renders it, and
  `YAMLTag.__repr__` resolves the tag against an **empty** `Blueprint()` — which raises. Observed
  three times here (renaming any one pin id produced the same
  `KeyOf: failed to find entry with 'id' of 'flow-default-provider-authorization'`). It costs
  nothing operationally — the file is still recorded ERROR and retried — but read such a message as
  "an entry failed", not as "that specific reference is missing".

## 8.18 As built (#237) — Sign out ends the provider session, and comes back

**The defect.** Sign out did the client half correctly (§7, §8.5) and then stopped: the browser sat
on Authentik's "You've logged out of BeekeepingIT" interstitial and never returned to `/login`, and
the provider session behind it stayed alive, so the next sign-in completed with **no password**. The
second half is the one that matters — §7 promises logout revokes the **server-side SSO session**,
not just the local token cache (NFR-SEC-1) — and it was never true. Found by the walking-skeleton
e2e (#162/PR #234), whose logout test was `test.fixme`'d on it.

**One root cause, two symptoms.** Both providers' `invalidation_flow` is upstream's
`default-provider-invalidation-flow`, and at the pinned 2026.11.1 that flow has **no stage bindings
at all** — its whole upstream body is a designation, a name, a title and `authentication: none`
(`blueprints/default/flow-default-provider-invalidation.yaml`). `EndSessionView.get`
(`providers/oauth2/views/end_session.py`) deletes the provider's `AccessToken`s, plans that flow, and
appends an in-memory `SessionEndStage` **last**. With no stages of its own:

- nothing ends the authentik session, so `request.user.is_authenticated` is still true when
  `SessionEndStage.get_challenge` (`flows/stage.py`) runs — **symptom (b)**; and
- that stage only redirects when the plan carries `PLAN_CONTEXT_POST_LOGOUT_REDIRECT_URI`, which
  `EndSessionView.validate` sets **only if `provider.post_logout_redirect_uris` is non-empty**. It
  was empty, so the `post_logout_redirect_uri` both apps send was silently dropped and the stage
  fell through to its `ak-stage-session-end` challenge — **symptom (a)**.

**The fix, both halves, in the blueprint.**

- **(b) Session.** A `user_logout` stage (`beekeepingit-provider-invalidation-logout`) bound into
  that flow at order 10. `FlowPlanner` builds the flow's own bindings before `EndSessionView`
  appends `SessionEndStage`, so the logout always runs **first**; `UserLogoutStageView` calls
  Django's `logout()` (which flushes the session) and then `executor.stage_ok()`, which re-writes
  the remaining plan into the **new** session — so the flow survives its own session flush.
- **(a) Return.** `post_logout_redirect_uris` is **not a field** at 2026.11.1: it is a property over
  the provider's existing `redirect_uris`, filtered to `redirect_uri_type: logout`, while the
  authorize view matches the complementary `authorization_redirect_uris`
  (`providers/oauth2/models.py`). The logout allow-list is therefore **four** added entries on the
  PWA provider (`appOrigin`, `adminOrigin`, and a strict literal for each of the two localhost dev
  ports) and two on the admin provider — and it widens **no** authorization target, nor any CORS
  origin: every one of those URLs is already an authorization redirect URI on the same provider.

**Why a stage binding and not our own flow.** Owning a `designation: invalidation` flow would
re-arm §8.17's second-order trap: with `brand.flow_invalidation` unpinned, `ToDefaultFlow.get_flow`
scans invalidation flows **ordered by slug**, and any `beekeepingit-*` slug sorts ahead of
`default-invalidation-flow` — so authentik's own UI logout would silently start running our flow. A
binding adds no flow, so no designation ordering changes and no new brand pin is needed. Same shape
as §8.10's email-verification bindings and §8.13's idp-hint binding.

**Open-redirect posture (the reason this is a security change, not a UX one).** Declaring logout
URIs flips authentik from _ignore the parameter_ to **strict, fail-closed validation of it**, done
by authentik itself: a `post_logout_redirect_uri` matching none of the entries is a **400
`invalid_request`**, never a redirect; an `id_token_hint` becomes **required** alongside it; and
`FORBIDDEN_URI_SCHEMES` is rejected outright. Nothing in the list is user-supplied — the two origins
are this chart's own `global.appOrigin` / `global.adminOrigin`, so every environment overlay
allow-lists exactly its own hosts, and the dev exceptions are **strict literals, one per real dev
port** (`http://localhost:5175` for the Flutter client, `http://localhost:5174` for the admin Vite
server), rendered only when `global.environment` is `dev` (#835) — exactly the spelling and exactly the ports the **authorization** entries use since
[#822](https://github.com/TiagoJVO/beekeepingit/issues/822). No regex, in any spelling: matching is
`fullmatch`, so `http://localhost:.*` also accepts `http://localhost:@evil.example` — which a
browser resolves to `evil.example` with `localhost:` as userinfo — while `\\d+` allow-lists Unicode
decimal digits (`http://localhost:٤٥` matches) and raises inside `cors_allow`, and `[0-9]+` is a
bracketed netloc (below). A strict literal has no metacharacter at all, and it is also the only
form that grants a localhost origin real CORS on `/token` and `/userinfo`, since `token.py` builds
that allow-list from **all** `redirect_uris`, unfiltered. A new dev port is a deliberate edit to
the blueprint and to both guards.

**No redirect URI may contain `[` or `]`.** The bracketed spelling took the whole deployment down
on this change's first CI run.
Authentik derives its **CORS allow-list from `redirect_uris`** and `urlparse()`s **every** entry,
regex-mode included (`providers/oauth2/utils.py::cors_allow`); the image's Python raises
`ValueError: Invalid IPv6 URL` on a netloc with data before a `[` (`_check_bracketed_netloc`). One
bracketed entry therefore **500s every request carrying an `Origin` header** — the discovery
document included — so every browser sign-in failed with "Failed to fetch" while the in-cluster
readiness probe, which sends no `Origin`, reported the discovery endpoint healthy. The only symptom
was 15 of 25 e2e tests timing out. `scripts/check-logout-invalidation-posture.sh` rejects `[` or `]`
in **any** redirect URI on either provider, logout and authorization alike, and
`scripts/check-authorization-redirect-posture.sh` (#822) additionally validates **every** redirect
URI — logout-typed ones included — against one reviewed `<matching_mode> <url>` allow-list, which
is where the two localhost literals are enumerated.

**Why the admin origin is on the PWA provider.** The admin app signs out through **this**
application's `end_session_endpoint`, not its own: it is pointed at the beekeepingit **issuer**
(§8.5/#460), so oidc-client-ts discovers the endpoint under `/application/o/beekeepingit/` and
`application_slug` resolves to the PWA provider. Its `id_token_hint` verifies there because
`scope-admin-audience` already rewrites admin tokens to that issuer and the `beekeepingit-pwa`
audience — the two values `EndSessionView.validate` decodes the hint against. Declaring the list is
consequently **all-or-nothing**: any origin that legitimately signs out through an application must
be listed, or it regresses from an interstitial to a 400.

**The client half had to be bounded too.** The blueprint makes the provider do the right thing; it
cannot make the browser get there. `logout()` runs three best-effort steps before the front-channel
redirect — the local-store wipe, refresh-token revocation, and discovery — each wrapped in a catch
and each, until now, awaited with no bound. A catch only handles a **throw**: when the PowerSync
wipe simply never completed, sign-out was parked forever, with no end-session request, no
navigation, and a UI still showing the user signed in. The un-`fixme`'d e2e caught exactly that (a
confirmed "Sign out" click followed by 60s of zero network activity). All three are now bounded by
the same `_kAuthNetworkTimeout` that already keeps a dead link from parking boot restore (§8.14/#390),
with a regression test that injects a never-completing `clear()` and asserts the redirect is still
issued. The bound guarantees sign-out completes; it does not explain the stall, and when it fires the
local database is left un-wiped on a just-signed-out device — tracked as
[#836](https://github.com/TiagoJVO/beekeepingit/issues/836).

**The refresh token is revoked separately, and durably (#830).** Ending the SSO session does **not**
touch the 30-day `offline_access` refresh token: `EndSessionView.get` deletes only the provider's
15-minute `AccessToken`s, and `RefreshToken` deliberately shadows the `session` foreign key
(`providers/oauth2/models.py`). Only the client's own call to the revocation endpoint kills it, and
until #830 that call never worked — not only offline, as first reported, but **online too**.
openid_client's `Credential.revoke()` sees `client_secret_basic` in the discovery document and adds
an `Authorization` header; that forces a CORS preflight; and authentik's `TokenRevokeView`, unlike
its token and userinfo views, sends no CORS headers. From the PWA's own origin the browser therefore
never sent the POST. The failure was caught and logged as best-effort, and unit tests, which have no
CORS, stayed green.

[`token_revocation.dart`](../../client/lib/core/auth/token_revocation.dart) replaces it:

- **Deliverable.** The request identifies the public client in the form body, so it is a CORS
  "simple" request and needs no preflight.
- **Confirmed.** The gateway adds CORS headers for the app origin on that one route
  ([`revoke-route.yaml`](../../infra/helm/beekeepingit/charts/gateway/templates/revoke-route.yaml)),
  so the app can read the answer. Only a `200` counts as revoked. The route is separate from the
  rate-limited flow executor paths (§8.21), so a throttled address can still revoke.
- **Durable.** The token is recorded in `localStorage` (`bk.pending_revocations`, or in memory only if storage is refused) before the
  session's copy is deleted, attempted before the end-session redirect, and otherwise retried when
  the browser reports it is back online and on every later start.
- **Race-free.** A token refresh in flight during sign-out can no longer complete it backwards: the
  rotated token it returns is revoked instead of persisted. The same holds for a refresh in
  **another tab**, which sees the sign-out through the shared storage.
- **One refresh at a time (#889).** Callers in a tab share one refresh. A tab holding an older token
  uses the newer stored one if that belongs to the same user; signing in over an existing session
  revokes the token it replaces; and a rejection never deletes a token other than the rejected one.
  A refresh that outlives the 5s boot limit still stores its result.
- **Refresh-token families (authentik 2026.11).** Reusing an already rotated refresh token more than
  30 seconds later revokes every token of that sign-in. The blueprint sets
  `refresh_token_revoke_family_on_reuse` on both providers (only the PWA rotates), and
  `infra/ci/authentik-sign-in-pages-test.py` checks it (#1003).
- **Never the sign-in in use (#1008).** From authentik 2026.11 on, revoking any refresh token of a
  sign-in, a spent one included, ends them all. So each sign-in gets a random id in the shared
  storage (`bk.sign_in`), which renewals leave alone. A tab revokes its older token only when the
  stored one is another user's or has another id. The tokens are opaque, and `sid` and `auth_time`
  are shared by separate sign-ins of one provider session, so neither can tell. Two tokens of one
  user with no id (stored before #1008) count as the same sign-in: a wrong guess that way leaves a
  token its replacing sign-in has already revoked, a wrong guess the other way signs the user out.
  [`authentik-two-tabs-test.sh`](../../infra/ci/authentik-two-tabs-test.sh) checks it against a real
  authentik; it is run by hand, before an authentik update (last passed on 2026.11.1, #1003).
  The id stays needed: it is what keeps a tab from revoking the family it still uses. The spare
  token of an overlapping renewal (a browser without Web Locks, never stored) ends with the family
  at sign-out.
- **Honest offline.** If the provider is unreachable the app skips the end-session redirect and stays
  on the login screen. It used to navigate to the browser's error page.

_Why a signed-out token is kept on the device at all._ Only the token itself can revoke it. Deleting
it while offline would leave any copy made earlier redeemable for up to 30 days with nothing able to
stop it. Keeping it exposes nothing that was not in the same storage a moment before, and it is
bounded: no code path restores a session from it, it is deleted as soon as the provider confirms, and
it is dropped after 30 days, when it has expired anyway. Meanwhile someone with access to the
device's browser storage could still extract and redeem it, so the login screen says that the
sign-out is unfinished rather than implying otherwise.

**What sign-out still does _not_ do.** The guarantee is client-driven: if the app is never opened
online again on that device, the token lives until it expires. Making it server-side (a policy in the
invalidation flow deleting the session's `RefreshToken`s) was considered and not taken: it can only
run when the browser reaches end-session, so it does nothing for the offline case. An **offline**
sign-out also leaves the provider's SSO cookie in place, because the end-session redirect cannot
run ([#856](https://github.com/TiagoJVO/beekeepingit/issues/856) tracks one consequence). That
login session can still be used until it ends, at most 8 hours after sign-in. The **admin app**
keeps no retry queue for its refresh token (below). A second consequence of the strict
validation this section introduces: a **second admin tab** signing out after the first has no
`id_token` left to send (the first tab cleared the shared `localStorage` user store), and a
`post_logout_redirect_uri` without a hint is a 400. The admin app therefore skips the provider in
that case and only clears its own state
([#831](https://github.com/TiagoJVO/beekeepingit/issues/831), `admin/src/auth/signOut.ts`).

**By way of the cancel step ([#958](https://github.com/TiagoJVO/beekeepingit/issues/958)).** Up to
2026.5, `EndSessionView.dispatch` answered with a bare "Logout successful" page, and ends
nothing, whenever the browser's session held an unfinished flow (from 2026.11 it does that only
for the iframe callbacks of a running logout; read in the source, the cancel step stays). The self-service account page
starts one just by loading, so opening "Manage account" and then signing out left the SSO session
alive: the next "Sign in" needed no password. Both apps therefore send the browser to authentik's
own `/flows/-/cancel/`, with the end-session request in `next`. That view drops the unfinished flow
and follows `next`, which it accepts only as a path on its own host. The path is a config value
(`OIDC_SIGN_OUT_VIA_PATH`, `VITE_OIDC_SIGN_OUT_VIA_PATH`), like the account page's URL, so the apps
stay provider-agnostic (D-7); empty goes straight to the discovered endpoint.
`client/e2e/tests/sign-out-after-account.spec.ts` covers both apps against the live provider.

**Nothing replaces a sign-out that is leaving ([#1106](https://github.com/TiagoJVO/beekeepingit/issues/1106),
[#1108](https://github.com/TiagoJVO/beekeepingit/issues/1108)).** A new sign-in started before the
browser reached the provider would cancel that navigation, and the session still alive there would
answer it without a password. From the press of "Sign out" until the browser has left, the PWA
shows only a "Signing out" screen, never the sign-in page, and starts no sign-in. It returns to
the sign-in page when it cannot leave (offline, no end-session endpoint, a failure) and when the
page is shown again with "Back". The buttons of the sign-in page work the same way: all are off,
and the pressed one spins, until the browser leaves or cannot. The limit of all of this is
**20 seconds**: after that the app works again on a page that is still there, so on a very slow
link a new sign-in can again replace the navigation. That is accepted, so that nothing waits for
ever. It also covers only the tab that signs out: another open tab can still start a sign-in
while the sign-out is on its way. `client/e2e/tests/sign-out-race.spec.ts` holds the provider's first answer back to show it.

**Verified by.** [`scripts/check-logout-invalidation-posture.sh`](../../scripts/check-logout-invalidation-posture.sh)
(offline, `task repo:lint` → `task ci`) asserts the stage, its `!KeyOf` binding onto the pinned
upstream flow, that every provider carries a logout allow-list containing the origins it must accept
back, that **every** logout-typed entry is `matching_mode: strict` and names one of the four
reviewed targets (the two rendered origins and the two localhost dev ports — no regex, in any
spelling), and that no entry in the file owns an invalidation-designation flow. Review of the first
version showed those assertions were **structurally evadable** — the guard is only worth what it
rejects — so it now also pins the things that make an entry _mean_ what it reads as: exactly one
stage entry, one binding entry and one `redirect_uris:` block per provider, no
`state:`/`conditions:` on the stage, the binding **or either provider** (all three make an entry
present and inert — `absent` deletes, `created` skips the update on an environment where the object
already exists, a falsy `conditions:` skips the plan), no duplicate
`target:`/`stage:`/`url:`/`matching_mode:`/`redirect_uri_type:` keys (PyYAML is silently last-wins,
and a second `redirect_uris:` block that keeps the authorization entries while dropping the logout
ones leaves sign-in green and 400s every sign-out),
`matching_mode: strict` on **every** logout entry (under `fullmatch` a rendered origin read as a
`regex` turns every unescaped `.` into a wildcard and admits a neighbouring registrable domain), and
`invalidation_flow: !KeyOf` the pinned flow in **each** provider (repoint both and the binding hangs
off a flow nothing plans). Every key and value is read with **quotes tolerated on either side** —
`redirect_uri_type: "logout"` is the same entry to PyYAML, but a bare `: logout` pattern missed it,
so an `https://evil.example/.*` entry written that way was never recognised as a logout target and
never reached the allow-list assertion at all. And the list is walked by indentation, because a
blank line or a re-indented item used to end the walk and silently drop every entry below it. All of
it is mutation-checked against twenty-eight deliberately broken copies of the blueprint — binding
removed, allow-list removed, an `https://.*` target, an owned invalidation flow, stage removed,
`logout` flipped back to `authorization`, a bracketed logout regex, a bracketed authorization regex,
plus each evasion above in both its bare and its quoted spelling — and **all twenty-eight fail it**.

Those mutants no longer live in a reviewer's scratch directory: they are
[`scripts/test-logout-invalidation-posture.sh`](../../scripts/test-logout-invalidation-posture.sh),
which `task repo:lint` runs **alongside** the check — the posture #822's guard established, because
a guard that quietly stops looking is worse than no guard. Its 26 cases add four evasions a later
review found in the guard itself. A **quoted model** (`- model: "authentik_flows.flow"`, which
prettier preserves, so `format-check` did not launder it) bypassed the owned-invalidation-flow
assertion outright. A **top-level entry the walker did not recognise** (`- id:` before `model:`) was
folded into the previous entry and shipped a `regex https://evil.example/.*` logout target
unexamined. A **second binding onto the shared invalidation flow** was invisible to a count that
matched target _and_ stage — and one at `order: 0` runs before the logout stage and can send the
browser away with the SSO cookie intact. And a **policy binding** onto the logout stage binding is
`conditions:` by another name, since authentik skips a stage whose bound policies deny. All four are
now rejected. The guard additionally asserts it is reading the file the chart actually ships: it
hardcodes a path while the chart renders `files/{{ .Values.blueprintFile }}`, and `.Files.Get`
returns the empty string for a missing path while raising nothing — so a repointed value would
deploy an **empty** blueprint, with no provider and a 404 discovery document, while `helm lint`,
`helm template` and every posture guard stayed green.

Live, the logout e2e in
[`client/e2e/tests/slice.spec.ts`](../../client/e2e/tests/slice.spec.ts) tries to redeem the
signed-out refresh token, after an online and after an offline sign-out, and requires
`invalid_grant` (#830). It is also un-`fixme`'d and extended
past a reload (which only ever proved no **local** credential survived) to **start a new sign-in**
and require the IdP's own credential form — the only observable proof the SSO cookie is gone.

**The admin app (#891).** It now holds a refresh token too (§7), in `localStorage`, shared by the
browser's tabs. Ending the provider session does not end it, so the app revokes it at sign-out,
after forgetting it and before the redirect, and also when a sign-in replaces it, through the gateway route that makes the answer readable to it as well as to the
PWA. The attempt is best effort and waits at most 5 s: if it fails, the browser forgets the token but
it stays redeemable until its 7h45 are over. Unlike the PWA, the online-only admin app keeps no
retry queue. Signing out in one tab reaches the others at their next renewal, when they find the
store empty. `client/e2e/tests/admin-session.spec.ts` signs out and requires `invalid_grant` for the
token.

**The login at authentik also ends 8 hours after sign-in.** The admin app's 8 hours cap its tokens.
The session behind them, at authentik, has its own limit: both login stages set
`session_duration: hours=8`. That covers password sign-in, both enrollment flows (they share the
stage) and a returning Google user. The limit is absolute. A token refresh, userinfo or revoke call
does not extend it. When it ends, "Sign in" asks the person to sign in again. The field app keeps its
own 30-day refresh token, which does not depend on that session.

What this means:

- The admin app's last password can be up to about 16 hours old. A sign-in late in the login session
  still gives a full 8-hour admin session. It cannot chain further.
- Closing the browser no longer ends the login. Signing out ends it, and so do the 8 hours.
- An offline sign-out leaves the login session in place for up to 8 hours.
- Somebody who signs in with Google may not type a password while their Google session is open.
- Sessions already open when this is deployed keep the old behaviour: they last until the browser is
  closed, the user signs out, or a day passes without use.
- When two tabs of one browser sign in as two different people, authentik drops the limit for the
  second one, who gets the old behaviour.
- An operator's recovery link signs in without this stage, so the limit does not apply to it, and
  asks for no second step (§8.28).

`scripts/check-authorization-redirect-posture.sh` holds the setting on both stages,
`infra/ci/authentik-blueprint-order-test.py` checks it in the database, and
`client/e2e/tests/admin-session.spec.ts` checks the expiry of the session cookie.

### The account page shows no username (#816)

`username` is written once, at enrollment: by the person for a password sign-up, by the resolver
for a Google one. After that only an operator may write it. The account page's prompt is ours
(`beekeepingit-user-settings`): name, email, locale and a **hidden** username, which authentik
overwrites with the account's value, so a submitted one is ignored, not refused. It keeps
authentik's `default-user-settings-authorization` policy, which refuses an email change and, with
`SystemSettings.default_user_change_username` off (the default, checked by
`infra/ci/authentik-abuse-probe.py`), a changed username too.

## 8.19 As built (#648) — the IdP surfaces look like this product

**The finding.** Every Authentik page a user passes through was stock: the red **authentik**
wordmark, a stock photograph background, a Bootstrap-blue primary button and a "Powered by
authentik" footer, with `Log in to continue to BeekeepingIT` as the only string naming this
product. That is a security finding, not a polish one (FR-ONB-1, FR-UX-1, NFR-SEC-1). The sign-in
page is the **one** page in the product where a user types a password, and the app hands them to it
on a **different hostname** — a page that looks like another product on an unfamiliar host is
exactly the shape of a phishing hop, and we were teaching users to accept it. It also broke the
prototype's "honey is the only primary action" rule at the worst possible place: the primary control
of the auth flow was blue.

**One brand row skins four surfaces.** `authentik_brands.brand` for `domain: authentik-default`
applies to everything Authentik renders under that brand, so the sign-in flow
(`default-authentication-flow`), the enrolment flow (`beekeepingit-enrollment`), the flow executor's
post-submit end pages and the Django-rendered static pages (`.ak-static-page`) are all branded by the
single entry the blueprint already carried for `branding_title`. The flow executor and the static
pages are two different renderers, so both grounds are painted or the theme changes under the user
mid-journey.

**The brand must be the default (#957).** Authentik serves its built-in brand unless a row has
`default: true`, however complete ours is. Ours sets it when no other brand is the default, and leaves
an operator's choice alone. It also pins the sign-in, sign-out and user-settings flows, because
authentik's own `default-brand.yaml` cannot repair a row that already exists (`domain` must be unique).
On an environment that was in that state, that file can stay in `error`; nothing depends on it.

**Why the branding is mostly CSS.** `branding_logo`, `branding_favicon` and
`branding_default_flow_background` are `authentik.admin.files.fields.FileField` — a plain `TextField`
carrying `default_validators = [validate_file_name]` — whose value must **name** something the
**Authentik pod** can serve. The Authentik workload is an external Flux `HelmRelease` in the
`beekeepingit-gitops` repo (ADR-0012/ADR-0016), so a file reaches it only through a mount there, and a
value the serializer rejects fails the **whole** blueprint (`Importer.apply` is atomic: no provider, no
application, no login). So the colours and the flow pages' logo live in `branding_custom_css`, inlined
as `data:` URIs through Helm's `.Files.Get` — the password-entry page must fetch **nothing** from a
third party or from another origin, and keeps its logo without the mount. The tab icon and the account
page's logo are what CSS cannot reach, so those two are mounted files (§8.20).

**The look (#1082).** `attributes.settings.theme.base: dark` fixes the dark theme whatever the device
asks for (a plain `theme: dark` is ignored). It is per brand, so Authentik's admin pages are dark too.
Colours are set on PatternFly's variables, with class rules only where no variable reaches. The flow
pages' ground is the app's sign-in ground (plum 700). They show the product logo
(`beekeepingit-on-dark.svg`, given a width and height at render, #1079). The one honey button is the main one: the promoted
Google button is outlined. Authentik calls CSS injected into its components deprecated, so look at the
pictures that `client/e2e/tests/sign-in-look.spec.ts` saves (the `sign-in-look` artifact of
`helm-e2e`) at every version bump.

**What this branding is, and is not.** `branding_custom_css` is served **unauthenticated** by the
brand API — it is public, and trivially copyable by anyone building a lookalike. So this is a
**consistency** control, not the anti-phishing control: the product looks like itself everywhere, so
"this doesn't look right" becomes a signal a user can act on. The durable controls are the origin plus
TLS, and the password manager's origin matching (later, WebAuthn's origin binding). Read §8.19 that
way rather than as a claim that a branded page is a safe page. The same fact is why nothing in that
field may ever be conditional on identity.

**Two silent rewrites this CSS has to survive** (both found in review, both now guarded). Authentik
does not serve the field verbatim: `brands/utils.py` applies
`custom_css.translate(_json_script_escapes)` before `base/skeleton.html` writes it into a `<style>`
element, mapping `<`, `>` and `&` to the literal sequences `<`, `>`, `&`. CSS reads
`\u` as an escaped literal `u`, so a **child combinator does not survive**:
`.pf-c-login__main-footer-links-item>a` reaches the browser as the single class
`.pf-c-login__main-footer-links-itemu003Ea` — valid CSS, no console error, and the D-18 hit-target
floor on those links silently gone. Text colours are not set on `body`: they are PatternFly's variables,
so each component keeps its own pairs.

**Every value is the app's own.** The CSS this replaced used `#E8B979` on `#1a120b` — two hexes that
appear nowhere in the app. They read as brand colours and were nobody's brand. Every hex on both
branded surfaces is now a token in
[`client/lib/theming/brand_tokens.dart`](../../client/lib/theming/brand_tokens.dart) — honey
`#FCAE1A` / honeyHover `#FFC24D` / onHoney `#3A2E14` / plum700 `#50446D` / cream `#F6F3EC` on the
flow pages, plus paper, ink, muted, hairline, plum950 and plum800 in the mails — which is the file that carries the
measured contrast ratios and the role rules, so the primary control on the password page is the
**same** honey fill as the app's `PrimaryActionButton`. The faces are the app's: Archivo, with
Playfair Display for page titles, the client's own files as whole WOFF2 copies in `files/fonts/`,
inlined as `data:` URIs. Authentik serves a media file only at a signed address that expires, which
static CSS cannot hold, and a Google Fonts `<link>` on the password page would leak every sign-in to
a third party. The system stacks stay as fallback.
Accessibility (D-18) rides along — stock PatternFly controls are ~36px and the flow footer links have
no hit box, so a 44x44 floor and a 3px `:focus-visible` ring are applied to these pages too.

**The mails.** Our templates in `files/email/` are served because Django searches
`TEMPLATES[0]["DIRS"]` — `[CONFIG.get("email.template_dir")]`, i.e. `AUTHENTIK_EMAIL__TEMPLATE_DIR`
— **before** the per-app loader, so each email stage keeps pointing at the same template **name** and
nothing about the flow changes. That direction is deliberate: if a file is not mounted, Authentik's
own template renders and mail still goes out. An error in a file does stop the mail, and with it every
sign-up (#973), so the posture check refuses a tag Django would misread, the pages test renders every
mail in both languages and `authentik-abuse-probe.py` reads a delivered one.

Every mail `{% extends %}` our own `beekeepingit_frame.html`, never upstream's `email/base.html`:
those block names are internal API that moves between releases, and that file carries the logo and
footer of another product. The frame holds the logo on a cream plate, the card, the text under it, the
language of the mail and dark-mode rules (`prefers-color-scheme`, on palette pairs; the button stays
honey). A mail app that drops `<style>` shows the light mail. Outlook's desktop app squares the
corners, and its width and dark mode are only known by looking. Each mail has a `.txt` with the same
words and the link on its own line, with `autoescape off` so that the link stays whole.

**The logo in the mails (#1079).** Each mail shows one picture,
`{appOrigin}/brand/email-logo.png`: the logo for light grounds on its own cream, drawn by the icon
generator. The ConfigMap fills the address in at render (`replace`, never `tpl`: the files are Django
templates). Gmail and Outlook block `data:` images, and Authentik's `cid:logo` attachment reads a
file from its own image, which only a mount in the gitops repo could replace. A mail app that blocks
images shows the styled `alt` text, "BeekeepingIT by Melargil". The trade-off: loading the picture
shows our own server an IP address and a time, unless the mail app proxies it. Nothing identifies the
reader, since the address is one constant, with no query and no referrer. An environment whose app
address is wrong or down shows the text. Every mail takes it from the frame (#1084), the invitation
from `APP_BASE_URL`.

**i18n (NFR-I18N-1, D-34).** The only literal on the flow pages is the product name (also the logo's
alternative text). The mails carry our own words in both languages, chosen by the language Authentik
renders them in; the two stage mails keep Authentik's subjects, which its `pt_PT` catalogue
translates (see §8.10 — `pt-PT` negotiates to `pt`, and Python's gettext expands `pt` to `pt_PT`).
The flow titles are set per request (§8.27). Authentik's own texts in the web interface ship in
`pt-BR` but no `pt-PT` ([#1083](https://github.com/TiagoJVO/beekeepingit/issues/1083)); re-check on a
version bump.

**The sign-in title stays ours (#955).** Authentik's login file writes "Welcome to authentik!" each
time it is applied. The `beekeepingit-login-title` policy, on the sign-in flow next to the
`beekeepingit_idp` redirect, sets "Sign in" back on every sign-in page. When it has to do so while
an apply holds that flow's row, the page waits for the apply to finish, which we accept. Only the first view after an
overwrite shows the other title.

**The sender.** `authentik.email.from` became `fromName` + `fromAddress`, rendered as
`BeekeepingIT <address>`. The display name is branding and is decided here — a confirmation mail
whose sender reads as a bare address on an unfamiliar domain is the same phishing-shaped hand-off one
surface further on. The **address** is set per environment
([#417](https://github.com/TiagoJVO/beekeepingit/issues/417)): staging sends from
`no-reply@mail.beekeepingit-rc.melargil.pt`, while dev/CI keep the unroutable `.local` default.

**The post-logout page, deliberately deprioritised.** #648's criteria were written when signing out
parked the browser on Authentik's `ak-stage-session-end` interstitial. [#237](https://github.com/TiagoJVO/beekeepingit/issues/237)
(§8.18) removed that: sign-out now redirects straight back to the app, so a user on the happy path
never sees the page. It is still branded — it is a `.ak-static-page` and the same brand row paints it,
at zero extra cost — but it is deliberately not the surface any of the work above was shaped around,
and no live check is spent on it.

**Guard.** [`scripts/check-authentik-brand-posture.sh`](../../scripts/check-authentik-brand-posture.sh),
run by `task repo:lint`, asserts one live, unquoted, un-gated brand entry (a quoted model name,
`state: absent` and `conditions:` are each a way to look present and do nothing — see §8.18), its
`default` line and three pinned flows, the dark theme, the logo equal to
`docs/brand/logos/beekeepingit-on-dark.svg`, inlined on the sign-in pages with a size and a text
alternative, the primary control filled with honey and the Google button outlined, every hex present as a token in `brand_tokens.dart`, the tab icon
byte-identical to `client/web/icons/Icon-192.png` (Helm's
`.Files.Get` returns the **empty string** for a missing path and raises nothing, so a renamed file
ships an empty data URI and a green render), the email override wired, every mail in the one frame
with a text part, its own words in both languages and no other product's name, the organizations
service's copy of the frame equal to it, and the sender still split. Since #858 it also pins `email.templateDir` **by value** (§8.20)
and checks the three brand image fields against Authentik's own `validate_file_name` whenever they
are set. Its negative cases run with it
([`scripts/test-authentik-brand-posture.sh`](../../scripts/test-authentik-brand-posture.sh)), for the
same reason the logout and redirect guards carry theirs: a textual guard can stop looking without
saying so — and since #858 it also carries an `expect_accept` half, because a guard tested only on
rejections drifts into rejecting everything.

## 8.20 As built (#858, #859) — the branded mail actually renders, and the tab icon

**The mount.** #648's branded `account_confirmation.html` was inert for as long as nothing mounted
it. The chart renders `ConfigMap beekeepingit-authentik-email-templates` and sets
`AUTHENTIK_EMAIL__TEMPLATE_DIR=/templates`, but only the external HelmRelease
(`beekeepingit-gitops`, ADR-0012/ADR-0016) owns a pod. It now declares the ConfigMap under the
upstream chart's `global.volumes` / `global.volumeMounts`, which chart `2026.11.1` concatenates into
**both** the server and the worker deployment — the worker sends the mail, the server renders the
admin-UI preview, and one entry keeps the two from drifting apart.

**Why the mount is one directory deep.** `mountPath` is `/templates/email`, not `/templates`, and the
depth carries two arguments. Django resolves the template by the name the email stage asks for,
`email/account_confirmation.html`, and a ConfigMap key cannot contain `/`; mounting the whole
ConfigMap a level deeper lands every flat key at `email/<key>` with no `items:`/`path:` list to keep
in sync across two repos, so a second template ships by dropping a file in
`charts/authentik/files/email/`. And `email.template_dir` becomes `TEMPLATES[0]["DIRS"]` — Django's
search path for **every** render, searched ahead of the per-app loader — so at `/templates` every key
of this ConfigMap would sit in front of every top-level-named Authentik template, while at
`/templates/email` the shadowable namespace is confined to `email/*`. `subPath:` was rejected: a
subPath mount is a one-time copy that never receives ConfigMap updates. The ConfigMap is mounted
`optional: true`, so a missing one leaves the directory empty and Authentik's bundled template
renders — unbranded mail, never no mail, and never a pod stuck in `ContainerCreating`.

**`/templates` is now a cross-repo contract** and `check-authentik-brand-posture.sh` pins the value,
not just the key: moving it in this repo alone lands the mount where Django never searches, and
nothing in either repo says so. Two other things do not announce themselves either — a ConfigMap
whose keys stop being flat base names, and a first render before the file arrives (with `DEBUG` off,
Django's `cached.Loader` caches a resolved template per name for the life of the process, and kubelet
projecting a ConfigMap into a running pod does not restart it, so the chart tag carrying the ConfigMap
must reach a cluster before the mount does). The verification is a captured mail in the Mailpit sink,
never a pod that came up.

**A changed mail needs a restart.** With `DEBUG` off, Django keeps a loaded template for the life of
the process, and nothing restarts Authentik when the ConfigMap changes. After a release that changes
a mail, the owner runs `kubectl rollout restart` on the Authentik server and worker; until then the
old words go out, and a mail that extends a new frame can still find the old one.

**CI proves it (#863).** `infra/ci/authentik-abuse-probe.py` reads the real confirmation and
reset mails from Mailpit and fails without the honey fill `#FCAE1A` and the logo's address, which
Authentik's own templates do not have. The failure says which link broke: `AUTHENTIK_EMAIL__TEMPLATE_DIR` unset, nothing
mounted at `/templates/email`, or the folder lacking the file (the optional mount leaves it empty
when the ConfigMap is missing).

**The tab icon (#859) and the logo (#1082).** The brand sets `branding_favicon:
beekeepingit/favicon.png` and `branding_logo: beekeepingit/logo.svg`, two media files. The account page
shows the logo, served and undone like the icon below. The chart renders the icon (the app's 192px
mark) and the logo into `ConfigMap beekeepingit-authentik-media`, and
`beekeepingit-gitops` mounts that, read-only and `optional: true`, at `/media/public/beekeepingit` on
the Authentik pods: media folder `/media` (`/data/media` links to it) and tenant schema `public`, both
checked on Authentik 2026.11.1. Authentik writes `<link rel="icon">` into the page server-side and
serves the file from its own origin, at `/files/media/public/beekeepingit/favicon.png?token=…` (the
token lasts 15 minutes; a reload gets a new one). The sign-in, sign-up and sign-out pages, the account
page and the error page all carry it. `helm-e2e` fetches the icon from the sign-in page's own link
(`infra/ci/authentik-abuse-probe.py`), and `scripts/check-authentik-brand-posture.sh` keeps the brand
value, the ConfigMap name and the key in step.

- **Without the mount** the blueprint still applies and people sign in; the icon address answers 404
  and the tab shows the browser's generic icon (not Authentik's). This is also the state of an
  environment whose gitops values lag behind the chart. A ConfigMap that appears after the pod started
  is projected into it without a restart.
- **The names are a cross-repo contract.** Change the folder, the ConfigMap or the key only together
  with `beekeepingit-gitops`.
- **The mount sits inside the media folder.** Uploading files in the admin interface needs storage
  mounted at `/data` or `/data/media`, which no environment has. Whoever adds it must move this mount
  with it, or the icon disappears.
- **Undo.** Authentik keeps a value that is removed from the blueprint. To go back, set
  `branding_favicon: /static/dist/assets/icons/icon.png` in the blueprint, and change rule 8 of
  `scripts/check-authentik-brand-posture.sh` and its tests in the same pull request, else the guard
  refuses the undo.

What the three image fields accept (`validate_file_name`, `authentik/admin/files/validation.py`):

| Value shape                    | Backend              | Served as                                              |
| ------------------------------ | -------------------- | ------------------------------------------------------ |
| `/static…`                     | `StaticBackend`      | `{web.path}{name}` out of the pod's `web/dist`         |
| `http:…` `https://…` `fa://…`  | `PassthroughBackend` | returned to the browser verbatim                       |
| `^[a-zA-Z0-9._/-]+$`, relative | media `FileBackend`  | `/files/{usage}/{schema}/{name}?token=…` (signed, 15m) |

Rejected: no `//`, no `..` component, not absolute, not leading `.`, not empty. So a `data:` URI and an
absolute pod path such as `/templates/email/favicon.png` are rejected. An `https://` URL is accepted by
Authentik and refused by our guard: `auth.<env>` and `app.<env>` are different origins, so it would make
the **password-entry page** fetch a subresource from another one on every sign-in (NFR-SEC-1).

## 8.21 As built (#416) — abuse controls on sign-in, registration and verification mail

Abuse protection for the unauthenticated flows (NFR-SEC-1). It is not usage quotas: NFR-RL-1 stays
deferred by D-4.

**What Authentik does by itself, read from the source at 2026.11.1.** Less than its settings suggest:

| Surface           | Built in                                                                                                            | Gap                                                                                                                                                                                                                                                                                                      |
| ----------------- | ------------------------------------------------------------------------------------------------------------------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Failed sign-in    | Lowers a reputation score, writes a `login_failed` event, and `failed_attempts_before_cancel` (5) restarts the flow | `failed_attempts_before_lockout` can lock the password, but is off (0) by default. No default policy reads the score. A restart is not a lock. The restart check compares score _drops_ while the score is clamped at −5, so after five failures from an address it stops firing: guessing was unlimited |
| Verification mail | The first send and the resend are limited to 5 per 5 minutes per address (`EmailStage`)                             | Counts each exact address apart, so every `+tag` starts again, and forgets after 5 minutes                                                                                                                                                                                                               |
| Registration      | Nothing                                                                                                             | Unlimited accounts                                                                                                                                                                                                                                                                                       |
| Password reset    | Nothing: there was no flow. #883 added one (§8.24)                                                                  | Its mail carries the throttle below                                                                                                                                                                                                                                                                      |
| API               | Django REST throttle at 1000 requests per second                                                                    | Too high to matter                                                                                                                                                                                                                                                                                       |

**The controls.** The first two live in the blueprint and never limit by IP address alone, so an
unknown client address cannot lock everybody out. The third needs real addresses.

| Control         | Limit                                                                                                                                                                             | Effect when hit                                                            |
| --------------- | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | -------------------------------------------------------------------------- |
| Sign-in lockout | 10 failures for one account from one address in 15 minutes                                                                                                                        | That account is refused from that address, correct password included       |
|                 | 30 failures for one account from all addresses in 15 minutes                                                                                                                      | Refused from every address the owner has **not** signed in from before     |
| Mail throttle   | 5 unexpired one-time links (about 31 minutes), and 10 mails in 24 hours, per **mailbox** (case and `+tag` ignored), across all accounts, flows and resends                        | No mail is sent and, at registration, no account is created                |
| Daily ceiling   | Where set (staging: 100 each), per 24 hours over the **whole environment**: verification mail (`authentik.email.dailyCeiling`) and invitation mail (`services.smtp.dailyCeiling`) | Sign-up is refused; an invitation answers `429` with a fixed `Retry-After` |
| Gateway, per IP | Flow API: bursts of 100 requests, at most about 195 a minute. Registration flow, own bucket: bursts of 50, at most about 50 a minute                                              | `429` from Traefik; the rest of the auth host is unaffected                |

- **Every lock ends by itself.** Counts are sliding windows over Authentik's event log and flow
  tokens. Refused attempts are not counted, so a lock does not extend itself. The lockout also covers
  the second-step pages (§8.28), after the password or Google, where only the per-address rule
  applies. After Google it counts wrong codes only, so wrong passwords cannot close that way in.
- **The current password on the change page** (#947) is under the same lockout.
- **A password reset never refuses** (§8.24): past the mail limit or the daily ceiling it sends
  nothing and shows the same "Email sent" page.
- **Checked on every attempt.** The policies run on each request to the password, MFA and email
  stages, so prompts opened before a lock are locked too. How they deny without ever being able to
  _skip_ a stage is explained in the blueprint section's header.
- **Traefik's limit is a burst limit.** It forgets a client that stays idle for 1 + 1/rate seconds,
  so the configured average alone does not bound anyone; the numbers above include that. The
  reverse also holds: an address that never goes quiet for 31s (61s for registration), such as a
  busy shared network, gets only 2 requests a minute (1 for registration) once its burst is spent.
- **Superusers are not exempt**, because the admin account is the one most worth guessing. The
  guards against locking an operator out are the short window, the known-address exemption (only where
  client addresses are real, see below), and a
  break-glass link that bypasses the sign-in flow:
  `kubectl exec deploy/authentik-worker -- ak create_recovery_key 10 akadmin`. The same applies to the
  `platform-operator` account ([steps](../../infra/README.md#the-platform-operator-account-899)).
- **If a policy errors, the stage runs normally.** Sign-in then works without the limit rather than
  failing for everyone, and Authentik logs a `policy_exception` event.
- **No CAPTCHA**: the sign-in page loads nothing from third parties (§8.19).

**Real client addresses.** The gateway limit keys on the peer address Traefik sees, never on a
client-supplied header, and the lockout uses the address Authentik records. Kapsule's Load Balancer is
a TCP proxy, so without help both would be one internal address for every visitor: one person could use
up everyone's sign-ins, and ten wrong passwords would lock an account for everybody. Three settings
carry the real address through, and all three are needed
([#882](https://github.com/TiagoJVO/beekeepingit/issues/882)):

| Hop                      | Setting                                                                                                                                                                                  | Where                                                                 |
| ------------------------ | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | --------------------------------------------------------------------- |
| Load Balancer to Traefik | PROXY protocol v2 on the Load Balancer                                                                                                                                                   | `infra/cluster/scw-cluster-prereqs.sh`, on for every Scaleway cluster |
| Traefik                  | Reads it only from private and CGNAT peers (`proxyProtocol.trustedIPs`)                                                                                                                  | same                                                                  |
| Traefik to Authentik     | `AUTHENTIK_LISTEN__TRUSTED_PROXY_CIDRS` must cover the pod network. Authentik's default list has no `100.64.0.0/10`, which Kapsule allows for pods, and it then ignores Traefik's header | gitops, `apps/{staging,prod}/authentik-helmrelease.yaml`              |

- **In-cluster calls to the public hosts** (cert-manager's HTTP-01 self-check) keep working. With PROXY
  protocol on every port, Scaleway's controller publishes the address with `ipMode: Proxy`, so those calls
  go through the Load Balancer; Traefik also accepts connections that carry no PROXY header.
- **Forging an address** takes a connection from inside the cluster or its private network. Kapsule's
  default security group blocks the node ports from the internet; opening them would let anyone forge.
- **Order on a cluster**: real addresses first, limits second. Run `cluster-ops`, confirm that a failed
  login's event shows a public address, then release the chart with the limits.
- **Switching it off**: `TRAEFIK_PROXY_PROTOCOL=false` on the gate environment, then `cluster-ops`. Turn
  `gateway.authRateLimits` off first. On a running cluster either direction can drop connections for a
  moment, while the Load Balancer and Traefik disagree.
- **People behind one address** share the gateway limit: about 12 sign-ins in quick succession use up the
  burst. The numbers were kept for staging; raise `burst` if a real shared network hits them.

**Where the gateway limit is on.** In every environment, by its own overlay; the chart default stays off,
because a gateway that cannot see real addresses must not have it.

- **dev/CI**: k3d hides client addresses, so all local browsers share one bucket. The
  flow API's burst is 300 there, because the whole browser suite signs in through that bucket.
- **staging**: on, and checked live on 2026-12-26 with v0.0.1-rc19 (#882). Failed logins from two networks
  recorded two public addresses, and while one network got `429`, a login from the other succeeded.
- **prod**: configuration only. There is no prod cluster, so it is **not tested live**. When one is
  brought up, confirm that a failed login's event shows a public address before real users arrive.

**Residual risks.**

- Someone can deliberately trip the limits for a victim: block their sign-in from unfamiliar
  addresses, or use up a mailbox's daily mail. They can repeat both. Google sign-in and existing
  sessions are unaffected. A blocked mailbox leaves an unverified account without its link, and
  anybody, verified or not, without a password reset, for up to 24 hours.
- Reset mails are not counted when a sign-up or a sign-in decides (§8.24), so a mailbox and the
  daily ceiling can see up to twice their limit: resets first, then the other mails.
- Failing through an account's email address also locks its username, so someone who knows both can
  confirm they belong together.
- One guess against each of many accounts is only slowed by the gateway limit.
- **Timing tells whether an account exists**, on sign-in and on password reset. For an unknown name
  Authentik hashes a throwaway password; for a known one it does not, and then a reset also makes a
  link and renders a mail. The pages are identical; the response times are not. Accepted: a hash for
  known names would not cover the second part.
- Provider-specific aliases, such as dots in Gmail addresses, count as separate mailboxes.
- Requests in flight at the same instant can overshoot a limit by a few.
- A network that shares one public address shares the gateway limit.

**Tests.** `scripts/test-auth-abuse-posture.py` (in `task lint`) guards the wiring and runs the policy
code against in-memory data. In `helm-e2e.yml`, `infra/ci/authentik-abuse-probe.py` drives the live
server from several client addresses (and checks the password rule of §8.11), and a last step checks the gateway's `429` after the browser
specs have passed under the same limits.

## 8.22 As built — the web session on a shared browser

Tabs and users of one browser share `localStorage` and the local database. These rules are
in [`auth_controller.dart`](../../client/lib/core/auth/auth_controller.dart).

**Stored tokens are inherited by a renewal only (#843).** A refresh response may omit the
`refresh_token` or `id_token`, and the stored one then still holds. A sign-in inherits
neither, because what is stored may be another user's: without an `id_token` it is a failed
login (the new refresh token is revoked and nothing is stored), and without a
`refresh_token` it signs in and removes the stored one.

**One tab redeems the stored token at a time (#916).** The provider rotates the token on use,
so two tabs sending the same one could both be signed out. A refresh checks storage, runs
discovery, takes the `bk.refresh` [Web Lock](https://developer.mozilla.org/en-US/docs/Web/API/Web_Locks_API)
and reads storage again before it sends anything. A lock that is not free within 10 s is
treated as a network failure: the session is kept and the refresh is tried again later.
This also covers a second refresh in one tab while an earlier one hangs. The holder aborts a
token request with no answer after 60 s, which frees the lock; the abort itself signs nobody
out. If the provider had already rotated the token by then, the next try is rejected and the
person signs in again, with their local data kept. A browser
without the API refreshes as before. A start that gives up on a refresh resolves signed out,
not stale, when the stored refresh token is gone by then.

**A tab ends when another takes over (#982).** When another tab signs out, or signs in as
someone else, this tab ends its own session: on the browser's `storage` event, and again in
`accessToken()` before anything else, so sync gets no token even offline. It happens when the
stored refresh token is gone (ignored for a session that never had one) or the stored id token
names another user, which is why the id token is written first. The tab revokes its own token,
leaves the stored ones alone, and closes the local store without emptying it. A sign-out in a
tab whose user has been replaced does only that: no wipe, no token removal, no redirect
([sync.md §3.5](sync.md#35-local-data-lifecycle--purge-on-logout-membership-loss--subject-change-125-664)).

**The callback parameters leave the address alone otherwise (#912).** After the code
exchange the app removes `code`, `state`, `session_state` and `iss` from the address as it
is then, keeping the `#` route and the history entry's state.

## 8.23 Signing up and signing out with a session left behind (#981, #856)

**Sign-out after the login session has ended** (after 8 hours, or when the other app signed out
first). Authentik's end-session page takes an anonymous visitor through the invalidation flow and
back to the registered return address; it never shows the sign-in page, whose "Sign up" link and
confirmation email would carry the previous person's `id_token_hint`. A refused address or hint
gets authentik's error page (HTTP 400), with no redirect. Authentik does this by itself from
2026.8; up to 2026.5 our own `beekeepingit-signed-out-redirect` policy did it, removed in #1003.

**"Create account" with an old login still open.** A logout stage runs first in
`beekeepingit-enrollment`: the old login ends and the form shows. On a shared phone that login may
be somebody else's. Opening the sign-up link while signed in therefore signs that person out, which
authentik's own sign-out link already allows.

Both are checked against a real authentik by `infra/ci/authentik-sign-in-pages-test.py`.

## 8.24 As built (#883) — resetting a forgotten password

"Forgot password?" on the sign-in and password pages opens `beekeepingit-recovery` (the brand's
recovery flow): email address or username → an emailed link, valid for 30 minutes and used up by its
"Continue" page → the new password, with registration's rule → the sign-in page (FR-ONB-1, NFR-SEC-1,
D-7). Nothing signs anybody in, so email verification, the lockout and any second step still apply.
The link keeps the pending sign-in (`next`), so signing in leads back to the app; the link on the
password page carries none, and ends on Authentik's own page.

| Rule                                                                                         | How                                                                                                                                                                       |
| -------------------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| The answer never says whether an account exists                                              | `pretend_user_exists` with no password stage; for an account that must not get mail, `policy-recovery-send` swaps in an unsaved account, which Authentik never mails      |
| No reset by mail for disabled, superuser, `platform-operator` or service accounts            | the same swap, checked again when the link is used; operators keep the [kubectl route](../../infra/README.md#the-platform-operator-account-899)                           |
| A full mailbox or the daily ceiling answers the same                                         | the mail throttle swaps instead of refusing                                                                                                                               |
| Asking for a reset cannot show later whether the address has an account                      | a sign-up or sign-in does not count reset links or reset mails                                                                                                            |
| The new password needs the link's proof, for that account, as it is now                      | `policy-recovery-proof`, the only policy on the prompt and write stages; it reads the account again                                                                       |
| The write holds the new password and nothing else                                            | the same policy: the page starts empty, the write keeps `password` only, and only after the page was asked for this link                                                  |
| A password changed since the link was made ends the link, open or not                        | the same policy                                                                                                                                                           |
| A sign-in that passed the old password, left unfinished, does not finish                     | `policy-login-own-account`, on the login stage of sign-in and sign-up; an app password must still exist too                                                               |
| The reset ends login sessions, both apps' refresh and access tokens, app passwords and links | the same policy, just before the write (the rows `authentik-end-sessions.py` deletes). Authentik itself would keep them                                                   |
| Signed out only, and the refusal says to sign out first                                      | a policy on the flow, and on the email and new-password stages for a link opened in a signed-in browser (a restored plan is not planned again). That link is then used up |
| A later request in the same browser does not spoil an earlier link                           | the link sets the pending account back to its own                                                                                                                         |

The mail is our `password_reset.html` and `.txt` (§8.19), with authentik's translated subject. The
greeting keeps the username, because two accounts may share an address (§8.11) and the reset goes to the first one
found: to reach the other, enter its username.

**What a reset does not do.**

- The mailbox is a full key to the account, also for one that only used Google until then.
- A linked Google account and second factors stay (§8.28).
- An access token already issued works until it expires (15 minutes; about 20 for sync).
- A sign-in lockout already running still ends only by itself.
- A sign-in left unfinished since before this release is not rechecked: its plan was made without
  the check.
- With the mail limit reached, a reset still says "Email sent" and sends nothing.
- A recovery link made in Authentik's admin interface now goes through this flow (not tested).

**Tests.** The wiring and the policy code: `scripts/test-auth-abuse-posture.py`. Against a real
Authentik: `infra/ci/authentik-sign-in-pages-test.py` (Helm CI), `infra/ci/authentik-abuse-probe.py`
and [`password-reset.spec.ts`](../../client/e2e/tests/password-reset.spec.ts) (browser suite).

**Undo.** Reverting the version is not enough: Authentik keeps rows removed from the file. Either
ship a release that sets the brand's and the sign-in stage's recovery flow to null and marks the
current-password binding `state: absent`, or do it in the admin interface: clear the brand's and the
stage's recovery flow, and delete that binding.

## 8.25 As built (#563) — a mail when a sign-in method is linked

The account's address is told when a federation source is linked to it (FR-ONB-1, NFR-SEC-1, D-7):
a first Google sign-in that finds the account (§8.14), or a link made from an open session. One
mail in English and Portuguese, naming the source and the time (UTC): the worker has no browser to
take a language from. It is `source_linked.html` and `.txt` in our frame (§8.19); if the design
cannot be rendered, the policy sends the same words as plain text.

Authentik's `source_linked` event runs the notification rule `beekeepingit-source-linked`. The rule
has **no transport**: authentik's notification mail cannot name the source. Its one policy,
`beekeepingit-source-linked-mail`, sends the mail with `ak_send_email` and matches nothing.

- **The mail goes to the account that did the linking**, whatever other sign-in flow the browser
  still has open.
- **No mail for an account created with Google**, which also raises the event: the resolver's
  `federated-` username, an age under 10 minutes and no other connection. A password account
  linked minutes after it was registered is told.
- **At most 3 a day per mailbox**; a skipped one is logged. These mails use none of the mailbox's
  reset or verification allowance (§8.21). They do count towards the environment's daily ceiling,
  which mirrors the relay's.
- **A failed send never blocks a sign-in.** Rules and mail both run in the worker. A mail that
  cannot be queued is logged; the send itself is retried, then recorded as a failed task.
- **A sign-in method changes only by unlinking and linking**, which is mailed. The gateway refuses
  `PUT` and `PATCH` under `/api/v3/sources/user_connections`, also for administrators; unlinking
  (`DELETE`) works. It also serves no `/api` path of the auth host with an encoded slash, which
  the path rules, the per-IP limits of §8.21 included, would not see. This needs Traefik and holds
  at the gateway only, not inside the cluster.
- A link that an administrator creates raises no event, so it sends nothing.

**Tests.** `scripts/check-federation-source-posture.sh` (the wiring) and
`infra/ci/authentik-federation-probe.py` (Helm CI: both ways of linking send one mail, signing up
sends none, a left-open flow and the daily limit). `scripts/test-auth-abuse-posture.py` (the
allowance), `infra/ci/authentik-sign-in-pages-test.py` (the framed mail and its plain fallback),
`scripts/check-gateway-connection-edits.py` (rendered routes) and a `curl` step in Helm
E2E (the refusal at the gateway). Google is off in CI, so the stand-in source is the proof.

**Undo.** Authentik keeps rows removed from the file: ship the rule with `state: absent`, or delete
it in the admin interface under Events.

## 8.26 As built (#1083) — field names in European Portuguese

A browser set to Portuguese sees the field names, their placeholders and our own refusals (password
length, reserved username) in European Portuguese on sign-up, password reset and change of password,
in the app's words (NFR-I18N-1, D-34). Authentik does not translate prompt labels, so each of the two
forms has a twin with the same field keys, types and password rules
(`beekeepingit-enrollment-prompt-pt`, `beekeepingit-password-change-prompt-pt`). The twin takes the
stage's place when the stage is reached and the request's language starts with `pt`, and gives it
back when the language changes on an open form.

| Page                        | Who chooses the twin                                        | On an error                                     |
| --------------------------- | ----------------------------------------------------------- | ----------------------------------------------- |
| Sign-up, change of password | `policy-portuguese-prompt`, the only policy on the stage    | the stage stays as it was, and a line is logged |
| Password reset              | `policy-recovery-proof`, after its checks; no second policy | the stage stays as it was, and a line is logged |

**What stays as it was.** Authentik's own texts, which its web interface has in Brazilian Portuguese
only, the buttons included ([#1083](https://github.com/TiagoJVO/beekeepingit/issues/1083)).

**Tests.** `scripts/test-auth-abuse-posture.py` holds each twin equal to its English form, rules
included. `infra/ci/authentik-sign-in-pages-test.py` asks a real Authentik in both languages and with
the choice failing. [`sign-in-portuguese.spec.ts`](../../client/e2e/tests/sign-in-portuguese.spec.ts)
looks at the sign-up page in a Portuguese browser.

**Undo.** Reverting the version is not enough: Authentik keeps rows removed from the file. Ship a
release that marks the two `policy-portuguese-prompt` bindings `state: absent`, or delete them in the
admin interface. After a revert the policy is gone from the file, so such an entry names it and its
binding with `!Find`, not `!KeyOf`. Until the bindings are removed, a later change to the English
password rule does not reach the Portuguese form. The reset page follows the reverted
`policy-recovery-proof` by itself.

## 8.27 Page titles and mail in the reader's language

A browser set to Portuguese sees the titles of the sign-in, sign-up, password-reset and
password-change pages in European Portuguese (#860, NFR-I18N-1, D-34). The mails are described in
§8.19 and §8.25.

**How.** A flow's title is one database string, which Authentik does not look up in a catalogue. For
each request the flow executor loads its own copy of the flow and runs the pending stage's policies
before it builds the page (`format_flow_title`). A policy reaches that copy through
`http_request.parser_context["view"].flow` and sets the title on it. Nothing saves it, and the rows
keep the English titles.

| Flow            | English             | Portuguese              |
| --------------- | ------------------- | ----------------------- |
| Sign in         | Sign in             | Iniciar sessão          |
| Sign up         | Create your account | Criar conta             |
| Password reset  | Reset your password | Redefinir palavra-passe |
| Password change | Change password     | Alterar palavra-passe   |

**Every gate votes as before.** `beekeepingit-page-title` never votes: it always returns `False`, it
reads and writes no database, and an error gives the binding's default, also `False`. Bindings are in
any-mode, so each stage runs exactly when its other policies say so.

| Page                                   | Who decides the stage                   | Who sets the title  |
| -------------------------------------- | --------------------------------------- | ------------------- |
| Sign-in, the name                      | `policy-always-run`                     | `policy-page-title` |
| Sign-in, password and code             | Authentik's own policy                  | `policy-page-title` |
| Sign-in, check your email              | `policy-needs-email-verification`       | `policy-page-title` |
| Sign-up, the form                      | `policy-portuguese-prompt` (always yes) | the same            |
| Sign-up, check your email              | `policy-always-run`                     | `policy-page-title` |
| Password reset, the name and the email | `policy-always-run`                     | `policy-page-title` |
| Password reset, the new password       | `policy-recovery-proof`                 | the same            |
| Password change, the current password  | `policy-has-password`                   | `policy-page-title` |
| Password change, the new password      | `policy-portuguese-prompt` (always yes) | the same            |

**The server's own texts too (#1083).** Authentik's web page has Brazilian Portuguese only, and it
asks the server for `pt-BR` in every Portuguese browser. The server has both, so a refusal said
"Senha inválida" and the reset mail "Redefinição de senha". The three policies that set a title also
switch the request to the `pt_PT` catalogue. `policy-mail-subject`, on the three mail steps, sets the
subject by the person's saved language first, as the body is chosen. It never votes either. What the web page itself writes
("E-mail ou Usuário", "Resend Email") comes from its own file and cannot be changed this way.

The two identification stages ran with no policy. With one that never votes they would be skipped, so
each also has `policy-always-run`; blueprint apply is atomic, so the pair lands together. The sign-in
one is Authentik's own binding, claimed like the password one (no `order`).

**Limits.**

- The tab and the first paint show the English title until the first challenge arrives.
- A refusal before any stage, the page behind an emailed link that asks to continue and the Google
  flows' refusal pages keep an English title. Authentik's two-step set-up flows are titled
  _Two-step verification_ in both languages (§8.28).
- A version bump can break the mechanism without an error. The result is English titles, and the
  pages test fails on that bump's pull request.

**Tests.** `scripts/test-auth-abuse-posture.py` holds the policy's shape and bindings and runs it.
`infra/ci/authentik-sign-in-pages-test.py` asks a real Authentik for every page in both languages,
checks that the rows keep their titles, and walks a sign-in with the policy failing: the same pages
and the same end. [`sign-in-portuguese.spec.ts`](../../client/e2e/tests/sign-in-portuguese.spec.ts)
reads the browser tab.

**A release that changes a mail** needs a restart of Authentik's server and worker (§8.20).

**Undo.** Authentik keeps rows that leave the file, so after a revert the title bindings stay and keep
working. To stop them, ship `beekeepingit-page-title` with the expression `return False`, or one
release that marks its bindings and the two `policy-always-run` identification bindings
`state: absent`, named with `!Find`. Never remove the `policy-always-run` pair alone: identification
would be skipped.

## 8.28 Two-step verification (#896, #964)

Anybody may add an authenticator app or a passkey on the account page, and is then asked for it
when signing in, by password and through Google. A **privileged** account must have a second step
([D-32](../../requirements/decisions.md)): a superuser, `akadmin` included, or a member of
`platform-operator`, parent groups included.

### What a person meets

| Who                                   | At sign-in                                            |
| ------------------------------------- | ----------------------------------------------------- |
| No device                             | Nothing new                                           |
| App or passkey                        | The code page; a recovery code works there once       |
| Privileged, no app and no passkey     | Sets up an app, sees six recovery codes, is signed in |
| Privileged with recovery codes only   | Types a code, then sets up an app                     |
| Privileged with no codes left or none | Is shown new codes after the app or passkey           |
| Privileged with a passkey only        | Is asked for the passkey; no app is needed            |

On the account page, codes follow the first app or passkey. Asking for codes without either sets up
an app first: codes run out, and then nothing lets the person in. The forced set-up is the app; a
passkey is added afterwards. A refresh token runs no flow, so **open sessions and refresh tokens go
on**: the second step is asked at the next sign-in.

### How it is built

All in the [blueprint](../../infra/helm/beekeepingit/charts/authentik/files/beekeepingit.blueprint.yaml).

| Flow                                 | Stages added (order)                                                           |
| ------------------------------------ | ------------------------------------------------------------------------------ |
| `default-authentication-flow`        | app set-up (32), recovery codes (34); the stock code page stays at 30          |
| `beekeepingit-source-authentication` | code page (-40), app set-up (-30), recovery codes (-20), before the login at 0 |
| Authentik's three set-up flows       | recovery codes after the app and the passkey; an app before codes on their own |

- **One policy decides every set-up page**, `beekeepingit-two-step-setup`, on our bindings and on
  Authentik's own. It runs on every request, the answer included, so a page that stopped being
  wanted (the owner has set up a device in the meantime) cannot be answered. It also drops a secret
  or codes that an earlier person left unconfirmed in the browser's session. An error skips the
  stage.
- **Set-up stages are bound directly.** A stage picked in a validation stage runs with no policy of
  its own.
- **The login stage is what refuses**, on all of password, sign-up, Google and Google sign-up
  (`beekeepingit-login-own-account`). A privileged account gets a session only with a device that
  this sign-in proved and that still exists, or with the app this sign-in set up (its key is noted
  in the flow plan). The account is read again, so a sign-in begun before it became privileged, or
  before a release, is refused. So is anybody else's begun before they added an app or a passkey.
  A renamed Authentik module refuses only privileged accounts.
- **Each sign-in shows a secret of its own.** Authentik would show again the one that an abandoned
  sign-in left in the browser, which somebody else may have noted.
- **The app's entry names the environment** (#1159): `BeekeepingIT (staging): <username>`, and plain
  `BeekeepingIT` in production. Authentik has no setting for it and uses the brand's title, so the
  set-up policy gives that page alone a copy of the brand with the other title. Tabs, error pages,
  mails and passkeys keep `BeekeepingIT`. An entry saved earlier keeps its name; the person can
  rename it in the app.
- **Codes are not slowed down** (`static_otp_throttling_factor: 0`): Authentik tries a typed code on
  the codes first, so app codes would count as failures there. The lockout (§8.21) still counts
  wrong codes, on the Google path too.

### Ways past it

Both take access to the cluster, which reaches the database anyway.

- **The emergency link** (`ak create_recovery_key`) runs no flow, so it asks for no second step.
  It is the way back when a device and the codes are lost.
- **`authentik-bootstrap-token`**, an API token of `akadmin` in a cluster Secret. A token is not a
  sign-in. Nothing in the repository uses it.

Nothing else skips it: password reset signs nobody in and leaves devices in place, an app password
only passes the password step, and the providers offer no password or client-credentials grant.

### Known limits

- Authentik writes these pages' texts itself: English or Brazilian Portuguese (§8.27). The menu on
  the account page says _Enroll_ / _Inscrever_, _TOTP Device_ and _WebAuthn device_.
- Codes are shown once, with no copy or download button.
- A passkey is bound to the host name of the sign-in server.
- Lost devices: the runbook is in [infra/README.md](../../infra/README.md#two-step-verification-a-lost-device).

## 8.29 As built (#506) — leaving, switching and deleting an organization

The routes are in `contracts/openapi/organizations.openapi.yaml`; the app's side is below them.

- **Leave** ends the caller's own membership, as a removal does, with them as the actor, and
  withdraws the organization's pending invitation to their verified address. Only their own
  membership authorizes it: anything else, a platform operator included, is `404`.
- **Outcomes**, computed under the organization lock: `leave`; `hand_over_first` (the only admin of
  an organization with others: `409 organization.last_admin`); `delete_organization` (the only
  member). The request says which the person saw, and any difference is
  `409 organization.outcome_changed`.
- **Delete**: the organization, its memberships and invitations go in that transaction, with a
  `pending_purges` row for the nightly job ([history.md §7](history.md#7-immutability--retention-resolves-q-his)).
  Its invitation send times of the last 24 hours are kept, without the organization, so deleting does
  not free the daily mail ceiling (§8.21). The id cannot be claimed again until the purge closes.
  A request that waited for the lock of a deleted organization is `404`.
- **Switch**: `POST /v1/organizations/me/invitations/{id}/accept` leaves and joins in one
  transaction, locking both organizations in id order. `GET /v1/organizations/me/invitations` lists
  what can be accepted, by the token's **verified** address.
- **Nobody is moved by surprise**: a leave or a deletion marks the invitations to the caller's
  address that were already waiting at other organizations `requires_acceptance`. Sign-in (§8.7)
  skips those. An invitation made later joins at sign-in, as before. An admin's removal marks nothing.
- **Deletion limit**: an order keeps the opaque id of who deleted, until it closes; with 3 open
  ones that account cannot create another organization, so a create and delete loop neither fills the
  20-a-night queue nor keeps resetting the per-organization mail limits.
- **Public route**: `GET /v1/organizations/purge-status` takes no token and answers
  `{"overdue": bool}`, no identifier and no count, for the daily maintenance check.

The other services keep a caller's organization for 60 seconds, so a write can still land just after
a deletion. The purge takes orders older than 15 minutes, which removes it.

**In the app** (`client/lib/features/organization/`):

- Account > Organization has **Leave organisation** and a card for each invitation received; the
  onboarding screens show the same card, which joins at once.
- Leaving (`/organization/leave`) and switching (`/organization/invitations/:id`) are one screen: hand
  over first; the last member's warning, export offer (`/organization/export?from=leave` comes back)
  and tick; unsent and refused changes, read from the queue on opening and again on the final tap,
  with a second question before they are discarded.
- The device changes only on the server's word. A `204` drops the cached organization; a switch's
  answer is cached and set. After a network error, a `404`, a server fault or any answer that is not
  the one asked for (only a `204` means left) it asks
  `GET /organizations/me`; if that fails too it says it could not confirm, and offers to check again.
  Offline is known from the failed request only.
- Another device of the same person asks again when the app comes back to the front, at most once a
  minute ([sync.md §3.5](sync.md#35-local-data-lifecycle--purge-on-logout-membership-loss--subject-change-125-664)).

---

## 9. Acceptance-criteria traceability (#109)

- [x] **OIDC provider application + client + roles (`admin`/`user`)** documented (NFR-ROL) — §3
- [x] **JWT validation via JWKS** in the shared Go middleware specified — §4
- [x] **App-layer org-scoped authorization** (membership + resource ownership, FR-TEN) — beyond
      the IdP's coarse identity — §2, §5
- [x] **Offline-login** token/JWKS caching + **grace-window** design (native-phase, designed now per
      D-7) — §6
- [x] **Design + ADR** in `docs/` — this doc + [ADR-0004](../adr/0004-authn-authz.md),
      [ADR-0016](../adr/0016-replace-keycloak-with-authentik.md)

## 10. Links

- Builds on: [#104 service-decomposition](service-decomposition.md) ·
  [#105 data-model](data-model.md) · [#108 api-contracts](api-contracts.md) ·
  ADRs [0001](../adr/0001-service-decomposition.md), [0002](../adr/0002-multi-tenancy.md),
  [0003-api-contract-conventions](../adr/0003-api-contract-conventions.md)
- ADR: [0004-authn-authz](../adr/0004-authn-authz.md) ·
  Contracts: [`contracts/openapi/`](../../contracts/openapi/)
- Intent: [`requirements/decisions.md` D-7](../../requirements/decisions.md#d-7),
  [`requirements/tech-stack.md` — Identity](../../requirements/tech-stack.md#identity--authentik-behind-a-provider-agnostic-oidc-boundary)
- Frozen contract: [`docs/architecture/oidc-integration.md`](oidc-integration.md) ·
  ADR: [0016-replace-keycloak-with-authentik](../adr/0016-replace-keycloak-with-authentik.md)
- Next in EPIC-DESIGN: [#110](https://github.com/TiagoJVO/beekeepingit/issues/110)
  (walking-skeleton design — consolidates #104–#109)
