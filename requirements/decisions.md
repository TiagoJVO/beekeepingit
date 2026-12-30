# Decisions Log

Resolved decisions that supersede the corresponding open questions. Newest context
wins over earlier requirement wording.

> Decisions are the working **default, not immutable**. If contradicting one makes sense,
> propose it to the user; on confirmation, update it here (and the affected requirements).

_Last updated: 2026-12-26._

---

## D-1 — v1 uses a full microservices architecture

- **Decision:** Build **full microservices from day one** (not a modular monolith).
- **Supersedes:** Q-SCALE. Confirms NFR-ARC-1 as a **v1** requirement.
- **Note / trade-off:** This intentionally goes beyond Context C-1's "don't
  prioritize scale" — accepted for the sake of the long-term target architecture.
  Expect higher upfront cost/complexity for a single-org v1.
- **Planning implications:**
  - Service decomposition becomes a **first-class planning task** (bounded
    contexts: identity/accounts, organizations, apiaries, activities, journeys,
    todos, AI, sync, history/audit, admin — to be defined).
  - Inter-service contracts/APIs, a sync service, and cross-service data ownership
    must be designed explicitly.
  - Still targets a **single k8s cluster** initially (NFR-ARC-3).

## D-2 — Hives are a count + activity attribute, not a separate entity

- **Decision:** **No hive entities.** Apiary keeps a **hive count** (FR-AP-7), and
  relevant activities capture a **"number of hives involved"** attribute. Activities
  remain recorded at the **apiary** level.
- **Refined by D-20 (2026-07-13):** the hive **count** is still not an entity, but it now
  lives as a typed row in the `apiary_counters` 1-N child table rather than an `apiaries.hive_count`
  column (so future countables need no `apiaries`-table change). The current-state-vs-event split
  below is unchanged.
- **Supersedes:** Q-HIVE, Q-GRAN.
- **Affected requirements:**
  - **FR-AC-1** — Honey harvest gains **"number of hives harvested"**; treatment/
    feeding may optionally capture a hives-affected count.
  - **FR-JO-1** — "Hives harvested" is the **sum of the hive-count attribute**
    across harvest activities in the journey.

## D-3 — Organization membership: first user is admin, invites others by email

- **Decision:** The user who **creates an organization becomes its admin**; the
  admin **invites other members by email** to join the existing organization.
- **Supersedes:** Q-JOIN.
- **Affected requirements:** adds FR-ONB-3 / FR-TEN-3 (invitation & membership
  management). The org-creator's admin role aligns with NFR-ROL-1.
- **Refined by #290 (2026-07-25):** **removing members** and **transferring admin**
  are now decided (closes those open details). An admin may **remove** a member
  (soft `status` → `removed`, so the member loses org access on their next request,
  FR-TEN-2) and **change** a member's role within the fixed `admin`/`user` model
  (auth.md §5.3, NFR-ROL-1/2) — admin transfer is promote-then-demote, not a
  distinct operation. A **last-admin guard** forbids removing or demoting the org's
  only remaining admin, so an organization always keeps at least one admin. Both
  actions are recorded in `organizations.audit_log` (FR-HIS-1).
- **Refined by #970:** removing a member also **revokes** the organization's pending invitation
  to their address, in the same transaction, with a history entry. The address is `identity`'s
  stored copy, which may be empty or out of date, so it may only **withdraw** an invitation, never
  match or grant one. With no address known, the removal still succeeds; if `identity` does not
  answer, nothing changes and the removal can be retried.
- **Clarified by D-32 (2026-07-26):** this rule is the **organization tier**. "Org creator =
  its first admin" describes the `admin` **membership** role inside one organization and is
  **unchanged**. It is **not** the platform tier — a platform operator's authority comes from
  the IdP `platform-operator` group, never from creating or joining an organization (D-32,
  EPIC-18 #463).
- **Extended by #362 (2026-07-28) — user-confirmed.** Self-service registration (#366,
  `auth.md` §8.11) removed the precondition this decision was written under — that accounts
  existed only by invitation — so "the creator of an organization becomes its admin" now applies
  to **anyone who can register**. That stays **unrestricted**: no invitation prerequisite, no
  operator approval, no pending or limited organization state. Gating it would contradict
  FR-ONB-2's own onboarding branch and EPIC-16's premise (#365) that a user with **no** invitation
  reaches a usable account. Three controls already bound the surface and **are** the decision, not
  follow-up work: (1) **a verified email is a precondition** — no session, and therefore no token,
  exists before inbox control is proven (#361, `auth.md` §8.10/§8.11), and
  `POST /v1/organizations` asserts `email_verified` **itself** rather than inheriting it from the
  provider's flow (defense in depth: a precondition living only in IdP flow config is one
  blueprint edit, or one new federation source, away from silently disappearing); (2) **one
  organization per account**, enforced by the unique partial index
  `idx_memberships_one_active_per_user` on `organizations.memberships` (organizations migration
  `00004`), so the per-account cap is **1 by construction**; (3) **abuse response is the platform
  tier** (D-32) — an operator lists every organization with its member count (#467) and disables
  the offending account at the IdP (D-7). **Per-address organization caps** and
  **disposable-address policy** are **deliberately not built now**: they are NFR-RL-1's mechanism,
  deferred by D-4 (v1 is free, no quota enforcement), and the first real deployment is
  staging-grade rather than a prod environment holding real user data (D-26). Revisit at public
  launch. _(Throttling the sign-up endpoint itself is a separate, already-tracked concern — EPIC-14
  #416, NFR-SEC-1 — not re-decided here.)_
- **Single active membership vs. a later invitation — a block, stated (#362).** A user who
  already has an active membership and is **then** invited to another organization does **not**
  join it: the accept-on-login step runs only for a caller with **no** active membership
  (`auth.md` §8.7's fallback inside `GET /v1/organizations/me`), there is no self-service accept
  endpoint, and the last-admin guard above forbids a sole admin removing themselves — and an
  organization's only member is always its admin, precisely because that guard blocks removing or
  demoting the last one. So the invitation stays `pending` indefinitely. That is the **correct**
  outcome for the single-active-membership invariant and is now **recorded rather than
  emergent**: it is a **block**, not a leave-then-join and not a prompt. Making it exitable — a
  **sole member** may leave their own organization, after which the ordinary accept-on-login path
  joins them to the inviting org — is tracked as **#506**, scheduled **before public
  launch**; it is not part of #365 or M1.1.
- **Amended by #365 live testing (2026-08-31) — user-confirmed: the block is avoidable in
  advance, not exitable.** Everything above stands, unweakened: an account with an active
  membership still never auto-joins a second organization, the accept-on-login precondition
  ("caller has **no** active membership") is untouched, `idx_memberships_one_active_per_user` is
  untouched, there is still no self-service accept endpoint, and making the door exitable is still
  **#506**, still scheduled before public launch. What changes is **upstream of the block**. Live
  testing showed the onboarding gate offered a registrant exactly one exit — create an
  organization — so a user whose invitation had not arrived yet was **pushed** through the only
  door available and walked irreversibly into the block while trying to escape an empty screen.
  Recording a dead end is correct; routing every early registrant into it is not. So org creation
  stops being the sole exit: the client offers a **waiting state** to an authenticated caller with
  no membership, re-checked on resume/refresh via `GET /v1/organizations/me` — **the same call
  that already performs accept-on-login** — so there is **no new endpoint, no new server state and
  no new membership status**; waiting is a client route, not a pending membership. The create path
  additionally **warns** that creating an organization blocks a later invitation until #506 lands,
  so the one-way choice is made knowingly. Net effect: the dead end stays a dead end and stays
  recorded — it is simply no longer the default destination. _(FR-ONB-2 amended to match.)_
- **Decided by the owner, 2026-12-30 (#506): the block is exitable, and the last member's leave
  deletes the organization.** A member can leave, and can accept an invitation explicitly, which
  leaves and joins in one step. The only admin of an organization with others hands the role over
  first: the last-admin guard holds **while other members remain**. When the last member leaves, the
  organization stops being usable at once and a nightly job erases its data in every service,
  history included, within about a day; copies in backups expire as D-40 says. The job uses each
  schema's migrator credential, no running service gets the right to delete history, and somebody
  who took over the organizations service could order the erasure of whole organizations, at most 20
  a night. A second nightly job compacts PowerSync's storage, and the daily maintenance check opens
  an issue when a job stops. Keeping the records that the law requires is the beekeeper's duty.
  (`auth.md` §8.29; the app's screens follow.)
- **Still open:** invitation expiry (minor — for planning detail).

## D-4 — v1 scope deferrals

- **Deferred out of v1** (kept only as design boundaries/stubs, built later):
  - **Billing, subscriptions & rate limits/quotas** — keep the feature-toggle and
    enforcement _mechanism_ (FR-AU-2, NFR-RL-1) but **no billing UI or quota
    enforcement** in v1; everything free.
  - **On-device/local AI** — deferred to the **native phase** (can't run in a PWA).
    The PWA phase ships **cloud AI** instead (see D-8 — this reverses the earlier
    local-only-first stance).
- **Kept in v1** (explicitly _not_ deferred):
  - **Web Admin App** (NFR-ROL-2) — in scope for v1 (role/org management).
  - **CSV/JSON import & export** (FR-IE-1/2) — in scope for v1.
- **Supersedes:** Q-SUB, Q-RL (deferred); partially Q-LLM (cloud path deferred —
  on-device model feasibility still needs a spike).

---

## Technology Stack

Core technology decisions (2026-06-27). Detail and rationale in
[tech-stack.md](tech-stack.md).

## D-5 — Stack: Flutter + Go + React

- **Client (mobile/tablet/desktop):** **Flutter (Dart)** — single codebase, strong
  offline, on-device LLM support.
- **Backend microservices:** **Go**.
- **Admin web app:** **React + TypeScript** (online-only).
- **Supersedes:** Q-STACK.

## D-6 — Data & offline sync: PostgreSQL + PostGIS, SQLite on device, managed sync

- **Backend:** **PostgreSQL + PostGIS**. For v1, microservices share **one cluster
  with a schema per service** (clean boundaries now, split later) — the agreed
  reconciliation of offline-sync vs. microservices.
- **On device:** **SQLite**.
- **Sync:** **PowerSync**, **self-hosted (Open Edition)** — engine pick **resolved by spike SP-1**
  (#54): [ADR-0005](../docs/adr/0005-sync-engine-choice.md) /
  [SP-1 report](../docs/spikes/sp-1-powersync-vs-electricsql.md). On device: **SQLite** (native) /
  wa-sqlite over OPFS/IndexedDB (web/PWA). Client writes flow through the **owning service's
  connector** (D-11/D-12), never PowerSync writing domain schemas directly.
- **Notes:** per-type activity attributes via **JSONB**; geo (proximity/distance)
  via **PostGIS**.
- **Supersedes:** Q-SYNC — **fully resolved.** Engine finalized (PowerSync); conflict policy
  (server-authoritative **record-level last-write-wins + conflict log**, validated by SP-1), the
  org-scoped client slice, the sync-publication contract, tombstones, clock source, validation
  parity, notify-and-fix UX, and the **cross-service write-back atomicity mechanism** (D-12) are
  all designed in [`docs/architecture/sync.md`](../docs/architecture/sync.md) /
  [ADR-0006](../docs/adr/0006-sync-conflict-resolution.md) (#106). Field-level merge / compensation
  are documented future refinements, not open items.

## D-7 — Identity & auth: Authentik (self-hosted), behind a provider-agnostic OIDC boundary

- **Revised 2026-07-10 (was Keycloak) — user-confirmed.** The mechanism is now
  **Authentik** (OIDC/OAuth2) on the k8s cluster, adopted behind an **IdP-agnostic
  boundary**: the app depends only on **standard OIDC** — the discovery document, JWKS,
  and standard claims — so the identity provider is a **swappable deployment detail**, not
  baked into code. Rationale + what changes: [ADR-0016](../docs/adr/0016-replace-keycloak-with-authentik.md),
  which supersedes the **Keycloak-specific** parts of [ADR-0004](../docs/adr/0004-authn-authz.md)
  and [ADR-0012](../docs/adr/0012-keycloak-minio-standalone-helmreleases.md).
- **Unchanged by the swap:** **offline token caching** for field login and the **app-level
  org-scoped authorization** layered on top (FR-TEN) — the two-layer model in
  [`docs/architecture/auth.md`](../docs/architecture/auth.md) is provider-neutral and stands
  as-is. RBAC roles (NFR-ROL) remain **app-side** (`organizations.memberships`), never IdP roles.
- **Frozen integration contract** (issuer/discovery, `sub`/`aud`, endpoints, blueprint, naming):
  [`docs/architecture/oidc-integration.md`](../docs/architecture/oidc-integration.md).
- **Supersedes:** Q-AUTH — mechanism **and** offline-login designed in `auth.md` (provider-neutral)
  - ADR-0016 (Authentik specifics).
- **Reaffirmed unchanged by D-32 (2026-07-26).** Adding the **platform tier** (D-32, EPIC-18 #463)
  does **not** move any account or credential concern into the app: **create, disable, password
  reset and MFA stay at the IdP**, and the admin app keeps linking out to the provider's user
  settings for them. The platform console administers **memberships and roles only** — never
  credentials. Consistently, **platform authority is IdP group membership** (`platform-operator`)
  surfaced as a **verified token claim** the app reads but does not manage; the `admin`/`user`
  **membership** role stays app-side in `organizations.memberships`, never an IdP role.
- **Amended by EPIC-16 #359 (2026-07-28) — social login + self-service registration — user-confirmed.**
  Sign-in gains **Google** as a **federation source** on the identity provider (#363), alongside the
  existing username/password. **Domain services are unchanged** — they still only ever see standard
  OIDC tokens from our own issuer, which is precisely the "social/SSO-ready later" property this
  boundary was designed to reserve (`auth.md` §3.1). **Google only**; Apple and other providers are
  deliberately deferred (Apple additionally carries the Apple Developer Program cost noted in D-10).
  Prefer the provider's **native federation and user-matching**; build app-side only what it cannot
  express.
  - **Registration is no longer disabled — and that withdrew a security control.** `auth.md` §7
    recorded registration-disabled as _the actual control_ compensating for the provider's default
    mapping, which hardcodes `email_verified` as a constant (cosmetic, not real verification state —
    ADR-0016). Opening **self-service registration** withdraws that compensation, so a **genuine
    email-verification signal** was a **hard prerequisite**, not a follow-up: registration +
    email-based account linking on a forged `email_verified` is an account-takeover path, the same
    shape as the invitation privilege-escalation fixed in #170. It was therefore built **first** —
    #361 landed the real `email_verified` + outbound SMTP
    ([ADR-0019](../docs/adr/0019-outbound-email-and-real-email-verified.md), `auth.md` §8.10) before
    #366 opened **username/password** enrollment (`auth.md` §8.11). Self-service registration **via
    Google** (#365) stayed gated on the org-creation policy for self-registered users (#362 — a D-3
    question, decided there, not here) and on account linking (#364); with both landed, **#365 is
    built** (`auth.md` §8.15).
  - **Account identity keys on the provider's stable subject, never on the email** (#364 —
    **built**, `auth.md` §8.14). Upstream emails are **mutable** (Google permits address changes),
    so linking matches on the **stable subject identifier**, with a **per-user history of known
    email addresses** as the secondary match that reunites a returning user whose address changed
    with their existing account. An email match links **only** when that address is genuinely
    verified. As built this stays **entirely at the identity provider**: a source property mapping
    resolves the account before the provider's own matching step runs, so **no domain service and
    no client code changed** — the same IdP-agnostic boundary property #363 relied on.
  - **Account creation via Google** (#365 — **built**, `auth.md` §8.15, 2026-08-31,
    user-confirmed). An upstream identity whose **strictly-verified** address matches no local
    account **enrolls** through a dedicated, SSO-gated flow whose written properties are entirely
    authored by the #364 resolver (generated username, fresh `upn`, `email_verified: true` carried
    from the upstream's strict boolean — a deliberate second writer of that attribute; an
    unverified upstream address cannot register at all). Still IdP-only: no domain service, no
    client code, no token change; onboarding, the invitation accept-on-login and the
    single-active-membership invariant apply to enrolled accounts unchanged.
  - **The profile's email follows the same boundary — IdP-owned, app-displayed (#365 live
    testing, 2026-08-31, user-confirmed).** Registration by Google exposed that the app was asking
    a user to hand-type an address the IdP had already verified, into a **second, unverified**
    field that authorizes nothing (#170) and can silently disagree with the real one. Two emails
    where only one is authoritative is a defect, not a feature. So `identity.users.email` becomes
    a **cache** of the verified address, seeded server-side from the token's `email` claim (only
    when `email_verified`); the client shows it **read-only** and links out to `OIDC_ACCOUNT_URL`
    to change it — the same link-out this decision already mandates for password, MFA and account
    state. Consistently, the app now reads the standard `name` claim as a **fail-soft** seed
    (absent ⇒ empty, the user fills it in), which is a standard-OIDC claim like every other and
    moves no identity concern into the app. Self-service **change** of the address at the provider
    stays closed and is EPIC-14 #15's, with a mandatory reset-of-verification-on-change policy
    (#361 disabled it deliberately).
  - **Unchanged:** the two-layer model — app-side, org-scoped roles in `organizations.memberships`
    (NFR-ROL-1, never IdP roles) and the **FR-ONB first-login onboarding** (FR-ONB-1/2/3) — is
    untouched. Social login changes **how a user authenticates**, not **what they may do**.

## D-8 — AI: NL→structured-query, cloud model first (on-device later)

- **Approach (unchanged):** the assistant translates questions into a **structured
  query / tool call** over the org's data (accurate for totals, overdue todos),
  scoped to org / apiary / journey (FR-AI-1).
- **PWA phase (now): cloud model.** Run the NL→query orchestration **server-side**
  in a Go AI service that calls a **hosted LLM (e.g. the Claude API)** and queries
  Postgres. Online-only; API keys stay server-side. This **supersedes the earlier
  local-only-first stance** (D-4) — on-device LLMs can't run in a PWA.
- **Native phase (later): on-device option.** Add a **local LLM** (candidates:
  Gemma 2 2B / Llama 3.2 3B / Phi-3.5-mini via MediaPipe/llama.cpp) running the same
  NL→query pattern, plus the **local/cloud toggle** (NFR-AI-3). Feasibility via SP-2.
- **Privacy / GDPR (important):** cloud AI sends org data to an external processor →
  requires **explicit consent**, a **DPA**, a **no-training** guarantee, and
  EU-residency consideration (NFR-AI-1, NFR-CMP). Tracked as Q-AICLOUD.
- **Extended (D-11):** the assistant is **not read-only** — it can also propose
  **write actions** (user-confirmed, owner-executed). See D-11.
- **Supersedes:** Q-LLM direction; reorders NFR-AI-2/3 (cloud before local).

## D-9 — Repository structure: monorepo

- **Single monorepo** — one repository holds everything (client, backend services,
  infrastructure, docs, planning, requirements). Simpler cross-service changes, one CI
  config — fits a small team. Directories are created as work needs them, not pre-scaffolded.

## D-10 — Platform rollout: PWA → Android → iOS (native only when needed)

- **Surface priority:** **Flutter Web (installable PWA)** first → **Android** →
  **iOS**. Native build targets are added **only when a feature requires native**
  (e.g. on-device LLM, deep background sync) — not up front.
- **Why it works with Flutter:** one codebase produces the Web/PWA now and the
  native apps later, no rewrite (this is why we kept Flutter — D-5).
- **Distribution:** Web/PWA hosted + installable now; Android later via **direct
  APK** (free; ideal for a single org) or Play Store ($25 once); iOS native later
  needs the **Apple Developer Program ($99/yr)** + macOS builds.
- **Consequences:** AI is **cloud + online-only** in the PWA phase (D-8); offline
  data capture works via the sync engine's **web SDK** (iOS PWA storage persistence
  is the weak spot to validate — but iOS is last anyway).
- **Supersedes:** the earlier "native mobile app is the primary v1 surface" framing.

## D-11 — AI write-actions: propose → confirm → owner-executes

- **Decision:** the assistant is **not limited to reads**. Beyond NL→query (D-8) it can
  translate a natural-language (or **voice**) request into a **proposed structured action**
  — create/update/delete over app data (e.g. "set apiary X to 12 hives", "mark todo Y done",
  "log a 10 kg harvest at Z") — surfacing the change for the user to **confirm** (FR-AI-2).
- **Safety model (the rule):** the `ai` service holds **no direct write access** to domain
  schemas. A proposed action runs **only after explicit user confirmation** and **only through
  the owning domain service's normal API**, inheriting its validation, authz, `organization_id`
  scoping, history/audit (FR-HIS) and the offline-sync write path (D-6, #106). This **replaces**
  the blunt "AI is read-only" stance with **"AI never writes directly; writes are user-confirmed
  and owner-mediated"** (the _AI write-safety guarantee_, NFR-AI-4).
- **Why:** preserves bounded-context ownership (no service writes another's schema), keeps the
  untrusted NL/LLM **blast radius contained** (LLM output is a _proposal_, never a direct DB
  write), and **reuses** the existing validated/audited/offline write path instead of a
  privileged AI bypass. The C4 container view barely changes — `ai → pg` stays read-only and
  confirmed writes flow through the normal `client → gateway → owning service` path.
- **Scope/phase:** like all AI in the PWA phase, online-only + cloud (D-8/D-10); the confirmed
  edit then queues & syncs like any edit. **Voice input** (speech→text) is a separate input
  modality feeding the same pipeline — deferred to an **EPIC-08 spike** (cloud STT falls under
  the same Q-AICLOUD consent gate).
- **Extends:** D-8 (NL→query → NL→query **and** NL→action). Touches FR-AI-2, NFR-AI-4, NFR-CMP,
  FR-HIS, EPIC-08.

## D-12 — Offline sync write-back: atomic, validation-parity, notify-and-fix

- **Decision:** the client→server sync **push is atomic** — if any change in a push is
  rejected, the **whole push rolls back** (the server applies all-or-nothing; no partial
  write-back). The **client revalidates** queued edits against the **same rules the server
  enforces**, as closely as feasible, _before_ pushing, to catch failures locally rather than
  at the server. The **server stays authoritative** — client validation is a UX optimization,
  not a security boundary.
- **On failure:** the **pushing user is notified**, the rejected push is surfaced with the
  offending change(s), and the user **fixes it on the client** before the next push (FR-OF-2).
  The **failure-handling UX must be designed** (#106 / EPIC-06).
- **Mechanism (resolved in #106):** atomic write-back **conflicts with ownership rule 1** (no
  cross-schema transactions), so a multi-service push cannot be one DB transaction. Chosen: a
  **single server-side write-back endpoint (seam)** with **validate-first + idempotent
  forward-retry** ("A-lite") behind it — per-service local transactions, no compensation code in
  v1. Client-side fan-out, 2PC/prepared-transactions, choreographed saga, and a workflow-engine
  saga are **rejected for v1** but reachable behind the seam. Compensation/true rollback and
  field-level merge are **specified-but-deferred**. See
  [`docs/architecture/sync.md`](../docs/architecture/sync.md) §6 /
  [ADR-0006](../docs/adr/0006-sync-conflict-resolution.md).
- **Refines:** D-6 (sync) and ownership rule 1 (service-decomposition §4). Touches FR-OF-2,
  Q-SYNC, FR-HIS, EPIC-06, #106.

## D-13 — GitOps: Flux, hand-wired (not `flux bootstrap`)

- **Decision:** **Flux** is the GitOps controller (resolves the "ArgoCD/Flux optional" note in
  `tech-stack.md`) — it was already installed and trialled on the dev cluster, so adopting it is
  the path of least resistance over evaluating ArgoCD from scratch.
- **Wiring:** the Flux `GitRepository`/`Kustomization`/`HelmRelease` objects are **hand-written
  and committed like any other change** (branch → PR → squash-merge), then applied once with
  `kubectl apply -f infra/gitops/clusters/dev/` to bootstrap — **not** `flux bootstrap github`,
  which would push a deploy-key-backed commit directly to `main`, bypassing the PR-only workflow
  (`CONTRIBUTING.md`). After the one-time apply, the GitOps manifests are self-managed by Flux.
- **Reconciliation is polling-only** (`GitRepository` interval, no GitHub webhook receiver) — the
  local cluster has no public endpoint for GitHub to call.
- **Note (D-27/ADR-0018):** the GitOps manifests have since moved out of this repo into the
  separate [`beekeepingit-gitops`](https://github.com/TiagoJVO/beekeepingit-gitops) repo; the
  hand-wired, PR-only principle above is unchanged.
- See [ADR-0009](../docs/adr/0009-gitops-flux.md). Touches `NFR-ARC-3`, `NFR-MNT-1`, `#86`.

## D-14 — Delivery model: per-feature milestones + cross-cutting streams

- **Decision:** Milestones are **thin, incremental, per-feature delivery slices**, each independently
  pickable. Which milestones exist, in what order, and which are done is only on GitHub; this
  document does not list them (2026-12-28). Earlier changes to the order are in D-25 and D-33.
- **Two kinds of milestone (2026-12-26).** **M** milestones deliver features; **H** milestones harden
  what is already built. Which ones exist, and what is in them, is only on GitHub.
- **Streams:** the cross-cutting concerns — **offline/sync (EPIC-06)**, **history/audit (EPIC-07)**,
  **i18n/a11y (EPIC-11)**, **security/compliance/DR (EPIC-14)**, **platform rollout (EPIC-15)** — are
  **continuous streams, not milestones**: their epics carry **no milestone** (labeled **`stream`**) and
  their sub-issues take the **milestone of first need**. Feature epics keep their first milestone.
- **Dependencies at leaf level:** sequencing is between **stories**, not epic→epic — a whole-epic
  `blocked-by` over-constrains and is what made the board look tangled.
- **Why:** the earlier flat **M0–M5** conflated capability-grouping (epics) with time-ordering
  (milestones). Spanning epics pinned to M0 and epic-level edges left milestones non-incremental — a
  single true backward edge (`#16 ◂ #9`, an M0 epic blocked by an M3 epic) plus several whole-epic
  gates. Splitting the two axes makes each milestone buildable on its own.
- **Scope gating:** a feature milestone's **story-level** scope is finalized only when its open `Q-*`
  resolves — `Q-MAP`/`Q-DIST`/`Q-SEARCH` → M2 (`Q-DIST`/`Q-SEARCH` resolved, `Q-MAP` narrowed-open).
  `Q-JOUR` → M4, `Q-TODO` → M5, `Q-IMP` → M12, `Q-AICLOUD` → M8, `Q-NOTIF` → M9 are now all
  **resolved** — see D-21 (Q-JOUR), D-23 (Q-TODO), D-25 (Q-IMP), D-22 (Q-AICLOUD), D-24 (Q-NOTIF).
- **Keeps:** the **D-10** rollout order (PWA → Android → iOS) and **D-4** deferrals (billing/quotas)
  unchanged — this only re-slices _how_ the work is bucketed.
- **Refines:** the flat-milestone framing and the `backlog-management` skill (streams are now a
  first-class kind). Touches D-4, D-10, EPIC-06/07/11/14/15. Applied to GitHub Issues 2026-07-11.

- **Revised 2026-09-03 (user) — the "Recommended build phasing" guidance is RETIRED.** Until today
  this decision carried a **"Recommended build phasing"** block (added 2026-07-16): Phases 1–6
  grouping the milestones into build waves, with each milestone's GitHub description carrying a
  matching `Phase N — …` tag. **The Phase 1–6 listing is removed from this decision, and the tags
  are stripped from the milestone descriptions.** Nothing should send a reader to look up a
  "phase" any more.
  - **Why it goes:** the phasing was written while the app was being built up from nothing, when
    the milestones genuinely did have ordering constraints between them. That is no longer the
    case — the remaining work is largely independent. A static, hand-maintained wave plan
    therefore stopped describing reality: it keeps asserting gates long after the stories that
    created them closed, which makes it **stale guidance rather than help**.
  - **What replaces it:** nothing prose-shaped. Sequencing is derived **solely** from native
    GitHub **`blocked-by`** relationships between issues, plus the **epic → children sub-issues**
    panel. That is exactly the **"Dependencies at leaf level"** principle above, now applied
    without exception. If two milestones genuinely must be ordered, express it as a `blocked-by`
    between the specific issues that carry the constraint — never as prose in a milestone
    description, an issue body, or here.
  - **What is unaffected:** the per-feature milestone model, the cross-cutting **streams**, the
    `Q-*` scope-gating rule, **D-10**'s PWA → Android → iOS rollout order and **D-4**'s deferrals
    all stand — those are product/platform decisions, not a dependency graph. Earlier revision
    notes keep their substance; only their phase _labels_ are dropped (D-33's "Phase 2 → Phase 6"
    now reads as "behind the native rollout, paired with M12", which is what it always meant).
  - **Touches:** D-26 and D-33 (both cited the phase plan), the `milestone-orchestration` skill
    (which read phase tags off milestone descriptions), and the M6/M8/M10/M11/M12 milestone
    descriptions on GitHub.

## D-15 — Apiary distance: straight-line (haversine), offline

- **Decision:** the two-apiary distance feature (FR-AP-5) computes **straight-line (haversine)
  distance**, works **fully offline**, and is shown in **km**. The two apiaries are chosen by a
  **tap-to-select** interaction on the map (tap two pins), per the Melargil prototype's "medir
  distância" flow.
- **Deferred:** **driving distance** (needs an online routing service) is not built in v1 — kept
  as an optional future enhancement, revisit only if field feedback asks for it. Distance _from
  the user's current location_ is already covered separately by proximity ordering (FR-AP-2) and
  is not part of this feature.
- **Supersedes:** Q-DIST. Touches FR-AP-5, #37.

## D-16 — Map: `flutter_map` markers + user location + measure overlay; tile provider deferred

- **Decision:** the apiary map view (FR-AP-3) renders **pin markers per apiary** (showing hive
  count), a distinct **user-location marker**, and the tap-to-measure overlay (D-15), built on
  `flutter_map` + MapLibre/OSM tiles (already the stack per `tech-stack.md`). This resolves the
  map _interaction/UX_ shape.
- **Still open (narrowed Q-MAP):** the **tile provider and offline-tile caching strategy** —
  which has real licensing/cost implications for production traffic — is **not** decided here and
  does **not** block M2: FR-AP-3's acceptance criteria only require the map to render online,
  without error, for a reasonable marker count. M2 ships with the public OSM/MapLibre demo tile
  endpoint (dev/low-traffic use, proper attribution), and offline-tile caching + a paid/self-hosted
  tile provider decision is deferred to a follow-up (tracked as the narrowed Q-MAP below).
- **Refinement (2026-07-13 user decision, #257):** the map's **default layer is satellite**
  imagery (Esri World Imagery, no API key required), not the OSM streets layer — field users
  recognize terrain/tree cover more readily than street outlines. A gloves-friendly in-map toggle
  switches satellite ⇄ streets, the choice persists for the session (survives list⇄map view
  switches, not an app restart), and both layers now carry a visible attribution overlay for
  their active source (Esri's "Powered by Esri" + credits, or OSM's "© OpenStreetMap
  contributors" — previously missing for OSM too). This only changes which _online_ tile source
  is shown by default and how it's toggled/attributed; it does not pick a production tile
  provider or resolve offline-tile caching — both remain open per the narrowed Q-MAP below.
- **Supersedes (partially):** Q-MAP — the marker/location/measure UX is resolved; the tile
  provider/offline-tiles question is kept open (narrowed) in `open-questions.md`. Touches FR-AP-3,
  FR-OF-1, #34, #257.

## D-17 — Apiary search: client-side, apiaries-only, by name/location

- **Decision:** search (FR-AP-6) is scoped to **apiaries only** in v1, runs **client-side** over
  the locally-synced apiary set (so it works fully offline per FR-OF-1), and matches on **name**
  and **location** (the apiary's stored location label/address text, not free-text notes), per the
  Melargil prototype's apiary-list search.
- **Realized (#252/#254):** the "location label/address text" this decision anticipated is the
  apiary's new optional free-text `place_label` column (#252, e.g. "Montargil") — search now
  matches name OR `place_label`, case- and diacritic-insensitive (PT "São" ≈ "sao"). Not a
  revision of this decision, just its originally-intended scope materializing once the field
  existed to search against (client/lib/features/apiaries/apiaries_repository.dart's
  `filterApiariesByQuery` previously noted this gap explicitly).
- **Deferred:** extending search to activities/journeys/todos is out of scope for FR-AP-6 — it is
  a separate, future cross-entity search requirement (not yet specified) to consider if/when those
  domains land.
- **Supersedes:** Q-SEARCH. Touches FR-AP-6, #36, #252, #254.

## D-18 — Accessibility baseline: WCAG 2.2 AA, 44x44 tap targets

- **Decision:** the app's documented accessibility standard is **WCAG 2.2 AA** (FR-AX-1). Beyond
  WCAG 2.2's own 24x24 CSS px target-size minimum (SC 2.5.8), field-first primary/secondary
  actions (FR-UX-1) use a **44x44 minimum tap target**, with the single primary action per screen
  (save/sign-in/submit) at **56px tall**, gloves-friendly per the Melargil prototype's 52-60px
  control sizing (`docs/design/prototype.md`). Both numbers are enforced by an automated test
  sweep, not just convention — see `client/test/a11y_field_ux_test.dart` and
  `client/test/core/widgets/field_action_button_test.dart` (built on the shared
  `expectMinTapTarget` helper in `client/test/support/a11y_matchers.dart`), which generalize
  `apiaries_list_screen_test.dart`'s original toggle-segment test that predates this decision.
- **Reusable checklist:** `docs/design/accessibility-field-ux-checklist.md` is the one checklist
  other epics' feature stories use to verify a11y/field-first UX consistently (FR-AX-1 AC,
  FR-UX-1 AC) — tap-target size, focus order/visible focus indicator, semantics labels, contrast,
  gloves-friendly spacing, and the manual screen-reader/keyboard/gloved-use pass procedure.
- **Reusable components:** shared tap-target-sized building blocks live in `client/lib/core/widgets/`
  (`PrimaryActionButton`/`SecondaryActionButton`) rather than each screen hand-rolling button
  sizing — see that directory's doc comments.
- **Supersedes:** Q-AX. Touches FR-AX-1, FR-UX-1, NFR-TST-1, #79, #80.

## D-19 — PT/EU beekeeping & honey-traceability obligations scoped; HIPAA dropped

- **Decision:** **HIPAA does not apply** — it is US human-healthcare law with no
  extraterritorial reach here, and separately, bee/apiary health records are not GDPR Art. 9
  "special category" data (Art. 9 health data is limited to natural persons). Remove HIPAA
  from NFR-CMP-1. **GDPR applies** (already affirmed) with ordinary (non-special-category)
  handling for treatment/health-of-bees records.

  To be explicit: GDPR fully applies to the app's personal data — user profiles,
  organization/membership data (sole traders are natural persons), free-text notes,
  apiary coordinates linkable to an individual, and audit logs. The only things decided
  here are that bee-health records are not special-category data and that HIPAA is
  irrelevant. Export and erasure must cover all five personal-data surfaces (see
  "What IS personal data in BeekeepingIT" in the research note's Finding A).

  The concrete **Portuguese/EU beekeeping and honey-traceability obligations** are enumerated
  in [`docs/research/regulatory-pt-eu-beekeeping.md`](../docs/research/regulatory-pt-eu-beekeeping.md)
  (#91). None block current M0-M2 scope; the following are accepted as **future-relevant data
  points**, to be triaged into concrete FR/NFR changes when the owning feature epic
  (apiaries/activities/import-export) is planned:

  - Beekeeper/apiary DGAV registration number (optional field).
  - Annual stock-declaration record (Sept 1-30 window + 20%/20-colony interim trigger),
    distinct from the live hive count (FR-AP-7/D-2).
  - Optional structured disease/condition field on Treatment activities (FR-AC-1), informed
    by DGAV's mandatory-notification disease list (DDO).
  - A retention-policy note reconciling GDPR erasure (FR-HIS-1) with the ~5-year veterinary
    treatment record-keeping expectation (Reg (EU) 2019/6).
  - Optional lot/batch identifier on Honey harvest activities (FR-AC-1), for future
    traceability/export features (Reg (EC) 178/2002 Art. 18, Reg (EU) 931/2011, Dir
    2011/91/EU, Dir 2001/110/EC as amended by Dir (EU) 2024/1438).

- **Supersedes:** Q-CMP, Q-REG. Touches NFR-CMP-1, Context C-2, #91.
- **Not decided here (deferred to feature epics):** whether/when to actually implement any of
  the five future-relevant data points above. This decision **scopes the obligations**, it
  does not commit to schema changes.
- **Triaged (2026-09-01, user-confirmed) — the first two data points are now real requirements.**
  EPIC-02's closing stories (#296, #298) carried out exactly the triage this decision defers
  above, so the **beekeeper registration number** and the **stock-declaration record** (both
  framed as DGAV's at the time) are no longer "flagged, not committed": they are minted as
  **FR-AP-9** and **FR-AP-10**. Three
  substantive points were settled in that triage, none of them derivable from the text here:
  - **The registration number is the _beekeeper's_, not the apiary's** — DGAV issues one
    `número de registo do apicultor` per beekeeper and requires it displayed at each of that
    beekeeper's apiaries, while apiaries are identified to DGAV by **coordinates**. Since one
    organization may cover **several beekeepers**, FR-AP-9 stores an **organization-level
    default** with a **per-apiary override**, rather than the plain per-apiary field the
    research note's §6.1 listed as one of its two candidates.
  - **The interim trigger is `AND`, with mixed comparators** — `> 20%` of the hive count **and**
    `>= 20` colonies (DGAV's own wording; the research note said `>= 20%`, corrected in the same
    change). The bullet above's shorthand "20%/20-colony" is that rule, not an `OR`. This now
    stands as a **research correction only** — the app no longer encodes the rule (see the
    narrowing below); the accurate wording still matters to anyone reading the obligation.
  - **A declaration is scoped to a registration number, not to an apiary** — it covers a
    beekeeper's whole holding, so FR-AP-10 records one declaration per number, carrying a
    per-apiary breakdown snapshot.
- **Narrowed (2026-09-01, product decision) — the advisory logic is dropped, and the naming is
  authority-neutral.** As first built (#593), the feature was "the DGAV feature": the column was
  `dgav_registration_number`, the client had a `/dgav` screen, and the app computed **two
  advisory signals** per registration number — whether the **1–30 September** annual window was
  open, and whether the **interim trigger** above had been crossed since the last declaration
  (with its 10-day filing deadline). All of that is **removed**, not abstracted behind a
  jurisdiction setting and not left stubbed. This is an honest **narrowing of what was already
  implemented**, recorded here rather than quietly reverted, because:
  - **The signals are Portugal's, and the app is not Portugal-only.** A window and a threshold
    that only hold under DGAV, shown unconditionally to every beekeeper, are wrong for everyone
    else and there is no second jurisdiction's rules to generalize from yet. YAGNI cuts toward
    deleting them, not toward a rules engine with one implementation.
  - **Advisory-but-wrong is worse than absent.** A compliance hint a beekeeper cannot rely on
    (the app never files anything and cannot know their real obligations) invites exactly the
    trust it does not earn.
  - **The record-keeping was the durable half.** What survives is the data both stories were
    really about: an optional **registration number** (organization default + per-apiary
    override) and an optional **declaration log** (date, total declared hive count, per-apiary
    breakdown snapshot, optional note). Generic concepts, so they carry generic names —
    `registration_number`, `stock_declarations` — and generic surfaces: the number is an
    **organization detail**, the log is its **own screen**, replacing the single `/dgav` screen.
  - The two data points above **remain triaged and implemented**; FR-AP-9/FR-AP-10 keep their
    IDs and were rewritten to match this scope. Portugal's window, threshold and deadline stay
    documented as **research** in `docs/research/regulatory-pt-eu-beekeeping.md` §B.3 — a record
    of the obligation, not of app behavior. The app still submits nothing to DGAV/SICOA (the
    research note's §7 out-of-scope line stands).
- Of the remaining data points, the **treatment-retention policy note** was triaged separately
  by **#295** (its policy language now lives in `docs/architecture/history.md` §7.4), leaving
  **two** flagged-not-committed — the structured disease/condition field on Treatment
  activities, and the honey lot/batch identifier — each awaiting its own owning epic.

## D-20 — Apiary counters: typed 1-N child table, decoupled from the apiaries row

- **Decision (user, 2026-07-13):** an apiary's countable current-state quantities live in a
  **1-N child table `apiary_counters`** (`apiary → counters`), **not** as columns on the
  `apiaries` table. Each row is one **typed counter** — `(id, organization_id, apiary_id →
apiaries ON DELETE CASCADE, counter_type text, value int CHECK ≥ 0)` — with **`UNIQUE
(apiary_id, counter_type)`**, so an apiary can never hold two counters of the same type (apiary
  X can never have two "hive" counts). The **known set of counter types** is **validated in the
  owning service** (initially `['hive']`), **not** a DB enum/CHECK on the type — mirroring the
  `data-model.md` §2 "extensible enums" convention (activity `type`, membership `role`) — so
  adding a future countable (nucs, supers, queens, …) is a **code-only append** (server + client
  constants), with **no `apiaries`-table migration**.
- **Hive count is now a counter row.** This **revises D-2's shape** (which kept hive count as a
  plain `apiaries.hive_count` column): the column is **retired**, existing values migrated into
  `hive` counter rows, and the sync-rules bucket, the REST/sync wire shape, and the client schema
  were coordinated in the **same change** (walking-skeleton phase, no legacy clients). **D-2's
  substance stands:** there are still **no hive entities**, and the current-state-vs-event split
  is unchanged — a counter is the apiary's **current state** ("how many hives are here now"),
  while an activity's `hives_involved` attribute is an **event record** ("how many hives this
  harvest touched"). The two are complementary, not redundant.
- **Behavior:** on the detail screen the **hives counter always displays (0 when no row exists)**;
  every other known type renders **only when a row exists**, built generically over the known set
  so a future type appears by adding a constant. Counter writes flow through the offline-sync path
  as their own `apiary_counter` op — record-level LWW keyed by `(apiary_id, counter_type)` with
  upsert semantics (the client-generated row id is not the server's identity) — and are audited in
  `apiaries.audit_log` under `entity_type = 'apiary_counter'` like any change (FR-HIS). API/sync
  reads still expose a top-level `hive_count` field (resolved from the counter, 0 when absent), so
  the decoupling is invisible to consumers.
- **Limit (product owner, 2026-12-26, #644):** every counter holds **at most 1000**, whatever its
  type. A higher new value is refused with a clear message by the client, by the sync route and by
  the REST routes. There is no database constraint: a value saved before the limit stays, and the
  rest of that apiary can still be edited. The new `maximum` on `hive_count` is a breaking API
  change, accepted by the product owner the same day (D-28).
- **Supersedes/refines:** the `hive_count`-column part of **D-2** (kept as a counter, not an
  entity). Touches **FR-AP-7**, FR-HIS-1, D-6 (sync), #256. Design in
  [`docs/architecture/data-model.md`](../docs/architecture/data-model.md) §7.

## D-21 — Journey attribution: smart auto-select with manual override

- **Decision:** an activity carries a **stored, nullable `journey_id`** link — not a purely
  derived value. When logging an activity, the app looks for an **open** journey whose apiary
  and activity type match the activity being logged, and **pre-fills** that journey as the
  activity's `journey_id` (a default, not a hard rule). From the activity form the user can:
  **deselect** the pre-filled journey (leaves `journey_id` null); **switch** to a different
  matching open journey; **create a journey on the spot** (a shortcut starts a new journey —
  name + apiaries + main activity — without leaving the activity form, then attaches the
  activity to it); or **attach to a closed journey** (closed journeys are selectable but
  hidden by default behind a "show hidden journeys" toggle, and saving against one requires an
  explicit confirm-to-proceed warning).
- **Progress and statistics** ("feitos/planeados"; apiaries visited, hives harvested — Σ
  hive-count attribute, D-2 — honey kg, média alças/colmeia) are computed from the **stored**
  `journey_id` links, not a live re-match — editing/deleting an activity, or re-scoping a
  journey's plan, does not retroactively change other activities' links.
- **Narrows FR-JO-4** to one main activity per journey for M4; a manual per-apiary
  activity-list plan is a deferred future extension.
- **Revised 2026-12-26 (user, #752):** closing asks for confirmation, and a closed journey can
  be reopened, online or offline. Reopening makes it selectable and auto-matched again;
  existing `journey_id` links do not change.
- **Supersedes:** Q-JOUR. **Touches:** FR-JO-1, FR-JO-4, #38, #39, #46.

## D-22 — Cloud AI provider & GDPR posture

- **Decision:** the cloud AI provider is **not yet chosen** — Google, AWS, Anthropic, and
  other candidates are all live options, resolved via a dedicated research spike (EPIC-08)
  rather than assumed to be any one vendor. Hard requirements for the chosen provider: a
  signed **Data Processing Agreement**, and **EU-region processing** available (or an
  explicit, user-consented exception if unavailable). **Not** a hard requirement: a
  no-training/no-retention-for-training guarantee — the research spike records whether each
  candidate offers one and prefers a provider that does when terms are otherwise comparable,
  but a provider that may train on submitted data is acceptable **provided the consent screen
  discloses this plainly** (an explicit "may be used to improve provider models" line, not
  just "sent to a processor").
- **PII minimization rule:** prompts sent to the provider carry only the data needed to
  answer the scoped question; personal identifiers (names, emails, etc.) are minimized or
  omitted where not required to answer it.
- **Consent UX:** drafted against GDPR requirements and general good practice at spec/design
  time (not specified further here).
- **Supersedes:** Q-AICLOUD. **Touches:** FR-AI-1, NFR-AI-1, NFR-CMP, #63, #66,
  EPIC-08's provider-research story.

## D-23 — Todo assignment: optional assignee, not an access boundary

- **Decision:** todos gain an optional `assignee` field, referencing an org member. Default
  is unassigned. Both assigned and unassigned todos remain **visible and actionable to every
  member of the organization** (FR-TEN-2) — assignment is a "who's taking this" hint, not an
  access-control boundary.
- **Supersedes:** Q-TODO. **Touches:** FR-TD-1.

## D-24 — Notifications: in-app only for v1, checked on app-open

- **Decision:** the v1 notification system covers two event families: **todo due-date
  reminders** (FR-TD-1) and **sync results** — a push failure that needs the user to fix
  rejected queued changes (FR-OF-2's notify-and-fix rule) and sync completion. Delivery is
  **in-app only** (toast/banner via the existing app-shell chrome — offline banner, sync
  pill, save/sync toasts); there is no backend push service or device-token registration in
  the PWA phase, so **push notifications are deferred to the native phase** (M10/M11, EPIC-15).
  Because there's no background service in the PWA phase, the notification check runs **when
  the app is opened or brought to the foreground**, not on a timer or poll.
- _Refined (2026-07-27, user-confirmed, milestone-planning pass on M9):_ two gaps D-24 left open,
  now resolved. **Reminder audience is org-wide, not assignee-restricted:** a todo due-date
  reminder fires for every org member who opens the app, consistent with D-23's "assignment isn't
  an access boundary — every member sees every todo"; the assignee is not a notification filter.
  **Repeat policy is once per condition change:** a given todo-due or sync-result condition
  notifies once when it first becomes true and does not re-fire on every subsequent app-open while
  the same condition persists unchanged — only a genuine state change (a new failure, a todo newly
  crossing into due-soon/overdue) re-fires it. Also: the native-phase push channel this decision
  defers had no tracking issue; **#489** (M10 · Android) now owns it.
- **Supersedes:** Q-NOTIF. **Touches:** FR-ST-1, FR-TD-1, FR-OF-2, #82, #489.

## D-25 — Import semantics: apiaries-only, merged with assisted matching, deferred to M12

- **Decision:** v1 import is scoped to **apiaries only** (not activities or journeys), and is
  delivered in its own milestone (**M12**), scheduled after all other feature milestones —
  reflecting that it is a lower-priority, more migration/admin-flavored capability than the
  rest of the field app (D-14 revised accordingly). Import **merges** with the existing
  apiary set: when an imported apiary's name matches an existing one, the app **suggests the
  match** to the user ("is this the same apiary?") rather than silently merging or silently
  creating a duplicate — the user decides per suggested match whether to merge into the
  existing record or create a new one. Imported apiaries **always receive newly-generated
  IDs**; file-supplied IDs are never trusted as identity. A **dry-run preview** (what will be
  created / updated / left as a suggested-match decision) is mandatory before the import
  commits. Import writes flow through the normal apiaries-service write path — record-level
  LWW (D-6), atomic write-back + validation parity (D-12), history capture (FR-HIS-1) — no
  privileged import bypass.
- **Supersedes:** Q-IMP. **Refines:** D-14 (adds the Import milestone, M12). **Touches:** FR-IE-2,
  #70.

## D-26 — Cloud hosting: Scaleway Kapsule (managed Kubernetes)

- **Decision (user, 2026-07-18):** production/staging deployment targets **Scaleway Kapsule** — a
  **managed Kubernetes control plane** (free, HA, EU-region) with pay-as-you-go worker nodes.
  Kept **vanilla/portable per NFR-ARC-2**: no Scaleway-specific managed services (managed
  database, managed IAM, etc.) are adopted — the existing self-hosted stack (CloudNativePG
  Postgres, Authentik, PowerSync, MinIO) deploys **unchanged** onto Kapsule via the existing Helm
  umbrella chart + Flux GitOps (D-13), the same way it deploys onto the local k3d dev cluster
  today.
- **Alternatives considered:** **Hetzner Cloud** (cheapest, but self-managed k3s — extra ongoing
  control-plane ops burden the project doesn't need yet); **OVHcloud MKS** (also a free EU managed
  control plane, but pricier entry, ~€18/mo vs. Scaleway's ~€6.34/mo); **DigitalOcean, IBM Cloud,
  AWS, GCP, Azure** (all can satisfy the compliance bar below with an EU region + signed DPA, but
  cost more and/or fit less naturally for a small, cost-conscious single-org v1, per C-1/D-4).
- **Compliance bar (not a data-sovereignty requirement):** the deciding compliance constraint is
  the same one **D-22** already established for the AI provider — an **EU-region + signed DPA**,
  not a requirement that the vendor itself be EU-incorporated. Scaleway (French, EU-native) clears
  this easily; it was chosen on **cost + low ops burden**, not because non-EU vendors would have
  failed `NFR-CMP-1`.
- **Why Scaleway specifically:** its managed control plane is **free permanently** (not a trial),
  the cheapest of the managed options evaluated, and its **S3-compatible Object Storage** is a
  drop-in swap for MinIO later — exactly what `NFR-ARC-2`'s "object storage now, swap to cloud
  later" already anticipated.
- **Scope — this decision is the hosting provider only.** It does **not** resolve backup/DR targets
  (decided later, D-40) or **#90** (GDPR data export/erasure UI), both scheduled at
  **M6 · Export** (D-14). Standing up a Scaleway cluster **ahead of that work**
  means the first real deployment should be **staging-grade** (the already-scaffolded, currently
  unused `environments/staging.yaml`) — not a `prod` environment holding real user data — until
  DR and GDPR export/erasure land. Also not yet covered: production-grade TLS (currently
  self-signed, dev/CI-grade — see `docs/architecture/platform.md`'s "Not yet covered here") and
  Authentik/RBAC hardening, both still open under EPIC-14 (#15).
- **Amendment (user, 2026-12-26): one managed service is allowed, outbound email.** Staging, and
  later prod, send through **Scaleway Transactional Email** (#417). Running our own mail server
  means maintaining IP reputation, which is not worth it at this size. It stays portable: we use
  plain SMTP only, so changing provider means new values, a new key and new DNS records. Each
  environment has its own sending domain and send-only key. Each environment also has its own
  Scaleway Project (user, 2026-12-26): staging stays in the current Project, and prod gets its own
  when it is set up. GDPR (`NFR-CMP-1`): processed
  and stored in France (`fr-par`), under Scaleway's DPA. Scaleway keeps recipient, subject, sending
  IP, delivery status, times and server answers while the sending domain is active; erasing them
  needs a support ticket (#90). Invited people are not users yet. Scaleway must be named as a
  processor in the privacy policy (#487). D-22's consent covers AI only, not this.
- **Amendment (product owner, 2026-12-27): a second managed service, Object Storage for database
  backups**, in a Scaleway project of its own (D-40). It stays portable: the backups use the S3
  interface.
- **Supersedes:** none — no `Q-*` previously tracked cloud-hosting choice; this is a new decision.
- **Touches:** `NFR-ARC-2`, `NFR-ARC-3`, `NFR-CMP-1`, D-13 (GitOps extends to a new
  `clusters/`/`apps/` env), D-22 (analogous DPA/EU-region bar), `infra/`,
  [`docs/architecture/platform.md`](../docs/architecture/platform.md), EPIC-14 (#15, #90, #92).

## D-27 — Deploy pipeline: release-triggered, PR-based promotion (replaces GitOps image-automation)

- **Decision (user, 2026-07-19):** deployments are driven by **published GitHub Releases**, not by
  Flux image-automation watching the registry. A release tag suffixed `-rc` (e.g. `v1.2.3-rc1`)
  targets **staging**; an un-suffixed tag (`v1.2.3`) targets **prod**, gated behind the
  `production-gate` GitHub Environment's required-reviewer approval. CI builds and tags the image
  set for that exact release version and opens a small tag-bump **pull request** against the
  GitOps state; a human merges it and Flux (unchanged, still read-only) reconciles. No component
  ever holds a standing git-write credential, and the flow works within `main`'s existing PR-only
  branch protection.
- **Amendment (user, 2026-07-21):** the approval-gate environments were renamed
  `staging-gate`/`production-gate` (from `staging`/`production`), freeing the plain
  `staging`/`production` environment names for the beekeepingit-gitops repo's `notify-deploy`
  workflow to record the _actual_ deploy (when its tag-bump PR merges), not the release approval —
  see ADR-0018's addendum.
- **Amendment (user, 2026-12-26): who merges the promotion PR.** For **staging**, the AI agent cuts
  the release and merges the promotion PR on its own, without asking. For **production**, the agent
  asks the user while planning the release and goes ahead only with a yes; the `production-gate`
  approval stays. This replaces "a human merges it" above.
- **Why image-automation was dropped:** Flux's `image-automation-controller` requires a **standing
  git-write credential** (a deploy key) to auto-commit tag bumps to `main` — rejected by the user. A
  direct-push-after-approval variant is also **impossible on this repo**: `main` requires PRs, and
  GitHub's "allow specified actors to bypass required PRs" is **organization-repo-only** — this is a
  personal (`owner_type: User`) repo, so nothing short of a repo-admin credential could push, which
  is the same standing secret merely relocated. The release → PR → merge pattern needs no standing
  credential at all.
- **GitOps repo split:** `infra/gitops/` moves to its own **`beekeepingit-gitops`** repo; the Helm
  chart (`infra/helm/beekeepingit/`) stays in this repo. Now that the mechanism is PR-based (not
  direct-push) this is pure structural hygiene, not a security trade-off — Flux sources the chart
  from this repo and the release-manifests from the new one (a supported split). `release-deploy.yml`
  opens its tag-bump PR against the new repo, which needs a scoped token or a small GitHub App —
  the fine-grained `GITOPS_PR_TOKEN` PAT.
- **Supersedes:** [ADR-0014](../docs/adr/0014-cicd-pipeline.md)'s decision #4 (deploy via Flux
  image-automation). The image-reflector/image-automation controllers, the `ImageRepository`/
  `ImagePolicy`/`ImageUpdateAutomation` objects, and every `$imagepolicy` setter marker are removed;
  `build-publish.yml` stays as pure per-PR CI (lint/test/build/scan), no longer a deploy trigger.
- **Recorded in:** [ADR-0018](../docs/adr/0018-release-triggered-deploy-pipeline.md).
- **Touches:** `NFR-ARC-3`, `NFR-MNT-1`, D-13 (Flux GitOps unchanged, still read-only), D-26 /
  [ADR-0017](../docs/adr/0017-scaleway-cloud-hosting.md), EPIC-13 (#88), EPIC-14 (#89 — the git-write
  credential this removes the need for).

---

## D-28 — Pre-launch OpenAPI breaking change accepted: apiary `location` required on `POST /apiaries`

- **Decision (product owner, 2026-07-21):** apiary **`location` is now mandatory at every layer**
  — client create/edit form validation, offline sync-apply validation, the OpenAPI
  `ApiaryCreate.required` list, REST service validation, and a DB `NOT NULL` constraint
  (`00008_baseline.sql (previously 00008_apiary_location_not_null.sql)`) — per **FR-AP-7** (see its refined entry in
  `functional-requirements.md`) and **#341**. This **supersedes** the walking-skeleton-era
  "location optional" stance the original `00008_baseline.sql (previously 00003_add_apiary_location.sql)` migration and
  `ApiaryCreate` schema assumed, and is distinct from #252's unrelated free-text `place_label`
  search field.
- **Resulting breaking change accepted, not deferred:** marking `location` required on
  `POST /apiaries` is a breaking OpenAPI change (`oasdiff`'s
  `request-property-became-required`), which the CI breaking-change gate (`taskfiles/openapi.yml`
  `openapi:breaking-diff`, ADR-0003 §1/§5) flags by design. The product owner confirmed
  **2026-07-21** that shipping it now is acceptable: the app is **pre-launch** — there are **no
  clients** consuming the API yet, and the cluster and databases are recreated rather than
  migrated — so a breaking change here has no real-world blast radius. The gate itself is **not**
  disabled; the specific change is recorded as a sanctioned exception in
  [`contracts/openapi/.oasdiff-ignore`](../contracts/openapi/.oasdiff-ignore) — an
  `oasdiff` `--err-ignore` file, one sanctioned change per line, each citing its issue/decision —
  so every _other_ breaking change still fails CI.
- **Not yet covered by an ADR:** ADR-0003 doesn't itself define a "pre-launch breaking changes are
  OK" carve-out (its versioning conventions in §5 assume a shipped client base); this decision is
  the carve-out, recorded here rather than misattributed to existing ADR text.
- **Revisit before GA:** once real clients exist, this exception (and the `.oasdiff-ignore`
  pattern generally) must be revisited — either removed once no longer relevant, or replaced by
  proper `/v2` versioning per ADR-0003 §5 if a similar change is ever needed post-launch.
- **Touches:** FR-AP-7, ADR-0003 (§1 contract-first CI gate, §5 versioning), #341.

---

## D-29 — Default landing screen: Tasks (Tarefas), open tasks sorted by priority

- **Decision (product owner, 2026-07-24):** after login the app lands on the **Tasks
  (Tarefas)** screen, not Apiários. The task list defaults to **non-closed (open)** tasks,
  sorted by **priority** (most urgent first). Bottom-nav tab order is unchanged. From
  field-testing feedback (#427).
- **Rationale:** the daily field workflow starts from "what do I need to do today", not the
  apiary list.
- **Amended (product owner, 2026-09-03, #658):** the landing screen is **no longer the Tasks
  list** — it is a **Home summary** of what needs attention (overdue/due-soon tasks, open
  journeys, apiaries not visited recently). The **rationale above is unchanged and is the reason
  for the amendment**: a raw task list answers "what do I need to do today" for one tab only, and
  answers nothing at all for a new organization. The rest of this decision **still stands** — when
  the Tasks list _is_ opened it still defaults to open tasks sorted by priority. The tab set
  itself changed with the amendment; that is recorded in [D-35](#d-35--bottom-nav-tab-set-home-replaces-the-assistant-placeholder-at-the-centre).
- No prior decision governed the app's initial screen; this records it. **Touches:**
  `area/todos`, #427, EPIC-17 (#430), #658, D-35.

---

## D-30 — A journey may be created with zero apiaries (plan filled in later)

- **Decision (product owner, 2026-07-24):** the journey create/edit form no longer requires
  at least one apiary; a journey can be saved with an **empty plan** and apiaries added later
  via edit (the data layer already supports this — `JourneysRepository.create` documents
  `apiaryIds` may be empty). The name-required rule stays. From field-testing feedback (#428).
- **Relaxes FR-JO-4's create-time UX** ("select the apiaries to be visited"): apiary selection
  at create time becomes optional, not mandatory; FR-JO-4's intent (a journey plans apiaries)
  is unchanged, only the mandatory-at-create gate is lifted.
- **Relates to D-21** (attribution) and the planned D-31 (attaching an activity whose apiary the
  journey did not plan adds that apiary to the plan). **Touches:** FR-JO-4, D-21, #428, EPIC-17 (#430).

---

## D-31 — Attaching an activity to a journey that didn't plan its apiary adds the apiary to the plan

- **Decision (product owner, 2026-07-24):** the activity form's journey picker can (behind a
  toggle, distinct from the closed-journey "show hidden" toggle) offer **open journeys whose
  plan does not include the current apiary**, still filtered to the matching main activity type.
  Selecting one attaches the activity (`journey_id`, D-21) **and adds the current apiary to that
  journey's plan** (`journey_plan_items`). From field-testing feedback (#428 Part B, #440).
- **Rationale / invariant:** keeps "apiaries visited vs planned" coherent — the attached apiary
  becomes planned+visited (visited is always a subset of planned; feitos/planeados never exceeds
  100%). Makes zero-apiary journeys (D-30) usable: their plan fills in as activities are logged.
- **Extends D-21** (which matched only journeys whose plan already includes the apiary).
  **Touches:** FR-JO-1, FR-JO-4, D-21, D-30, #428, #440, EPIC-17 (#430).

---

## D-32 — Administration is two-tier: organization admin + platform operator

- **Decision (product owner, 2026-07-26) — reverses the earlier "no system-wide app admin"
  answer.** Administration has **two tiers**. The intended product includes an **app admin
  console for the BeekeepingIT owners** — managing organizations, users and roles across the
  whole platform, expanding to further administration features later.

  | Tier                                | Who                                                                  | Scope                 |
  | ----------------------------------- | -------------------------------------------------------------------- | --------------------- |
  | **Organization** (EPIC-10, built)   | a **member** of an organization whose membership role is `admin`     | that one organization |
  | **Platform** (EPIC-18 #463, intent) | a member of the IdP **`platform-operator`** group; not an org member | every organization    |

- **Supersedes:** **Q-ROLE** — whose earlier answer, _"admin is organization-scoped; there is no
  system-wide application admin"_, is **replaced** by this two-tier answer. The org-scoped half
  still stands; the "no system-wide admin" half does not.
- **The organization tier is unchanged.** Customers keep self-service member management exactly
  as EPIC-10 shipped: `admin` vs `user` remains the fixed **membership** role in
  `organizations.memberships`, resolved server-side per request, and **D-3** (org creator = its
  first admin, last-admin guard) still governs it. The platform tier sits **above** it; it does
  not replace or weaken it.
- **Platform authority is not org membership.** It comes from the IdP **`platform-operator`
  group**, surfaced to the services as a **verified token claim** (EPIC-18 #465) — never asserted
  by the client, never derived from joining an organization.
- **D-7 is unchanged** — account/credential lifecycle (create, disable, password reset, MFA)
  stays at the IdP; the console manages **memberships and roles only**.
- **Uses NFR-ROL-1's "more roles may exist later" hook** — the platform tier _is_ that expansion,
  added as a **tier above** membership rather than as a third membership role.
- **Tenancy carve-out (the risk).** ADR-0002's rule that cross-organization access returns `404`
  (never `403`) still protects tenants; platform operators need real data across that boundary,
  so the carve-out must be **narrow, per-endpoint and test-proven** (a non-operator still gets
  `404`). Designed and recorded in its own ADR under EPIC-18 (#466) — not decided here. **Built:**
  [ADR-0021](../docs/adr/0021-platform-operator-tenancy-carve-out.md) (per-endpoint
  `requirePlatformOperatorOrOrgAdmin`/`...OrgMember`, wired into seven existing organization-
  scoped routes; `groups` never authorizes; non-operators unaffected, test-proven). The member-name
  roster (`GET .../members/names`) was added by the user's decision of 2026-12-26 (#922). Creating
  an invitation (`POST .../invitations`) was added by the product owner's decision of 2026-12-28
  (#1115): a platform operator may invite people to any organization. Listing, resending and
  withdrawing invitations are unchanged: they stay with the organization's admins.
- **Two-step verification (product owner, 2026-12-26, #898, #964).** Required for platform operators and
  for Authentik's own administrator (`akadmin`), which can reset an operator's second step;
  optional for everyone else, organization admins included. An operator who loses their device signs
  in with recovery codes, stored separately. The second step is never recovered by email: if an
  operator's codes are lost too, an Authentik administrator resets it by hand. D-7 is unchanged:
  this lives in Authentik. **Built** (#896, setup and recovery codes; #964, enforcement):
  `docs/architecture/auth.md` §8.28.
- **Touches:** NFR-ROL-1, NFR-ROL-2, NFR-SEC-1, FR-TEN-2, FR-HIS-1, D-3, D-7, ADR-0002, ADR-0004,
  `docs/architecture/auth.md` §3.3/§5.3, EPIC-10 (#11), EPIC-18 (#463), #464, #896, #898, #964.

## D-33 — M6 Export reprioritized to pair with M12 Import; GDPR consent/privacy-policy split out

- **Decision (user, 2026-07-27):** **M6 Export** moves from "as soon as M3/M4 land" to the **very
  end of the rollout**, scheduled alongside **M12 Import**, behind the native rollout (M10/M11).
  All of M6's story-level blockers were already closed —
  this is a **priority call, not a dependency gate**: Export is judged non-critical relative to
  Settings/Notifications (M9), the AI Assistant (M8), and the native rollout.
- **GDPR split (the ripple this reprioritization would otherwise cause):** `#90` ("GDPR:
  data export/erasure, consent records, privacy policy, EU residency") is an **EPIC-14** stream
  story that had landed in M6 under D-14's "milestone of first need" rule. But M8's AI-consent
  story (`#66`) explicitly **reuses `#90`'s consent-record infrastructure** — so deferring all of
  `#90` alongside Export would also defer the compliance gate needed to actually _launch_ cloud AI
  to users (`NFR-AI-1` requires opt-in consent before any data leaves the device), not just delay
  a standalone feature.
  - `#90` is **split**: consent-record storage, privacy-policy versioning/surfacing, and EU-
    residency documentation move to a **new story, `#487`**, which has no dependency on the export
    path and is re-milestoned to **M8** (the new first real need) — unblocking `#66` immediately.
  - `#90` **keeps** the data-export request, data-erasure ("right to be forgotten"), and PII-review
    scope — these genuinely depend on the export path (`#69`) and stay in the deferred M6.
- **Also deferred with M6 (per the same call):** `#69` (CSV/JSON export), `#71` (GDPR
  data-export tie-in), `#92` (disaster recovery), `#294` (honey-lot export field) — none of these
  block M8, M9, or the native rollout.
- **Supersedes:** none. **Refines:** D-14's milestone ordering for M6 and its
  milestone-of-first-need assignment for `#90`. Does not touch D-25 (Import stays split out into
  its own milestone, still last).
  - _Note (2026-09-03):_ this decision was originally written in terms of D-14's "Phase 2" →
    "Phase 6" build phasing, which is now **retired** (see D-14's 2026-09-03 revision). The
    substance is unchanged and stands: M6 sits at the end of the rollout, paired with M12, behind
    the native rollout. Any ordering that still genuinely binds belongs in a `blocked-by` link
    between the specific issues, not in prose.
- **Touches:** D-14, D-25, D-26 (production-readiness still waits on DR + GDPR export/erasure,
  now later), EPIC-09 (#10), EPIC-14 (#15), EPIC-08 (#9), `#66`, `#69`, `#71`, `#90`, `#92`, `#294`,
  `#487`.

## D-34 — Supported locales are European Portuguese (`pt-PT`) and British English (`en-GB`); units are metric

- **Decision (product owner, 2026-09-03):** the app supports exactly **two** locales —
  **European Portuguese (`pt-PT`)** and **British English (`en-GB`)**. The generic `pt` and `en`
  it shipped until now are **no longer offered, stored or resolvable**. Measurement units are
  **metric** (kg, L, km, °C) for both, fixed by the domain rather than derived from the locale.
- **Why the country code is the decision and not a detail.** `pt` and `en` are not neutral
  identifiers: CLDR (via `intl`) resolves them to **Brazilian** and **American** conventions. The
  app was therefore rendering `Sep 3, 2026` (American ordering) to its English readers and
  `1.234,5` (Brazilian grouping) to its Portuguese ones — the wrong conventions for **both** of its
  intended audiences, in a product whose only market is Portugal (C-2). The ambiguity was already
  costing work: `#624` was filed asserting a space thousands separator, correct for `pt-PT` and
  wrong for the `pt` actually shipped, and its acceptance criterion had to be corrected. Naming the
  region makes the intended conventions checkable instead of arguable.
- **What this means concretely** (as built in `#656`): `pt-PT` groups thousands with a
  **non-breaking space** (`1 234,5`); `en-GB` keeps `1,234.5`. Both put the day first in dates.
- **One deliberate override of CLDR: dates always name the month** (product owner,
  2026-09-03). CLDR's medium date for `pt-PT` is the numeric `d/MM/y`, so following the locale
  default would have rendered `3/09/2026`. The app instead **pins the pattern `d MMM y` for both
  locales** — `3 set. 2026` (pt-PT) / `3 Sept 2026` (en-GB) — in
  `client/lib/core/l10n/locale_formatting.dart`. Rationale: on a field app read one-handed in
  gloves, a wholly numeric date is the one form a reader can genuinely get wrong (`3/09` and
  `09/03` are the same characters reordered), while a named month cannot be misread. Readability
  of a date a beekeeper acts on outweighs matching the locale's default here.
  - Only the **pattern** is pinned, never the symbols: the month name stays fully localized,
    including European Portuguese's trailing dot (`set.`, `jan.`, `dez.`).
  - It also pins the field **order** (day first), which is right for both locales shipped today.
    A future locale that orders differently means revisiting this line, not inheriting it.
  - This is the **only** place the app departs from the active locale's own conventions; numbers
    follow CLDR unchanged.
- **English copy is British** (product owner, 2026-12-26, `#753`): user-facing `en-GB` copy uses
  British spelling ("organisation"). Identifiers, routes, columns and keys keep `organization`.
- **Existing profiles are migrated, not stranded.** Every stored `pt`/`en` becomes `pt-PT`/`en-GB`
  — in the database (identity migration `00005`), in the API (a submitted legacy or regional tag is
  normalized before it is stored, so a client running an older cached bundle keeps working), and in
  the client on read. Language choice is preserved; nobody is left on a value the app cannot
  render, and an unsupported **language** is refused rather than silently answered in English.
- **Adding a third locale stays easy** (`NFR-I18N-1`'s "designed to add more languages easily
  later"): a new locale is a new region-qualified ARB pair plus one entry in each of the supported
  sets. It is deliberately an explicit edit — which locales the product supports is a decision.
- **Supersedes:** the **"Units & formats"** open question (`open-questions.md`, Tier 4 — a Tier 4
  clarification that never carried a `Q-*` ID), which asked to confirm metric units and the
  Portuguese locale defaults for dates/numbers. Both halves are answered here; the entry is
  removed.
- **Touches:** `NFR-I18N-1`, Context `C-2`, `FR-ST-1`, `#656`, `#623`/`#624` (whose
  locale-aware input and display now run under the region locales), `#340`, ADR-0003 (the
  identity contract's `locale` field), `client/lib/core/l10n/`, `services/identity`.

---

## D-35 — Bottom-nav tab set: Home replaces the Assistant placeholder at the centre

- **Decision (product owner, 2026-09-03):** the bottom navigation is **apiaries · activities ·
  home · journeys · todos**, with **Home at the centre**. Home is the app's landing screen and the
  post-login and post-onboarding redirect target (amending [D-29](#d-29--default-landing-screen-tasks-tarefas-open-tasks-sorted-by-priority)).
  Still five tabs — the **Assistant tab is removed**, not added to.
- **Why Assistant goes:** the tab renders a "coming soon" placeholder; the feature itself is M8
  (`FR-AI-*`, D-8/D-11). A tab that leads nowhere costs a permanent fifth of the field-app's
  primary navigation. **The AI assistant remains a roadmap item** — this decision removes the
  _tab_, not the feature; it returns when M8 ships.
- **What Home shows:** tasks **overdue or due soon**, **open journeys**, and **apiaries not
  visited recently** — each a count plus the most relevant few, every item tapping through to the
  record or to that list screen filtered to the same set. Plus a genuine **first-run** state (one
  action: add your first apiary) and an **all-clear** state, rather than several empty sections.
- **Explicitly out of scope for the summary:** **sync state** (already in the app-shell header)
  and **pending stock declarations** — [D-19](#d-19--pteu-beekeeping--honey-traceability-obligations-scoped-hipaa-dropped)
  makes the declaration log a record only, deriving no deadlines, so "pending" has no definition
  to surface. This resolves the "what else belongs on it" note in #658 rather than leaving it open.
- **"Not visited recently" = 30 days** with no recorded activity, from the most recent activity
  per apiary; apiaries never visited are included and sort first. No prior requirement fixed this
  number — it is this decision's deliberate default, owned as one constant in the client's
  apiaries feature so other surfaces reuse it rather than re-deriving it.
- **No FAB on Home:** FR-UX-2's quick-add is contextual to the active area, and Home's area is
  every area — no single create action is the right one.
- **Supersedes:** #658's own "this does not change the bottom navigation" note, overridden by the
  product owner on 2026-09-03. **Touches:** FR-UX-1, FR-UX-2, FR-TD-1, FR-JO-1, FR-AP-2, FR-AX-1,
  D-18, D-19, D-29, #658, EPIC-20 (#618).

## D-36 — Third-party map tiles: the location disclosure is accepted and disclosed, not gated

- **Decision (user, 2026-09-05):** the app keeps fetching map tiles directly from the
  third-party providers `D-16` chose (Esri World Imagery as the satellite default, OSM as the
  streets alternative), and **discloses that in the privacy notice** rather than adding a consent
  gate or proxying the requests. This is an explicit acceptance of a known disclosure, replacing
  the previous state in which nobody had decided it.
- **What is actually disclosed**, so the notice can be written accurately and so a future
  revisit starts from facts rather than a re-derivation:
  - A tile URL's `{z}/{x}/{y}` **is** the coordinate. Opening a map tells the provider which
    patch of the world is being viewed — i.e. roughly where an organization's apiaries are — plus
    the requesting user's IP address.
  - It is **not limited to saved apiaries**: the location picker fetches tiles too, so candidate
    sites a user pans over while siting a new apiary are disclosed the same way.
  - Our shipped `Referrer-Policy: strict-origin-when-cross-origin` sends the **deployment's own
    origin** as `Referer` on each tile request, which is what links the traffic to this product
    rather than leaving it anonymous.
  - **Esri is a US company**, so this is a transfer outside the EU/EEA and the notice must say so
    (`NFR-CMP-1`).
- **Why this was defensible to accept:** a Portugal-first, pre-production, single-tenant
  deployment, with the alternatives each carrying a cost disproportionate to the exposure — a
  consent gate buys transparency but not privacy and still needs UI/i18n/a11y work; a gateway
  proxy removes the per-user IP but not the coordinates, costs a service plus bandwidth, and
  **may breach OSM's tile usage policy**, which restricts proxied/bulk use; self-hosting solves
  everything but has no free redistributable global **satellite** basemap, which is precisely the
  layer `D-16` made the default because field users read terrain.
- **Where the text lands:** `#487` (M8) already owns privacy-policy versioning and surfacing per
  `D-33`. The wording above is the input to it; this decision does not create a separate story.
- **What this does NOT settle.** `Q-MAP` stays open on the **production-traffic tile provider**
  (the public Esri/OSM demo endpoints are not meant for production load) and on **offline-tile
  caching**. If that question is later answered with a gateway proxy or a self-hosted provider,
  the disclosure shrinks or disappears as a side effect — at which point this decision should be
  revisited rather than treated as a commitment to the current shape.
  - One licensing fact for that decision, surfaced while fixing `#671`: `flutter_map`'s
    `userAgentPackageName` **cannot work on web** — `User-Agent` is a forbidden header name for
    XHR — so OSM's usage-policy requirement for an identifiable User-Agent is **not satisfied by
    the PWA today**. That is a provider-choice problem, not a privacy one.
- **Supersedes:** none. **Narrows:** `Q-MAP` (its GDPR/consent dimension is settled here; its
  licensing and production-load dimensions stay open). **Touches:** `D-16`, `D-33` (`#487`),
  `NFR-CMP-1`, `NFR-SEC-1`, `FR-AP-3`, Context `C-2`, `#671`, `#487`.

---

## D-37 — Glyph fallback never leaves our origin; emoji is bundled, other scripts stay boxes

- **Decision (user, 2026-09-04, on `#673`):** the web engine's glyph fallback is **pinned to our
  own origin and stays there** — no font is ever fetched from `fonts.gstatic.com`, on any path,
  under any condition. What `#620` traded away to get that is bought back only for **emoji**: a
  **monochrome Noto Emoji** face is served from the fallback prefix itself, so an emoji a user
  typed renders without a third-party request. **CJK, Arabic, Hebrew and every other script the
  bundled faces miss keep rendering as the missing-glyph box**, deliberately.
- **What the trade actually was**, since until now it lived only in code comments — which is half
  of what `#673` asked for. CanvasKit reaches Google two ways, and neither is suppressed by
  `--no-web-resources-cdn` (that flag localises only the engine payload): it downloads its
  hardcoded default family `Roboto` on **every cold load** when `FontManifest.json` declares none,
  and it downloads a Noto font **per uncovered code point** from `fontFallbackBaseUrl` (default
  `https://fonts.gstatic.com/s/`). `#620` closed both — Roboto is bundled, the base URL is pinned
  to the relative `font-fallback/` — at the cost of coverage beyond Archivo/Playfair/Roboto's
  ~896 code points.
- **Why the disclosure is the side that wins:** an IP address handed to a third party, without
  consent, on the **boot path** of a Portugal-first product (`C-2`, `NFR-CMP-1`/GDPR), for a fetch
  that in this app's own premise — used in the field, with no signal (`FR-OF-1`) — would simply
  fail. Unlike the map tiles of `D-36`, this one is avoidable at no functional cost, so it is
  avoided rather than disclosed.
- **Why emoji specifically is bought back, and nothing else:** users type emoji into apiary names
  and into the free-text notes an apiary carries (`FR-AP-8`), so it is the case this product
  actually reaches; the two product locales (`D-34`: `pt-PT`, `en-GB`) are fully covered by the bundled
  brand faces, so no supported UI language depends on the fallback at all (`NFR-I18N-1`). A CJK or
  Arabic face is 5–15 MB for text no user of a Portugal-only product enters; **adding a locale
  whose script the brand faces do not cover means revisiting this line**, not inheriting it.
  **Monochrome, not colour:** Noto Color Emoji is ~10 MB against 865 KB, and a family declared in
  `pubspec.yaml` is downloaded eagerly at boot by `loadAssetFonts` — so the colour build is
  excluded on size, and _any_ `pubspec.yaml` declaration is excluded on principle. The face is
  served **lazily from the fallback prefix** instead.
- **The cost is deliberately on first use, not on boot** (`NFR-PER-1`): the face is in the service
  worker's **runtime** tier, so it is stored the first time an emoji is actually rendered and is
  offline-available from then on, rather than downloaded by every install — which, since a release
  re-primes every installed shell, is a per-release cost for a fallback most users never trigger.
  The residual gap is narrow and is not a regression: a client that has never rendered an emoji and
  is offline the first time it meets one still sees the box, exactly as every build before this.
- **Where it is enforced:** `client/web/font-fallback/NotoEmoji-Regular.ttf` (with its `OFL.txt`),
  served for the engine's whole emoji family prefix by `client/nginx.conf` and, offline, by
  `client/web/service_worker.js` — matching the **prefix** rather than the twelve opaque,
  engine-versioned chunk filenames the engine builds, so a Flutter bump cannot silently reopen the
  box. Guarded by `client/test/emoji_glyph_fallback_test.dart`,
  `client/test/fonts_local_fallback_test.dart` and, in a real browser against the deployed bundle,
  `client/e2e/tests/same-origin-boot.spec.ts`.
- **Supersedes:** none. **Touches:** `NFR-CMP` (`NFR-CMP-1`), `FR-OF-1`, `FR-AP-8`, `NFR-I18N-1`,
  `NFR-PER-1`, Context `C-2`, `D-10`, `D-34`, `D-36` (the same disclosure question, decided the
  other way where the cost of avoiding it was affordable), `#620`, `#673`.

---

## D-38 — On a shared device the local store is purged when the OIDC subject changes

- **Decision (user, 2026-09-08):** the PWA compares the signed-in OIDC **subject** (`sub`) against
  the one the on-device local store was opened for, and **clears the store before reopening it** when
  they differ. This is the third purge trigger, alongside explicit logout and membership loss
  (`D-3`'s tenancy model, `sync.md` §3.5); the gap it closes is the one neither of those covers —
  **closing the browser without logging out**, after which the next person to sign in inherits a
  fully populated store.
- **Why a purge is needed at all, given the org filter.** Every client repository reads with
  `WHERE organization_id = ? OR organization_id IS NULL`. The `IS NULL` half is deliberate — a row
  created offline carries no `organization_id` until write-back stamps it server-side (`FR-OF-1`) —
  and it is precisely the hole: a never-synced row matches for **any** org, so user B reads user A's
  offline todos, journeys and activities regardless of tenancy (`FR-TEN-1`, `FR-TEN-2`,
  `NFR-SEC-1`). Offline — the normal field case — PowerSync never reconciles buckets, so nothing
  self-corrects.
- **What is gained:** a different user signing in on the same device sees nothing of the previous
  user's, synced or unsynced, and sees it from the first frame rather than after a reconcile that
  offline never comes.
- **The purge covers both storage layers, not just the store.** Clearing the PowerSync database
  alone would leave the previous user's `localStorage` snapshots (`bk.profile`, `bk.organization`,
  the notification preferences and dedup state) in place — and those are read as last-known-good
  whenever a post-login fetch fails or the device is simply offline (`#390`). The next user would
  then see the previous user's name, email and organization, and `organizationProvider` would
  resolve to the previous user's **org id**, which is the value every repository read is scoped by.
  So the per-user key list (`kPerUserPrefsKeys`) is shared with logout and cleared by the same
  purge.
- **What is accepted as lost:** user A's **unsynced offline work is destroyed** when user B signs in
  on that device. This is a real cost for an offline-first field app (`FR-OF-1`), accepted on the
  grounds that those rows were never user B's to keep and that the alternative is a tenancy leak.
  The same discard-not-block policy as the other two purge paths applies — there is no prompt,
  because the person who would have to answer it is not the person at the device.
- **What is explicitly preserved:** the **same** subject reopening — a token expiry, a browser
  restart, a background tab restored days later — does **not** purge. That is the whole reason a
  subject comparison was chosen over an unconditional wipe at login, and it is `#664`'s second
  acceptance criterion.
- **Fails closed, with one deliberate exception.** A missing, empty or corrupt marker, or a
  signed-in session whose `sub` cannot be read, all purge: keeping a store whose owner is unproven
  is the one outcome that leaks, while purging one that was in fact ours costs at worst a re-sync of
  data the server still holds. The exception is a boot that resolves **signed out** (an expired
  refresh token, a first run): that defers rather than purging, because nobody is being shown
  anything yet and purging there would destroy the returning user's own field work every time their
  refresh token lapsed — re-introducing the very loss this decision is shaped to avoid. The next
  open that carries a subject decides.
- **One-time migration cost:** a device whose store predates this check has no marker, so the first
  sign-in after the upgrade purges once. Unavoidable — an unmarked store is indistinguishable from
  someone else's — and bounded to a single re-sync per device.
- **Rejected: per-subject partitioning of the local database.** Strictly better on durability —
  each user gets their own store and nothing is destroyed — but materially more work: per-subject
  database naming, an OPFS storage budget, and a stale-subject eviction policy, none of which exist
  today. Revisit if shared devices become a first-class case rather than an edge one.
- **Rejected: stamping `organization_id` (and the owning subject) at write time** instead of at
  write-back. It closes the `IS NULL` hole across **organizations**, but not between two members of
  **one** organization on one device, so it does not literally meet `#664`'s first acceptance
  criterion. It is also a schema/sync-shape change to every locally-created row rather than a
  session-boundary check.
- **Where it is enforced:** `client/lib/core/sync/local_store_owner.dart` (the decision table and
  the `sub` read), called from `powerSyncProvider` in
  `client/lib/core/sync/powersync_service.dart` the moment the database is opened and before any
  repository can read from it; the marker is `bk.local_store_subject` in durable `localStorage`
  (`client/lib/core/storage/local_prefs.dart`), dropped on logout like every other per-user key.
  Guarded by `client/test/core/sync/local_store_owner_test.dart` and
  `client/test/core/sync/shared_device_isolation_test.dart` (the latter with unsynced,
  `organization_id IS NULL` rows present — the actual hole).
- **Supersedes:** none. **Touches:** `FR-TEN-1`, `FR-TEN-2`, `FR-OF-1`, `NFR-SEC-1`, `D-3`, `D-7`
  (the offline-login grace window this bounds on the local-data dimension), `D-10`, `#664`, `#125`
  (the membership-loss purge this joins), `#658`.

---

## D-39 — Recurring maintenance runs through GitHub, with patch deadlines

- **Decision (product owner, 2026-12-26, #540).** No recurring maintenance process may depend on
  Claude or on somebody remembering it. It runs through GitHub: scheduled workflows, update bots,
  and the issues they open. A pull request opened by a bot never merges by itself.
- **Patch deadlines.** A critical fix is deployed within **7 days** and a high one within **30**,
  counted from the first scan that sees a fix. Everything else waits for the monthly update.
- The issue that lists what must be fixed, and by when, **may be public**.
- **Intervals (product owner, 2026-12-27).** A real backup is restored **every 3 months**, and before
  a new major version of Postgres. The agreements on personal data are reviewed **every 3 months**,
  and when a supplier is added or changes. Passwords made inside the cluster are replaced **only
  after a leak**.
- **As built:** [maintenance.md](../docs/operations/maintenance.md) lists every task, who does it and
  how we notice, with what is not watched yet.
- **Touches:** `NFR-SEC-1`, `NFR-MNT-1`, `NFR-OBS-1`, D-27 (a fix still ships by a release), #993.

---

## D-40 — Backups and recovery of the server data

- **Decision (product owner, 2026-12-26 and 2026-12-27, #92; resolves Q-DR).** At most **1 hour**
  of server data is lost, and the service is back within **4 hours** of the owner being alerted.
- Backups go to **Scaleway Object Storage, in a Scaleway project of its own**, so that the cluster's
  key cannot delete them. **Restorable for 14 days** in production and **7** in staging. The files,
  personal data included, are **removed after 28 and 14 days**: the earlier version of an expired or
  overwritten file is kept as long again, so that what a leaked key overwrites can be got back.
- Scope: the server databases. The app's and Authentik's stay **separate**, each with its own backup.
  Data on a device is not backed up: it reaches the server by sync.
- The whole mechanism can be **switched on and off**, and stays off while there are no users. It must
  be on before production opens.
- Staging is destroyed once to test a full restore, confirmed again right before.
- **Mostly not proven live yet.** The mechanism and its weekly drill cover both databases, with
  backups off everywhere; the staging drill (#92) is still to come. An hourly check from outside the
  cluster opens an issue when backups are late (#1024); it can be hours late. As built:
  [ADR-0028](../docs/adr/0028-database-backups-to-object-storage.md).
- **Touches:** `NFR-DR-1`, D-26, D-39, #990, #993.

---

## Open Spikes

- **SP-1** — ✅ **RESOLVED (2026-07-01) → PowerSync** (self-hosted Open Edition). Head-to-head +
  a working k8s prototype (create → offline edit → sync + server-authoritative LWW/conflict-log).
  Recorded in [ADR-0005](../docs/adr/0005-sync-engine-choice.md) /
  [SP-1 report](../docs/spikes/sp-1-powersync-vs-electricsql.md); resolves the D-6 sync engine.
- **SP-2** — On-device LLM feasibility: model + runtime + NL→query accuracy on a
  mid-range phone. **Re-scoped to the native phase** (D-8/D-10) — not PWA-blocking.
