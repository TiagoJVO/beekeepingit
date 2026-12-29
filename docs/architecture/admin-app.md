# Web admin app — architecture (as-built)

> **Status:** As-built for the M7 scaffold ([#72](https://github.com/TiagoJVO/beekeepingit/issues/72))
> plus organization management ([#73](https://github.com/TiagoJVO/beekeepingit/issues/73)),
> member management ([#74](https://github.com/TiagoJVO/beekeepingit/issues/74)), roles &
> permissions management ([#75](https://github.com/TiagoJVO/beekeepingit/issues/75)), and the
> platform-operator organization list, switcher and operator-context indicator
> ([#469](https://github.com/TiagoJVO/beekeepingit/issues/469), EPIC-18
> [#463](https://github.com/TiagoJVO/beekeepingit/issues/463)).
> Covers the app shell, OIDC auth, the admin-role guard, and the admin screens (org view/edit;
> member view/invite/remove/re-role; role-capabilities reference; the platform-operator
> organization picker + switcher).

**Requirements:** NFR-ROL-1 (RBAC), NFR-ROL-2 (separate online-only admin app), FR-ONB-2 (org
details), FR-ONB-3 (membership & invitations), FR-TEN-2 (org-scoped ownership + optimistic
concurrency), FR-HIS-1 (entity history), NFR-SEC-1 (authenticated/authorized API access),
NFR-TST-1 (automated tests), NFR-I18N-1 (`en-GB`/`pt-PT`)
**Decisions:** [D-5](../../requirements/decisions.md#d-5) (React + TS admin, online-only),
[D-7](../../requirements/decisions.md#d-7) (Authentik behind a provider-agnostic OIDC boundary),
[D-32](../../requirements/decisions.md#d-32--administration-is-two-tier-organization-admin--platform-operator)
(two-tier administration: organization admin + platform operator)
**Builds on:** [auth.md](auth.md) (§3.2 admin client, §3.4 token, §5.3 roles),
[oidc-integration.md](oidc-integration.md) (frozen OIDC contract), [ADR-0016](../adr/0016-replace-keycloak-with-authentik.md),
[ADR-0021](../adr/0021-platform-operator-tenancy-carve-out.md) (the platform-operator carve-out
this UI surfaces)

---

## 1. What it is

A **React + TypeScript** browser SPA (`admin/`) for organization administration — the
**canonical management surface** for members, roles and invitations (auth.md §5.3). It is
**online-only** (NFR-ROL-2, D-5): deliberately **no** offline support, service worker, or
PowerSync — that stack belongs to the Flutter field client, not here.

| Concern      | Choice                  | Why                                                      |
| ------------ | ----------------------- | -------------------------------------------------------- |
| Build tool   | Vite                    | tech-stack.md (Admin web app)                            |
| Auth         | `react-oidc-context`    | Generic, discovery-driven OIDC; provider-agnostic (D-7)  |
| Server state | TanStack Query          | Async role/data fetching with loading/error states       |
| i18n         | react-i18next           | Strings externalized; `en-GB`/`pt-PT` (NFR-I18N-1, D-34) |
| Tests        | Vitest + RTL + jest-axe | Behaviour- and accessibility-focused (NFR-TST-1)         |

No CRUD-scaffolding framework (Refine / React-Admin) is adopted yet — there are no screens
to scaffold at this stage (YAGNI); tech-stack.md keeps that option open.

## 2. Authentication (OIDC, provider-agnostic)

Login is **Authorization Code + PKCE** against the platform OIDC provider, driven entirely by
**discovery**: the only provider knob is the **issuer** (`VITE_OIDC_ISSUER`); every endpoint
(authorize / token / JWKS / end-session) is read from the issuer's
`.well-known/openid-configuration`. Swapping the IdP is just changing the issuer
(oidc-integration.md §1). The app is a **public client** — no client secret (auth.md §3.2).

- **Client id** — `VITE_OIDC_CLIENT_ID`, defaulting to `beekeepingit-admin` (the admin
  client in auth.md §3.2). It must match a client provisioned in the IdP; blueprint
  provisioning of that client is an **infra concern**, not app code.
- **Token storage** — access/refresh tokens in `localStorage` via oidc-client-ts
  (`WebStorageStateStore`), shared by the browser's tabs and kept across restarts.
- **Session** — 8 hours from sign-in ([#891](https://github.com/TiagoJVO/beekeepingit/issues/891),
  auth.md §7). The app asks for `offline_access` and renews the 15-minute access token with the
  refresh token, which is not rotated, so renewing does not extend it. It never renews in an iframe
  (`src/auth/adminUserManager.ts`): without a refresh token, or once the provider refuses it (such
  as `invalid_grant`), the login screen shows. A return after the access token expired renews before
  the guard decides. A renewal that fails for any other reason is retried every 5 s while the access
  token lasts, and at least twice. After that the error screen's Retry signs in again, and reloading
  the page renews; at startup the login screen shows instead. Timeouts alone never reach the error
  screen: the library keeps retrying them. Signing in over an earlier session revokes its refresh
  token.
- **Sign-out** — the browser forgets the user, then revokes the refresh token, best effort and for
  at most 5 s, then an RP-initiated logout at the provider, but only while the shared store still
  holds an `id_token` (`src/auth/signOut.ts`). A second tab signing out after the first has none
  to send, and the provider answers that with a `400` (auth.md §8.18), so that tab clears its own
  copy and shows the login screen ([#831](https://github.com/TiagoJVO/beekeepingit/issues/831)).
  The redirect passes through `VITE_OIDC_SIGN_OUT_VIA_PATH` first, so that having opened "Manage
  account" cannot keep the session alive (`src/auth/adminUserManager.ts`, auth.md §8.18,
  [#958](https://github.com/TiagoJVO/beekeepingit/issues/958)).
- **Who is signed in** — the shell shows the `name` claim, then the email, then a localized
  "unnamed account". It never shows `preferred_username`, which for a Google account is a generated
  key ([#838](https://github.com/TiagoJVO/beekeepingit/issues/838)).
- **Account & password** — **out of scope, stays at the IdP** (D-7). The shell links out to
  `VITE_ACCOUNT_URL`; the app never implements account/password flows.

## 3. Authorization — the admin-role guard (NFR-ROL-1)

The `admin`/`user` role is **org-scoped and resolved server-side** from
`organizations.memberships` — it is **deliberately not an OIDC token claim** (auth.md §3.4,
ADR-0004). So the guard does not decode the token for a role; instead:

1. After login the typed API client calls **`GET /v1/organizations/me`** with the bearer
   token. The response carries the caller's own membership `role`
   (`contracts/openapi/organizations.openapi.yaml`).
2. **Only `role === "admin"` reaches the app shell.** A non-admin (`user`, or any future
   non-admin role) gets a clear **"admin access required"** message. A `404` (no active
   membership) gets a **"join an organization first"** message. A `401`/network error gets a
   retryable error screen.

```text
OIDC session ──▶ GET /v1/organizations/me (Bearer) ──▶ role?
                                                        ├─ admin  ▶ App shell
                                                        ├─ user   ▶ Access denied (not admin)
                                                        └─ 404    ▶ Access denied (no org)
```

Decision logic lives in `src/auth/access.ts` as a **pure function** (`decideAccess`) mapping
auth + role-query state to a view — exhaustively unit-tested. `AdminGuard` wires live hooks
(`useAuth`, `useMembershipRole`) into it and is integration-tested for the headline cases
(admin allowed, non-admin denied) with React Testing Library.

> **This guard is the _organization_ tier only** (auth.md §5.3.1). The **platform tier** — a
> `platform-operator` who is **not** a member of any organization, and so would otherwise be
> denied by the flow above — is now built (D-32, EPIC-18
> [#463](https://github.com/TiagoJVO/beekeepingit/issues/463),
> [#469](https://github.com/TiagoJVO/beekeepingit/issues/469)): see §5d below. Nothing in this
> section changed to add it — the platform gate is consulted only from the pre-existing
> "denied: no-org" outcome, so the organization-tier flow documented above is unchanged.

## 4. Authenticated API access (NFR-SEC-1)

`src/api/client.ts` is a minimal typed client: every request attaches
`Authorization: Bearer <access_token>` and maps `401/403/404`/network failures to a typed
`ApiError`. The server remains authoritative — it rejects unauthenticated/expired tokens
(`401`) and non-admin callers (`403`) regardless of anything the client does; the client-side
guard is a UX layer, not a security boundary.

## 5. Organization management (view/edit) — #73

The first administrative screen (`src/components/OrganizationSettings.tsx`, rendered inside the
admin `AppShell`) lets an admin **view and edit their organization's name and address**
(NFR-ROL-2, FR-ONB-2). It is deliberately scoped to the caller's **own** org — there is no
cross-org switcher — and relies on the server to re-enforce admin-only + org-scope (auth.md
§5.3) regardless of the client.

**Read → edit → write, with optimistic concurrency (FR-TEN-2):**

```text
GET /v1/organizations/me ──▶ { org, ETag }         (useOrganization query)
        │  org.id + current name/address prefill the form; ETag is retained
        ▼
edit name / address ──▶ PATCH /v1/organizations/{org.id}   If-Match: <ETag>
        ├─ 200 ▶ cache replaced with fresh record + new ETag; "saved" status
        ├─ 409 ▶ "someone else changed this — reload" alert + reload button
        ├─ 422 ▶ field errors mapped back onto the inputs; save blocked
        └─ network/other ▶ retryable form-level error
```

- **Why read via `/organizations/me`, write via `/organizations/{orgId}`** — the read resolves
  the org id from the caller's active membership server-side (never chosen client-side), so the
  UI cannot target another org; the PATCH path segment is that same resolved id (FR-TEN-2).
- **ETag / `If-Match`** — the `ETag` from the GET is echoed as `If-Match` on the PATCH; a stale
  value (concurrent edit) is a `409`, surfaced as a clear reload prompt rather than silently
  overwriting. On success the query cache is replaced with the returned record **and its new
  `ETag`**, so an immediate follow-up edit uses the current version — no stale write, no manual
  refetch. Because the admin app is served **cross-origin** from the API (§9), a browser only
  lets `getWithETag` read this header when the API sends `Access-Control-Expose-Headers: ETag`
  — provided by the services' CORS middleware (#449). Without it the client reads `etag: null`
  and #73's fail-safe blocks the save with a "reload" message.
- **Validation** — client-side checks (name required, length limits) mirror the server's
  `OrganizationUpdate` rules for fast feedback and **block the save**; the server remains
  authoritative and a `422` maps its field errors back onto the offending inputs.
- **History** — the edit's entity-history row (actor + timestamp) is written **server-side** in
  the same transaction as the domain write ([#289](https://github.com/TiagoJVO/beekeepingit/issues/289),
  FR-HIS-1); the admin app relies on it and does not re-implement history.

The API client (`src/api/client.ts`) gained `getWithETag` and `patch` (with `If-Match`) for this
flow, plus `conflict` (409) and `validation` (422) `ApiError` kinds; the 422 problem body
(RFC 9457 `errors[]`) is parsed so field errors can be localized. Data-fetching + mutation live
in the `useOrganization` hook; pure form validation lives in `src/components/organizationForm.ts`
(unit-tested independently of the widget).

## 5b. Member management (view/invite/remove) — #74

The second administrative screen (`src/components/MemberManagement.tsx`, rendered below the org
screen in the `AppShell`) lets an admin **view the org's members, invite a new member by email
with a chosen role, and remove a member** (NFR-ROL-2, FR-ONB-3, FR-TEN-2, D-3). Like the org
screen it is scoped to the caller's **own** org — the org id comes from `GET /organizations/me`
(resolved server-side), never chosen client-side — and the server re-enforces admin-only +
org-scope (auth.md §5.3) regardless of the client.

```text
GET /v1/organizations/{orgId}/members?limit=&cursor=  ──▶ { data[], page{ next_cursor } }
        │  rows accumulate via useInfiniteQuery; "load more" appears while next_cursor ≠ null
        ▼
invite:  POST /v1/organizations/{orgId}/invitations  { email, role }
        ├─ 201, delivery_status "sent" ▶ "invitation sent" status; roster query invalidated
        ├─ 201, delivery_status "failed" ▶ warning: saved, but the email was not sent
        ├─ 201, delivery_status "pending" ▶ warning: saved, but the send is not confirmed
        ├─ 422 ▶ email field error (bad address); invite blocked
        └─ 409 ▶ "already invited / already a member" form error
remove:  confirm dialog ─▶ DELETE /v1/organizations/{orgId}/members/{userId}
        ├─ 204 ▶ dialog closes; roster query invalidated (soft-remove server-side)
        ├─ 409 ▶ "can't remove the last admin" — dialog stays open (last-admin guard, D-3)
        └─ 404 ▶ "no longer a member" (ADR-0002 — a non-member is 404, never 403)
```

- **Roster + pagination** — `useMembers` fetches the roster with `useInfiniteQuery`, keyed off
  the server's opaque `page.next_cursor` (ADR-0003 keyset pagination); pages accumulate behind a
  "load more" affordance. The `Member` shape is `user_id`/`role`/`status` only; names are the next
  point. The **role control (#75) builds on this same roster** — its per-member role picker slots into the
  table's actions column (§5c).
- **Member names** ([#815](https://github.com/TiagoJVO/beekeepingit/issues/815)) — for each loaded
  page, `useMembers` also reads `GET .../members/names` with the same cursor. The row, its controls
  and both confirmations show that name, cleaned of invisible and reordering characters
  and with stacked combining marks capped at four ([#844](https://github.com/TiagoJVO/beekeepingit/issues/844))
  (`src/components/memberIdentity.ts`, the same rules as the field app). People choose their own
  name, so the row and both confirmations also show the last 8 characters of the id. A member without a name,
  or a failed names request, shows as "Member" plus those 8 characters, and never
  turns the roster into an error. Where a name sits inside a sentence (both confirmations, the
  role-change message and the "Signed in as" line) it is wrapped in Unicode isolates, so a
  right-to-left name cannot reorder the words after it
  ([#845](https://github.com/TiagoJVO/beekeepingit/issues/845)).
- **Invite with a role at invite time** — the invitee's role is chosen from the fixed
  `admin`/`user` model (`InvitationCreate.role`, auth.md §5.3, NFR-ROL-1) via a labelled
  `<select>`, defaulting to least-privilege `user`. Client-side email validation is a fast-feedback
  gate only (`src/components/inviteForm.ts`, unit-tested); the server re-validates (`format: email`)
  and a `422` maps back onto the field.
- **Remove behind a confirmation** — the destructive remove is gated by an accessible
  `role="alertdialog"` (focus moved in on open, `Escape`/Cancel to dismiss, focus restored to the
  triggering row control). The **last-admin guard is server-enforced** (a `409`, D-3) and surfaced
  as a clear message with the dialog kept open — it is deliberately **not** reimplemented
  client-side as the source of truth.
- **History** — invitation and removal entity-history rows are written **server-side** (FR-HIS-1,
  #290); the admin app relies on that and does not re-implement history.

The API client gained `post` (create → JSON body) and `del` (`204 No Content`) for this flow; the
existing `conflict`/`validation`/`not-found`/`network` `ApiError` kinds carry the 409/422/404 cases.
Data-fetching + the invite/remove mutations live in the `useMembers` hook; the typed member/
invitation calls live in `src/api/members.ts` (unit-tested independently).

## 5c. Roles & permissions management (assign/change + inspect) — #75

Roles management (NFR-ROL-1, auth.md §5.3) is **membership-role management** — the fixed,
org-scoped `admin`/`user` model, not IdP realm roles (auth.md §3.3). It adds two things to the
member screen, both behind the same `AdminGuard` and both server-authoritative:

```text
assign/change: roster actions ─▶ per-member role <select> (active members only)
        │  picking a different role opens a confirm dialog (no eager PATCH)
        ▼
        confirm ─▶ PATCH /v1/organizations/{orgId}/members/{userId}  { role }
        ├─ 200 ▶ "member is now <role>" status; roster query invalidated → reflects new role
        ├─ 409 ▶ "can't demote the last admin" — dialog stays open (last-admin guard, D-3)
        ├─ 404 ▶ "no longer a member" (ADR-0002 — a non-member is 404, never 403)
        └─ 403 ▶ "no permission to change roles" (server re-enforces admin-only)
inspect: collapsible "What can each role do?" panel — the §5.3 capability matrix
```

- **Assign/change from the roster** — each **active** member's actions cell carries a labelled
  role `<select>` (`admin`/`user`); an invited/removed member has none (the change endpoint targets
  active members). The select is controlled by the member's current role, so picking a different
  value doesn't mutate eagerly — it opens an accessible `role="alertdialog"` confirmation ("change
  X from _Member_ to _Admin_?"), mirroring the remove dialog (focus moved in, `Escape`/Cancel to
  dismiss, focus restored, focus-trapped). On confirm the change goes via `changeMemberRole`
  (`PATCH .../members/{userId}` with the `MemberRoleUpdate` body — no `If-Match`; the endpoint has
  no optimistic-concurrency precondition). **The new role is enforced server-side on the target's
  next authorized request** (auth.md §5.3) and recorded in entity history with the acting admin +
  timestamp (FR-HIS-1, #290) — the UI just issues the change, announces success via a `role="status"`
  live region, and lets the invalidated roster re-read the new role.
- **Last-admin guard** — demoting the org's only admin is refused server-side with a `409` (D-3);
  surfaced as a clear message with the dialog kept open, **not** reimplemented client-side.
- **Inspect what each role can do** — `src/components/RoleCapabilities.tsx` renders the fixed §5.3
  capability matrix as a real data table (a row header per capability, a column per role, ✓/—
  marks paired with visually-hidden "Allowed"/"Not allowed" text) inside a collapsible
  `<details>`. It is a **faithful mirror of auth.md §5.3** — it documents, it does not decide, and
  the deferred quotas/rate-limit row (D-4) is intentionally omitted as not-yet-a-capability.

The role-change mutation lives in `useMembers` (`changeRoleMutation`, invalidating the roster on
success); the typed `changeMemberRole` call lives in `src/api/members.ts` (unit-tested). No new
`ApiError` kinds were needed — `conflict`/`not-found`/`forbidden`/`network` already cover the cases.
Server-side enforcement of the change (and the last-admin guard + history) is owned and tested by
#290 (Go), not re-tested here.

## 5d. Platform-operator organization list, switcher and operator-context indicator — #469

D-32 adds a second, **platform** tier above the organization tier §§5/5b/5c cover: a verified
`platform-operator` who is a member of **no** organization but administers **every**
organization (ADR-0021). The admin app never reads the `platform_operator` token claim itself —
it is a server-verified, admin-client-only claim (auth.md §3.4) the client has no business
decoding. Instead it infers operator mode from **response codes alone**, exactly the way §3's
organization-tier guard already infers `admin`/`user` from `GET /organizations/me` rather than
the token:

```text
GET /v1/organizations/me ──▶ 404 (no active membership, as §3 already handles)
        │
        ▼
GET /v1/organizations (#467) ──▶ ?
        ├─ 403 ▶ genuinely no organization AND not an operator — the pre-existing §3
        │        "no organization" denial, byte-for-byte unchanged
        └─ 200 ▶ verified platform operator ─▶ organization picker (below)
```

- **The operator's own user record** (#899) — the services refuse an operator who has no
  `identity.users` row, and only `GET /v1/profile` creates one. An operator who never used the
  field app has none, so `useOrganizations` calls it (`src/api/profile.ts`) once per sign-in, after
  the list succeeds and before the picker shows. A non-operator gets the `403` first and creates
  nothing.
- **Where this is decided** — `src/auth/operatorAccess.ts`'s `decideOperatorGate`, a pure
  function mirroring `src/auth/access.ts`'s `decideAccess` (exhaustively unit-tested). `AdminGuard`
  consults it from **exactly one** place: the pre-existing `decideAccess` outcome
  `{ view: "denied", reason: "no-org" }`. Every other `decideAccess` outcome (admin, not-admin,
  loading, login, errors) renders unchanged, and the operator-list query (`useOrganizations`,
  `GET /organizations`) is only `enabled` once that one outcome is reached — it is never fired
  speculatively for an ordinary organization admin. This is what keeps the organization-tier path
  §3 documents provably byte-for-byte unchanged by this story, verified by a regression test that
  a real organization admin never sees the picker (`AdminGuard.test.tsx`).
- **Why not the `Organization.role` field** — a platform operator acting on an organization via
  the carve-out is reported `role: "admin"` by `GET /organizations/{orgId}`, identical to what a
  real admin of that org would see (ADR-0021 Consequences: the wire contract's `Role` enum has no
  third value). The client therefore cannot and does not infer operator mode from anything on the
  fetched organization record — only from the navigational path that got it there (the picker
  selection), tracked as local component state.
- **The organization picker** (`src/components/OrganizationPicker.tsx`) — a searchable, paginated
  list of every organization (`GET /organizations`, `src/hooks/useOrganizations.ts`, the same
  `useInfiniteQuery`/"load more" shape as `useMembers`, §5b). Search is a committed, explicit
  submit (not live-as-you-type) so it is predictable and restarts pagination from the first page.
  Each organization is a native `<button>` row (keyboard-operable without extra script) naming the
  org and its member count; selecting one stores the pick as local state in `AdminGuard`.
- **Selection drives the detail screens** — once an organization is selected, `AppShell` renders
  exactly as it does for an organization admin (§5/§5b), except `orgId` is the **selected**
  organization's id instead of the caller's own, and `OrganizationSettings` is passed that same
  `orgId` so it reads/writes `GET`/`PATCH /organizations/{orgId}` directly instead of
  `/organizations/me` (`useOrganization(config, orgId)` — the default, no-`orgId` call is
  unchanged). `MemberManagement` already accepted an explicit `orgId` (§5b) and needed no change.
- **The operator-context indicator** (`src/components/OperatorContextBanner.tsx`) — a
  **safety-critical**, persistent banner rendered by `AppShell` whenever `operatorMode` is passed,
  naming the organization being administered so a destructive action (edit settings, remove a
  member, change a role) is never taken against the wrong organization by accident. It is
  deliberately **not colour-only** (WCAG 1.4.1): a decorative icon (`aria-hidden`) plus explicit
  text carry the meaning. `role="status"` makes it an assistive-tech live region, announced
  whenever it (re)mounts — including when switching organizations, not just on first entry into
  operator mode. A "switch organization" control returns to the picker.
- **History/attribution** — unchanged from ADR-0021/#470: the server attributes every write to
  the operator's own identity with `actor_scope = 'platform_operator'`; this UI does not
  re-implement or duplicate that attribution.

The typed `listOrganizations`/`getOrganizationById` calls live in `src/api/organizations.ts`
(mirroring the `OrganizationSummary`/`OrganizationList` schemas #467 added); no new `ApiError`
kinds were needed. Tests cover: the operator sees the picker and can select an organization; an
organization-tier admin is unaffected (never sees the picker — the regression test D-32 calls
for); selecting an organization drives the detail screens with **that** organization's data, not
"my organization"; the operator-context banner renders and persists across the selected
organization's screens; and `jest-axe` on the picker, the banner, and the combined operator view.

## 6. Look, phone layout, i18n & accessibility

**Brand** (`D-18`, [#1086](https://github.com/TiagoJVO/beekeepingit/issues/1086), [brand guide](../brand/README.md)).
`src/styles.css` holds the brand tokens and maps them to roles per theme, as the field app's theme
does; rules use the roles. Archivo, Playfair Display and the product logo are imported by Vite from
`client/fonts/` and `docs/brand/logos/`, so there is no copy to drift, and a change there reaches the
admin app at its next build. The tab icon (`public/favicon.png`) is a copy of the field app's, held
equal by a test. Honey fills one button per view: "Send invitation" in the shell, "Change role" in
its dialog, the only action of the sign-in and retry screens.

**Phone** ([#1087](https://github.com/TiagoJVO/beekeepingit/issues/1087)). Under 40rem each roster row
is a block (name; role and status; actions). The table keeps explicit ARIA roles, because changing
`display` drops the implicit ones in some browsers. The operator banner wraps, and stays at the top
only in a window at least 30rem tall. `client/e2e/csp/` checks in a browser at 375px that every member
action is on screen.

All user-facing strings are externalized in `src/i18n/locales/{en-GB,pt-PT}.json` (NFR-I18N-1);
react-i18next auto-detects the language with British English as the fallback. The language chosen in
the account then wins over the browser's (`useAccountLanguage`), for members and operators only,
because reading the profile creates the record. A record nobody has edited (`updated_at` equal to
`created_at`) holds only the server's default and changes nothing, as does a failed read.
The language is never stored in the browser, so one person's choice does not reach the next.
`<html lang>` and the tab's title follow the language.

The locales are **region-qualified** — British English and European Portuguese, the only two the
product ships ([D-34](../../requirements/decisions.md#d-34--supported-locales-are-european-portuguese-pt-pt-and-british-english-en-gb-units-are-metric),
[#659](https://github.com/TiagoJVO/beekeepingit/issues/659); the client did the same in
[#656](https://github.com/TiagoJVO/beekeepingit/issues/656)). `src/i18n/supportedLocales.ts` is
the one place a raw code becomes one of them, and the detector's `convertDetectedLanguage` maps
every detected value through it, so a browser reporting `en-US`, `pt-BR` or a bare `en`/`pt` lands on
a bundle that exists, while a language we do not ship is passed through for `supportedLngs` to
reject. `src/i18n/formatting.ts` is the matching date/number helper: no screen formats a date or a
grouped number yet, so it exists to keep the first one that does on the resolved locale, using
D-34's named-month date pattern (`3 Sept 2026` / `3 set. 2026`) shared with the client.

Screens use semantic landmarks/roles (`main`, `role="alert"`, `role="status"`), labelled controls,
gloves-friendly tap targets of at least 44px (56px for the primary action, D-18), a focus ring and
control borders of at least 3:1 (`src/styles.test.ts`), and light/dark theming.
`jest-axe` asserts the admin shell has no automatically-detectable a11y violations.

## 7. Configuration & secrets

All config is `VITE_*` env vars (`admin/.env.example`); a missing required var renders a clear
**configuration-error** screen instead of a blank page. **No secrets are committed** — the
public-client + PKCE design means there is no client secret to hold.

## 8. Build & CI

`npm run build` (`tsc` typecheck + Vite) emits a static `dist/` bundle, served by nginx via
`admin/Dockerfile` with security headers (`admin/nginx.conf`).

**Content-Security-Policy (#462, NFR-SEC-1).** Enforcing, and built per environment: its
`connect-src` names the auth host and the app host, which `admin/render-csp.sh` fills in while the
image is built. The [web images' CSP](platform.md#web-images-content-security-policy) section covers
how, for this app and the PWA together. One consequence is specific to this app: with no `frame-src`,
an iframe to the auth host is refused, and `X-Frame-Options: DENY` would block the callback page in
it anyway, so the session is renewed with a refresh token (§2,
[#891](https://github.com/TiagoJVO/beekeepingit/issues/891)).

**Component tests wait for requests, not for a clock** (#707). `findBy*` and `waitFor` give up after
one second, which includes the cost of their own first role lookup, so on a busy machine they failed
on a loading state whose data had already arrived. Test render helpers therefore call
`settleQueries` (`src/test/settleQueries.ts`) before the first query.

**Cache policy (#677, NFR-PER-1).** Vite emits **content-hashed** asset filenames
(`dist/assets/index-<hash>.js`, `…-<hash>.css`; `vite.config.ts` overrides none of Vite's output
naming), so `admin/nginx.conf` serves `/assets/*` `max-age=31536000, immutable` while everything
else — `index.html` and every client-side route that reaches it through the SPA fallback —
revalidates with `no-cache`, so a release is picked up on the next load. This is the **opposite**
answer to the client bundle's ([#621](https://github.com/TiagoJVO/beekeepingit/issues/621)), and
deliberately: `flutter build web` emits **zero** hashed filenames, so there `immutable` has no
safe target at all. Two values for one header is exactly what tempts a
`location /assets/ { add_header … }`, and in nginx an `add_header` inside a `location` **cancels
inheritance of every server-level `add_header`** — all four security headers above would silently
vanish for the hashed assets with `nginx -t` green and the pod Ready (#89). The policy is
therefore selected by an **http-level `map`** and applied as a single server-level header, so there
stays exactly one place headers are declared; `admin/src/nginxConf.test.ts` gates both that and the
"no `location` sets headers of its own" invariant, and `helm-e2e.yml` runs `nginx -t` against the
built admin image the way it already does for the client's.

**A missing asset is a `404`** ([#710](https://github.com/TiagoJVO/beekeepingit/issues/710)), not
the SPA's `index.html`, which a browser would try to run as a script. The map keys on the status as
well as the path, so that `404` is `no-cache`: during a release an old pod can give it for a chunk
the new one has, and `immutable` would keep it for a year. `client/e2e/csp/csp-enforced.spec.ts`
checks the served headers of both cases against the built image.
`client/e2e/tests/admin-cache-headers.spec.ts` reads the same cache policy and the security headers
through the cluster's gateway ([#706](https://github.com/TiagoJVO/beekeepingit/issues/706)).

CI wiring:

- **Lint + test** — `ci.yml` → `task ci` → `taskfiles/web.yml` auto-discovers `admin/` and
  runs `npm run lint` / `npm test`.
- **Build + lint + test + image** — `build-publish.yml` detects `admin/` (it has a
  `Dockerfile`) and runs `npm ci && npm run lint && npm test && npm run build`, then builds
  and Trivy-scans the image — the same shape as the Go services and the Flutter client.
  Vite bakes `VITE_*` at **build time**, so `build-publish.yml`'s `admin:latest` is compiled
  with the **dev** hostnames baked in (mirroring the PWA's dev-default `client:latest`), and
  the real per-environment (staging/prod) image is built by `release-deploy.yml`'s
  `publish-admin` job with that environment's URLs (#449, D-27). The `deploy-urls` drift check
  (`scripts/check-deploy-url-drift.sh`) guards those staging/prod URLs against the helm
  overlays, exactly as it does the PWA's.
- **Dependency updates** — Dependabot `npm` ecosystem on `/admin`
  (`.github/dependabot.yml`).

## 9. Serving host & cross-origin CORS (#449)

The admin app is served from its **own host** — `admin.beekeepingit.local:8443` in dev, mirrored
per environment (`gateway.adminHost`, ADR-0016, `oidc-integration.md` §2). As-built infra:

- **Helm** — an `admin` subchart (`infra/helm/beekeepingit/charts/admin`, a Deployment + Service
  behind nginx, mirroring the `pwa` subchart) plus a gateway Ingress rule for `adminHost` → the
  `admin` Service, with `adminHost` added to the gateway TLS Secret's SAN.
- **Image config** — `VITE_OIDC_ISSUER` → auth host, `VITE_API_BASE_URL` → app host,
  `VITE_ACCOUNT_URL` → auth host, `VITE_OIDC_CLIENT_ID=beekeepingit-admin`, baked per
  environment (§8).
- **The admin host's DNS record is opt-in** (#556) — `ADMIN_HOST` is an optional
  gate-environment variable, and while it is unset the `cluster-ops` bring-up scripts skip the
  `admin.` A record entirely. Setting the variable creates nothing on its own: the record appears
  on the next `cluster-ops` `up`/`scale-up` run. Check the current value with
  `gh variable list --env staging-gate`, and the record with `dig +short admin.<zone>`.
- **"Mirrored per environment" means the DEPLOYED values**, in the `beekeepingit-gitops` repo
  (`apps/<env>/beekeepingit-helmrelease.yaml`, D-27/ADR-0018) — not just this repo's
  `environments/<env>.yaml` mirror. Setting only the mirror is what left staging's Certificate
  asking Let's Encrypt for the dev default `admin.beekeepingit.local` and killed renewal for five
  weeks (#556). The gateway chart now fails the render on such a value —
  `gateway.assertPublicHostnames` covers `gateway.appHost`/`authHost`/`adminHost` and
  `global.appOrigin`/`global.adminOrigin` for loopback and reserved names (#615), and also
  rejects an `adminOrigin` with an empty `adminHost`. Create the A record **before** adding the host to the deployed values: a host with
  no A record only swaps a `rejectedIdentifier` failure for a failed HTTP-01 challenge, and one
  failed authorization invalidates the whole multi-SAN order (ADR-0020 consequences).

Because the admin origin is **different** from the app-host API, the admin app's `fetch()`es are
cross-origin. The API therefore answers CORS:

- **Where** — a shared middleware in `services/servicetemplate/cors`, wired into every service's
  router by `servicetemplate.New`. Kept out of the gateway (a plain, controller-agnostic
  `networking.k8s.io/v1` Ingress, NFR-ARC-2) so a controller swap can't drop CORS, and so every
  service inherits identical behavior.
- **What** — for an allowed `Origin`: echoes it (never `*`, credentials are allowed), sets
  `Access-Control-Allow-Credentials: true`, and — the load-bearing bit for FR-TEN-2 —
  **`Access-Control-Expose-Headers: ETag`**, without which a browser hides the `ETag` from
  `getWithETag` and the optimistic-concurrency `If-Match` round-trip (§5) can't work
  cross-origin. Preflight `OPTIONS` is answered `204` ahead of JWT auth with
  `Access-Control-Allow-Methods` (incl. `PATCH`/`DELETE`) and `Access-Control-Allow-Headers`
  (incl. `Authorization`/`If-Match`/`Content-Type`).
- **Config** — the allowlist is `CORS_ALLOWED_ORIGINS` (per-environment, from
  `global.adminOrigin`); empty disables CORS (same-origin services). The IdP **audience**
  contract is untouched — services still validate `OIDC_AUDIENCE=beekeepingit-pwa`.
