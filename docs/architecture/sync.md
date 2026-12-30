# Sync & Conflict-Resolution Architecture

> **Status:** High-Level Design (HLD) for v1 — the target the M0 build realizes; refined toward
> as-built as the sync path lands. Builds on
> [service-decomposition.md](service-decomposition.md), [data-model.md](data-model.md) and the
> **engine pick** ([ADR-0005](../adr/0005-sync-engine-choice.md) → **PowerSync**). Intent lives
> in [../../requirements/](../../requirements/).

**Issue:** #106 · **Epic:** #103 (EPIC-DESIGN) · **Milestone:** M0
**Requirements:** FR-OF-1, FR-OF-2, FR-OF-3, FR-HIS-1, FR-TEN-2, NFR-ARC-1, NFR-ARC-3
**Decisions:** [D-6](../../requirements/decisions.md#d-6--data--offline-sync-postgresql--postgis-sqlite-on-device-managed-sync) (sync engine + shape),
[D-12](../../requirements/decisions.md#d-12--offline-sync-write-back-atomic-validation-parity-notify-and-fix) (write-back integrity),
[D-11](../../requirements/decisions.md) (AI writes via owning service), [D-10](../../requirements/decisions.md) (PWA-first), [D-5](../../requirements/decisions.md) (Flutter)
**Questions:** resolves [Q-SYNC](../../requirements/decisions.md) (removed from open-questions; this doc + [ADR-0006](../adr/0006-sync-conflict-resolution.md) are its place of record)
**Depends on:** #104, #105, #54 (SP-1) · **ADR:** [0006-sync-conflict-resolution](../adr/0006-sync-conflict-resolution.md) (+ [0005](../adr/0005-sync-engine-choice.md) engine)

---

## 1. Scope

How the offline-first client (D-10 PWA now, native later) stays in sync with the
authoritative Postgres services (D-6), and how concurrent edits reconcile. Concretely, this
document decides the five things #106 owes:

1. the **replicated client slice** — what data reaches each device, and how it is scoped (§3);
2. the **conflict-resolution policy** — server-authoritative record-level **last-write-wins +
   conflict log** (§4);
3. the **sync-publication contract** every owning service must honor (§5);
4. the **cross-service write-back atomicity mechanism** (the open part of D-12) (§6);
5. the **offline → online reconciliation flow**, including history (FR-HIS) (§7) and the
   **connection-quality push gate** (§7.1, FR-OF-3), plus the **notify-and-fix** UX (§8) and
   **client↔server validation parity** (§9).

The **engine is already chosen** — PowerSync, self-hosted (Open Edition), in
[ADR-0005](../adr/0005-sync-engine-choice.md); the [SP-1 report](../spikes/sp-1-powersync-vs-electricsql.md)
proved create → offline edit → sync + server-authoritative LWW/conflict-log end-to-end. This
design is **engine-aware but isolates engine specifics behind the contract in §5**, so the sync
engine remains swappable (NFR-ARC-2).

**Client-side seam (as built, #55).** On the client, `client/lib/core/sync/local_store.dart`'s
`LocalStoreEngine` is the concrete NFR-ARC-2 boundary: a minimal read/watch/write/`clear()`
interface that feature repositories (e.g. `features/apiaries/apiaries_repository.dart`) depend
on instead of a concrete engine type. `powersync_local_store.dart`'s `PowerSyncLocalStore` is
the only implementation today, and is the one file outside `core/sync/` allowed to import
`package:powersync`. `clear()` disconnects and wipes every locally-replicated row plus the
upload queue (`PowerSyncDatabase.disconnectAndClear`) — exposed on the interface now for the
logout data-wipe **#125** will wire up, not added ad hoc later.

**When any of this actually runs.** The conflict/atomicity machinery is a property of the
**offline-deferred push** only: writes made while a device is disconnected and replayed later.
**Online writes go straight through the normal service API** and conflict at the database like
any concurrent request (`409`/`If-Match`, [api-contracts.md](api-contracts.md) §4). Two users
editing the _same_ record inside overlapping _offline_ windows is rare — the design is
deliberately **optimized for "rare": cheapest viable path now, with the stronger options kept
open** (§6, §10).

---

## 2. Mental model

```text
   ┌─────────────────────────── device (offline-first) ───────────────────────────┐
   │  Flutter app  ──writes──▶  local SQLite  ──▶  PowerSync CRUD upload queue      │
   │      ▲                     (OPFS/IndexedDB on web; native SQLite on mobile)    │
   │      │ reads (offline)            │ crash-surviving, FIFO, one client tx/unit  │
   └──────┼──────────────────────────┼─────────────────────────────────────────────┘
          │ ▲ replicate down          │ ▲ upload up (only when online)
   slice  │ │ (Sync Streams)          │ │ (uploadData → one server endpoint)
          ▼ │                         ▼ │
   ┌──────────────── cluster ─────────────────────────────────────────────────────┐
   │  PowerSync service ──logical replication──▶ Postgres (publication "powersync") │
   │        ▲ org-scoped bucket per device                     ▲ owns each schema   │
   │        │                                                  │ (no cross-schema tx)│
   │  write-back coordinator ──validate-all, then apply──▶ owning services' APIs ───┘
   │        ▲ (single client-facing endpoint = the seam, §6)                        │
   └────────┴──────────────────────────────────────────────────────────────────────┘
```

- **Down (read path):** PowerSync **Sync Streams** replicate the **org-scoped slice** into the
  device's local SQLite. The client reads/queries locally — offline by default (§3).
- **Up (write path):** local writes land in SQLite immediately (optimistic) and queue in
  PowerSync's persistent CRUD queue. When online **and the link clears the quality gate
  (§7.1, FR-OF-3)**, `uploadData` posts each **client transaction**
  to **one** server endpoint (§6); the owning services apply it authoritatively (§5), and the
  result replicates back **down**, so the client converges (§4, §7).

---

## 3. The replicated client slice (what syncs)

### 3.1 Scoping — organization-first, user is attribution only

Per [FR-TEN-2](../../requirements/functional-requirements.md), **the organization is the unit of
ownership and all members share its data**. So the slice is **org-scoped**: a device receives
**every row of its active organization** for the syncable entities below — not a per-user subset.

The "**and by user for activity ownership**" in [D-6](../../requirements/decisions.md#d-6--data--offline-sync-postgresql--postgis-sqlite-on-device-managed-sync)
is about **attribution, not slice filtering**: `activities.performed_by` records _who_ did each
activity (stamped server-side from the verified identity), but every org member still syncs and
sees **all** the org's activities. No per-user narrowing is applied in v1. (A user-scoped stream
is the reserved extension point should any per-user-private entity appear later — none exists
today.)

### 3.2 What replicates down

| Entity (owning service)                              | Syncs to device                           | Direction            | Why                                                                                                                          |
| ---------------------------------------------------- | ----------------------------------------- | -------------------- | ---------------------------------------------------------------------------------------------------------------------------- |
| `organizations` (the **active** org)                 | that one row                              | read-only on device¹ | tenant root, names/settings for the UI                                                                                       |
| `memberships`, `users` (org roster, minimal profile) | the org's members                         | read-only            | display `performed_by` / `assigned_to` names offline                                                                         |
| `apiaries`                                           | all org rows                              | read-write           | core field entity (incl. PostGIS location for offline proximity, [data-model.md](data-model.md) §6)                          |
| `activities`                                         | all org rows                              | read-write           | core field entity; `performed_by` attribution                                                                                |
| `journeys`, `journey_plan_items`                     | all org rows                              | read-write           | planned-vs-actual in the field; attribution rides `activities.journey_id` (D-21), not a `journeys`-owned table               |
| `todos`                                              | all org rows                              | read-write           | field task capture                                                                                                           |
| `audit_log` (recent window)                          | recent history for the org's entities     | read-only            | "view history" works offline for **recent** changes (§7); deep history is an online read ([history.md](history.md) §6, #107) |
| `sync_conflict_log` (own org)                        | conflict rows touching the device's edits | read-only            | surface "your offline edit was superseded" (§4, §8)                                                                          |

¹ _Read-only on device_ = the app has no UI path to edit it offline; org/membership admin is an
**online** Admin-App concern (NFR-ROL-2). It still replicates down for display.

### 3.3 What does **not** sync

- **`ai` schema** (`ai_consents`, `ai_query_log`, `ai_action_log`) — the assistant is
  **cloud + online-only** in the PWA phase (D-8/D-10); nothing AI is available offline. A
  _confirmed_ AI action becomes an ordinary edit and then syncs like any edit (D-11).
- **`invitations`** — an online admin flow (email round-trip); not a field entity.
- **`identity.entitlements`** — feature-toggle flags **may** replicate down **read-only** (small,
  useful offline for gating UI), but are never client-writable (D-4 stub).
- IdP internals, PowerSync bucket-storage DB, and any other service's private schema.

### 3.4 How the slice is defined & scoped — PowerSync Sync Streams + a short-lived sync token

The slice is PowerSync's **sync config**, written as **Sync Streams** (`config.edition: 3`, in
[the PowerSync chart's values](../../infra/helm/beekeepingit/charts/powersync/values.yaml)): one
stream, `organization_data`, whose queries all filter on the `organization_id` claim of the sync
token (`auth.parameter('organization_id')`). So a device only ever receives its organization's
rows (the on-device projection of the tenancy model, [data-model.md](data-model.md) §5,
[ADR-0002](../adr/0002-multi-tenancy.md)). `infra/ci/sync-config/sync-config.test.mjs` checks this
with PowerSync's own evaluator. Until #1056 the same slice was written as Sync Rules
(`bucket_definitions`), which PowerSync's next major version removes. Older text and code comments
say Sync Rules; they mean this config.

PowerSync parameterizes the slice off **JWT claims**, but [auth.md](auth.md) §3.4 **deliberately
keeps `organization_id` / role out of the long-lived OIDC access token** (membership is
mutable domain data; a cached token would go stale). We reconcile this cleanly:

> **A separate, short-lived PowerSync _sync token_** is minted server-side by the connector's
> auth endpoint (`GET /v1/sync/token`), which resolves the caller's **active org from the
> database** (the same membership lookup as every request, [auth.md](auth.md) §5) and stamps it
> into a **short-TTL** token (minutes, auto-refreshed by the SDK).

Because the sync token is **short-lived**, it can't go stale — which is exactly the reasoning
[auth.md](auth.md) uses to justify keeping org out of the _long-lived_ token. The two invariants
coexist: **long-lived access token stays org-free; org is resolved from the DB and carried only
in the ephemeral sync token.** A member removed from an org stops getting a fresh sync token
within one TTL.

The sync service resolves without a cache, so a moved member's next token names the new
organization. The client uses a token only when its `organization_id` claim is the organization
the local store was opened for, so one organization's records never fill another's store
(#1124).

### 3.5 Local-data lifecycle — purge on logout, membership loss & subject change (#125, #664)

§3.4 above covers _stopping_ replication when access ends. It does not cover the data **already
on the device** — a full replica of the active org's slice sits in local SQLite (OPFS/IndexedDB on
web) until something explicitly clears it. This is the offline mirror of the tenancy guarantee
(FR-TEN-1, FR-TEN-2, NFR-SEC-1): local cached data must not outlive the right to see it, on a
shared, lost, or re-assigned field device.

**Mechanism.** All the paths below go through the same seam:
[`LocalStoreEngine.clear()`](../../client/lib/core/sync/local_store.dart) (#55), implemented by
`PowerSyncLocalStore.clear()` → `PowerSyncDatabase.disconnectAndClear()` — wipes every
locally-replicated row **and** the upload queue in one call. No caller reaches into
PowerSync types directly.

- **Logout** — `AuthController.logout()` (`client/lib/core/auth/auth_controller.dart`) calls
  `clear()` **before** clearing the cached OIDC session tokens (§6 below), so a second user
  logging in on the same shared browser/device never sees the previous session's replicated rows
  before the next sync reconciles. The wipe is best-effort (a failure never blocks the user from
  finishing logout) and needs no network — pure on-device SQLite teardown — so it also runs while
  fully offline.
- **Membership revocation** — `client/lib/core/sync/local_data_purge.dart`'s
  `membershipLossPurgeProvider`, watched from app boot (`app.dart`). `GET /v1/organizations/me`
  returns **404 for both** "never onboarded" and "was a member, removed" (by design, so a
  brand-new signup reaches onboarding — services/organizations/api), so the client can't tell
  these apart from the status code alone. It tracks its own marker instead: the last-resolved org
  id is written to session storage, and to a durable marker (below), whenever `organizationProvider`
  resolves an org; a **subsequent** resolution with no org while either is still set means the
  caller had access and now doesn't, and triggers the same `clear()`. A first-time "no org yet"
  (no prior marker) never purges. **Only a fresh, successful answer counts** (#990): not an error,
  not the offline cache, and "no org" only as the service's own `404` `resource.not_found`. Firing from `organizationProvider`
  itself means this runs both **at next app start** (the router's onboarding gate reads that
  provider immediately on every authenticated load) and **at next connectivity** (any later
  re-fetch), matching the AC.
- **Organization change (#990, #1014)** — a durable marker says which organization the store was
  filled for (`bk.local_store_org`, `localStorage`). When the cached organization, which is only
  written from a server answer, differs from it, the store is wiped **when it is opened**, after
  the subject check below and before anything can read it (`ensureLocalStoreIsOfOrganization`). A
  resolution for another organization while the app runs reopens the store, so repositories wait
  for the wiped one. It needs no network, so a cached start finishes a wipe left pending but never
  detects a move by itself; moving back before the wipe cancels it. A wipe that fails or takes too
  long keeps the person out and is tried again, and the marker moves only after it finished. The
  retries are limited: after the last one the person stays out until a reload. A tab left open for
  the old organization, whose uploads the browser's shared sync worker may be running, asks again
  and reopens its store once.
  Uploads check the same two ids before sending and before writing the answer, which stops other
  tabs and uploads already out.
- **A move the device has not heard of (#1124)** — each upload names the store's organization in
  `X-Expected-Organization` (§6.2). On a `409` `organization.mismatch`, or a sync token for another
  organization, the app asks for its organization again (`OrganizationController.confirm()`, at
  most once a minute; offline the current one stays). The answer then leads to the wipe above,
  which discards the old organization's unsent work (D-38). A `403` does not ask: it could wipe the
  work of a person removed by mistake. The app also asks when it comes back to the front, so a leave
  or a switch on another device is found without an upload (#506). Not covered: a move in the milliseconds between the check
  and the write, app versions that do not send the header, a store with no organization marker yet
  (a cached start on a device from before #990), and direct calls inside the cluster.
- **Subject change on a shared device (D-38, #664)** —
  `client/lib/core/sync/local_store_owner.dart`'s `ensureLocalStoreBelongsTo`, called by
  `powerSyncProvider` the moment the database is opened and **before** the connector/gate wiring,
  so no repository can read a row in between. The two triggers above never fire when a user simply
  **closes the browser without logging out**, and the on-disk filename is a constant
  (`beekeepingit.db`) — so the next person to sign in inherits a fully populated store. This is
  where the client's org filter stops helping: repositories read with
  `WHERE organization_id = ? OR organization_id IS NULL`, and the `IS NULL` half (a row created
  offline, not yet stamped by write-back) matches for **any** org, so the previous user's unsynced
  rows are visible to the next user in any organization. The check compares the signed-in OIDC
  `sub` against a marker persisted alongside the store (`bk.local_store_subject`, durable
  `localStorage` — the store it guards is durable too) and clears on a mismatch, forgetting the
  organization marker too. It clears **both
  storage layers**: the PowerSync database and the per-user `localStorage` keys
  (`kPerUserPrefsKeys` — the same list logout uses). The second half matters because
  `bk.profile`/`bk.organization` are read as last-known-good whenever a post-login fetch fails or
  the device is offline (#390), so a store-only purge would still hand the next user the previous
  user's identity and org id. Each of those two caches records the subject it was fetched for
  (#1124): it is never served to anybody else, so a sign-in whose first requests fail shows nothing
  of the person before, and what was already fetched for the person signing in survives the purge.
  A late answer changes a cache only while the stored session is still of who asked, and a cache of
  somebody else than the store's subject says nothing about which organization the store is for.
  The **same**
  subject returning (token expiry, browser restart) never purges, which is what keeps unsynced
  offline work alive for the person who wrote it (FR-OF-1). Unproven ownership — no marker, a
  corrupt one, or a signed-in session whose `sub` cannot be read — **fails closed** and purges; a
  boot that resolves **signed out** is the one deliberate exception and defers instead, because
  nobody is being shown anything yet and purging there would destroy the returning user's own field
  work every time their refresh token lapsed. The `sub` is read out of the id token **without
  verifying its signature**, which is correct here: it is not an authorization boundary (the server
  re-verifies every token, and the sync token is minted server-side and org-scoped, §3.4) but a
  question of whose rows are on this disk — a forged value can only cause a purge of the forger's
  own device.

**Pending writes at purge time: discarded** on all these paths.
`disconnectAndClear` drops the upload queue along with the replicated rows. This is a deliberate
trade-off, not an oversight:

- **Logout** is a _user-initiated_ action — the field-first UX (D-10) favors a fast,
  always-available logout over a screen that can get stuck offline waiting to flush before it
  lets the user leave. Logout itself is the confirmation; there is no separate prompt in v1.
- **Membership-loss and organization-change wipes** are not a user action on this device, so there
  is nobody to ask first; when the upload queue or the refused list is not empty, the app says
  afterwards, once: "You no longer belong to {name}. {count} unsent changes on this device were
  removed." (#506, `wipe_notice.dart`). The notice is kept until dismissed and shown only to the
  person whose store it was, since a session can end without a sign-out; nothing is said of changes
  they confirmed discarding when leaving or switching. Keeping stale or inaccessible data around
  instead would violate the very guarantee the purge exists to enforce. Moreover, a removed member's unsynced writes were never
  going to be accepted server-side anyway — the next sync re-checks membership and rejects the
  push regardless (auth.md §6.4, "gains nothing server-side"). The server-side conflict log (§4.2)
  remains the safety net for an LWW loss in general; it does not cover discarded-at-purge writes,
  which is why the discard-not-block choice is documented here explicitly rather than assumed.
- **Subject-change purge** is not a user action either, and the person whose work is discarded is
  not the person at the device — so there is nobody to prompt, and prompting the arriving user
  about the departing user's rows would itself disclose that they exist. D-38 accepts the loss
  explicitly for that reason.

**Interaction with offline login (D-7).** The offline grace window (auth.md §6) is a **local UX
affordance, not server authorization** — a removed member can keep _local_ access to already-open
screens until the grace window lapses or they reconnect, but gains nothing server-side (auth.md
§6.4). The membership-loss purge above is exactly what turns that accepted "offline revocation
latency" risk into a bounded one on the _local-data_ dimension: once the client does get a fresh
`organizations/me` read — at the next app start or reconnect — the stale replica is cleared even
though the cached-token grace window (a separate mechanism) may not have expired yet.

**Multi-org on one device — v1 scope note.** v1 is single-active-org per device. A move to
another organization wipes the store (above); keeping a slice per organization for a user in more than one
(C-1) is deferred to when multi-org lands.

**The store follows the session (#842, #694).** Signed out, the local database is not opened,
so nothing can read it. When the session ends, for example because a renewal is rejected, the
database is closed and **not** cleared: the rows and the upload queue wait for the same person.
It opens again, after the ownership check above, when someone signs in. A renewed token changes
nothing. A store disposed while it is still opening is closed once it is open. The ownership
check is skipped, and the store not handed out, when the session ended meanwhile or the stored
id token names another user: the store on disk may already be theirs.

**Tabs share the upload (#1064).** Where the browser has a shared sync worker, the worker holds the
sync stream and works through one tab's database, and that tab also uploads. Every tab's writes are
announced to the worker (`sqlite_async` 0.14.6 or later in the page and in the worker), so a change
made in any tab is sent at once. `client/e2e/csp/two-tabs.spec.ts` checks it.

**One sync library version at a time (#1067).** The worker file depends on the version of the sync
library (powersync's `libraryVersion`), so tabs with different versions must not share the store.
Each tab that opens it holds a shared Web Lock named after its version, until the page unloads
(`data_version_lock.dart`). A signed-in tab that finds another version's lock does not open the
store: it shows a message over the app, looks again every second, and reloads once that lock is
gone. Its store stays pending, so nothing queued on it, a purge included, runs. A browser without
Web Locks, or an error from them, opens the store as before. Tabs from before #1067 hold no lock
and are not seen.

**A deleted organization (#506).** Its deletion removes the memberships at once, so uploads and
sync tokens are refused as for any removed member. The nightly purge then deletes its rows for good,
not as tombstones; PowerSync sends the removals, and compaction (§3.7) clears the data it kept.
Nobody is a member who could receive or upload against them.

### 3.6 Changing the sync config: what devices see (#1056)

Any change to what PowerSync reads in the config (a query, a column, an option) is a new config.
The move to Sync Streams was one such change. PowerSync goes on serving the old config while it
copies every synced table under the new one, then switches all at once. Every device then downloads
its organization again, once: the whole slice, history included, which matters on a slow or paid
connection. Rows already on a device stay readable meanwhile, and unsent work is not touched.

The move to Sync Streams changes no value on a device: `timestamps_iso8601: false` keeps the
timestamp text, which the client sorts by.

| Device                                                                           | At the change                                                                                                                                                                                          |
| -------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| Online, nothing unsent                                                           | A sync error when the old pod stops, and a new connection a few seconds later, still on the old config. At the switch the stream closes, it connects again and downloads everything in the background. |
| Offline, with unsent work                                                        | Nothing until it is online. It then sends its work to our `sync` service, which the config does not touch, and only after that applies the new data.                                                   |
| Unsent work that cannot be sent (no connection, a 5xx, `401` or `403`)           | Keeps its local data and gets nothing newer until the upload queue empties, as always.                                                                                                                 |
| `409` `organization.mismatch`: the person moved to another organization          | As before: the store is wiped for the new organization and the old one's unsent work is discarded ([§3.5](#35-local-data-lifecycle--purge-on-logout-membership-loss--subject-change-125-664), D-38).   |
| A change the server refused (`400`, `422`, or the app's own check before upload) | Already kept in the needs-fix list on the device (§9), which a config change does not touch. The device takes the new data as usual.                                                                   |
| Older app version                                                                | The same: the stream is subscribed by itself (`auto_subscribe`), so no app release is needed, in either order.                                                                                         |
| In the middle of an upload                                                       | The upload goes to `sync`, not to PowerSync, and a repeated batch is applied once (§6).                                                                                                                |
| Token without an organization                                                    | No bucket at all, so no rows (before #1056: an empty bucket).                                                                                                                                          |
| Rollback of the release                                                          | The old config is a new config again: one more copy and download, and unsent work stays. After PowerSync's next major version, the Sync Rules form cannot come back.                                   |
| A config that PowerSync refuses                                                  | The new pod exits and never counts as available (`minReadySeconds`), so the old pod is kept. It serves only while it does not restart: fix or revert at once.                                          |

Two known PowerSync problems touch this: rows written during the switch can briefly show an older
state ([powersync-service#989](https://github.com/powersync-ja/powersync-service/issues/989)), and
replication can stop without a failing probe
([powersync-service#1003](https://github.com/powersync-ja/powersync-service/issues/1003)). What to
do about both, and the checks after a release, are in
[infra/README.md](../../infra/README.md#changing-what-devices-download-1056).

`client/e2e/tests/slice.spec.ts` ("a sync config change keeps unsent work") changes the config
under two devices with unsent work, on the CI cluster. That covers a config change in general. The
move itself (from the Sync Rules form, with two such devices) and a refused config were each run
once on the CI cluster in #1138
([run](https://github.com/TiagoJVO/beekeepingit/actions/runs/52604593024)).

### 3.7 Bucket storage and compaction (#506)

PowerSync keeps what it sends in its own database, `powersync_storage`: per bucket, a list of
operations. A delete, a tombstone included, adds a `REMOVE`; the earlier `PUT`, with the row's data,
stays. Self-hosted PowerSync never removes it by itself, so a nightly job runs `compact`, which
leaves no row data of a removed row in the buckets. Devices see the same data. What it does not reach
and how to see it fail: [maintenance.md](../operations/maintenance.md#powersync-compaction).

---

## 4. Conflict-resolution policy

**Policy (finalizes the [Q-SYNC](../../requirements/decisions.md) default, validated by
[SP-1](../spikes/sp-1-powersync-vs-electricsql.md)):** **server-authoritative, record-level
last-write-wins (LWW) + a conflict log.**

### 4.1 Record-level LWW

The **owning service** is authoritative. On write-back, for each incoming row it compares the
incoming `updated_at` against the stored `updated_at`:

```text
if stored is null:                      insert            # offline create
elif incoming.updated_at > stored:      apply update      # client is newer → wins
else:                                   keep server value + write a conflict-log row
```

- **Comparator = `updated_at`** (see §4.3). Comparison is **strict**: an incoming row wins only
  if it is **strictly newer**; on an equal timestamp the **server value is kept** (deterministic,
  server-authoritative, no clock-equal thrash) and the loser is logged.
- **Granularity = the whole record.** The winning row replaces the losing row's columns.
- This is [SP-1](../spikes/sp-1-powersync-vs-electricsql.md)'s proven behavior (older offline
  edit lost to a newer server value; conflict logged; client converged).

### 4.2 Conflict log

Every LWW loss writes a row to **`sync_conflict_log`** — owned by the losing write's service,
**co-located in its own schema and written in the same apply transaction as the history row**
(the per-service, in-transaction capture decided in [history.md](history.md) §6, #107):

`{ id, organization_id, entity_type, entity_id, winning_payload, losing_payload, winner (server|client), actor_user_id, occurred_at (device), recorded_at (server) }`

The conflict log is the safety net that makes LWW **non-destructive**: no edit is silently thrown
away — the losing payload is retained, replicated **down read-only** (§3.2), and surfaced to the
user ("your offline change to _Serra Norte_ was superseded by a newer value"; §8). It is **also
our telemetry**: if it grows for a particular entity, that is the signal to add field-level merge
there (§4.4) — we measure before we build.

### 4.3 Clock source (a [Q-SYNC](../../requirements/decisions.md) sub-question, decided here)

- **v1 uses the device wall-clock `updated_at`** as the LWW comparator — set on the device at
  edit time, so it works fully offline and needs no server round-trip. The server **also** stamps
  `recorded_at` (server receive time) on every applied row for audit and ordering (matches
  [data-model.md](data-model.md) §2's device-time-vs-server-time split).
- **Known limitation:** device clock skew can mis-order genuinely concurrent offline edits.
  Accepted for v1 because (a) concurrent same-record _offline_ edits are rare (§1) and (b) the
  conflict log makes any mis-order recoverable, not lost.
- **Documented upgrade path:** replace the comparator with a **hybrid logical clock (HLC)** if
  the conflict log shows skew-driven mis-ordering hurts. HLC is a comparator swap **inside the
  owning service** — no client, slice, or contract change (§6's seam property).
- **A date too far in the future is capped, never refused** (#894). In each of the four apply
  paths, a change dated more than **5 minutes** ahead of the server is dated **server time + 5
  minutes** before anything uses it (row, delete date, history, conflict log); a to-do's
  `completed_at` gets the same cap and the same instant. The clock is read per change, so two
  edits to one record in one batch keep their order. A re-sent push gets a later capped date, so
  a capped change that changes nothing writes nothing; a to-do already done keeps its stored
  `completed_at` when the new one had to be capped. A change that is newer but changes nothing
  (the same push sent after real time passed the phone's date) updates the row's date and writes
  no history. Phones need no update. Three things are left over: a person's own newer edit can
  lose for up to 5 minutes after their clock corrects itself; "a re-send adds no history" holds
  for one change per record; and a "complete" sent again after real time passed the phone's date
  writes one more history row, because its `completed_at` is no longer capped and differs.

### 4.4 Field-level merge — deferred, noted where it would help

Record-level LWW is **lossy when two users edit _different_ fields** of the same record offline
(e.g. one corrects an apiary's `name`, another updates its `hive_count`): the older push loses
the **whole** record, not just its field. v1 **accepts this** (rare; logged; recoverable) rather
than build per-field merge everywhere.

**Where it would matter first** (candidates for later per-field LWW, driven by the conflict log):
`apiaries` (profile fields vs `hive_count` edited independently) and long-lived `journeys`. Adding
per-field merge is, again, a **change inside the owning service's apply step** — the seam (§6)
keeps it a local change.

### 4.5 Deletes & tombstones

Deletes are **soft-deletes**: setting `deleted_at` ([data-model.md](data-model.md) §2). A tombstone
is just another field-set, so it **participates in LWW like any update** and replicates down; the
client hides tombstoned rows. Physical purge (and tombstone retention) is a history/retention
concern ([history.md](history.md) §7.2, deferred to EPIC-14). This is what makes deletes propagate to every device rather than resurrect
on the next sync.

**A delete's LWW comparator is captured on the device, at delete time** (#276, FR-OF-1). A
queued delete op carries no row payload, so it has no `updated_at` of its own to compare — and
inventing one when the op finally uploads makes it drift later on every retry and every app
restart, so a delete that sat offline for a day could beat a genuinely newer concurrent edit
under §4.1's strict comparison. The client therefore stamps the device time **once**, in the
same statement that deletes the row, and persists it with the queued op: the synced tables the
client deletes from enable PowerSync's `trackMetadata`, deletes go out as
`UPDATE <table> SET _deleted = TRUE, _metadata = <device time>` (the only form the PowerSync
core turns into a delete op that carries metadata), and the connector reads it back off
`CrudEntry.metadata` as the op's `updated_at`. Client-side files:
`client/lib/core/sync/lww_delete.dart`, `powersync_schema.dart`, `powersync_connector.dart`.

---

## 5. The sync-publication contract (what every owning service must honor)

This is the **engine-agnostic contract** that isolates PowerSync behind a boundary (NFR-ARC-2). A
service is "syncable" iff it honors **both** halves.

### 5.1 Down — make a table replicable (publish)

Every syncable owned table MUST:

1. carry **`organization_id`** on every row (tenancy + org-scoped stream key, §3.1);
2. use a **client-generatable `UUID` (v7) PK** — offline create with no server round-trip; also
   the natural **idempotency anchor** for upload ([api-contracts.md](api-contracts.md) §4);
3. carry **`created_at`, `updated_at`** (`timestamptz`) — `updated_at` is the LWW comparator (§4);
4. use **soft-delete `deleted_at`** as the tombstone (§4.5);
5. be included in the Postgres **`powersync` publication** and selected by a query of the
   **sync config**, filtered by organization (§3.4);
6. keep its **row shape additive-only** — no rename/retype/removal within a major version
   ([api-contracts.md](api-contracts.md) §8), so a slow-updating field client never desyncs.

These are exactly the [data-model.md](data-model.md) §2 conventions — the model was built for this.

### 5.2 Up — accept write-back (apply)

Each owning service exposes an **internal sync-apply endpoint** that accepts a batch of CRUD ops
**for its own tables only** and, in **one local transaction**:

- **validates** each op against the **same rules as its online write path** (no privileged sync
  bypass) — returning field-level detail on failure ([api-contracts.md](api-contracts.md) §7,
  RFC 9457);
- **authorizes + org-scopes** via the caller's resolved org (rule 4, [auth.md](auth.md));
- applies **record-level LWW + conflict log** (§4);
- **records history** (create/update/delete → `audit_log`, with device `occurred_at` + server
  `recorded_at`, FR-HIS, mechanism #107);
- is **idempotent** on `(PK, op)` via `Idempotency-Key` — a re-sent create/update is a no-op that
  returns the original result (essential for the forward-retry in §6);
- **captures prior state** so the apply is **reversible** — not used in v1, but it is the hook
  that keeps compensation (§6, §10) a later change rather than a rewrite;
- returns a **per-op result**: `applied` · `superseded` (lost LWW) · `rejected` (+ reason `code`).

**Edits of a record the server does not have (#990).** A restore, or a delete elsewhere, can
leave a device editing a record that is not there. `validate` refuses it with a `422`:

| Op                                                      | Field                                 | Code        |
| ------------------------------------------------------- | ------------------------------------- | ----------- |
| `patch` of a record with no row in the organization     | `id`                                  | `not_found` |
| `patch` of a deleted record                             | `id`                                  | `deleted`   |
| counter `put`/`patch` or plan item `put`, parent absent | `data.apiary_id` or `data.journey_id` | `not_found` |
| the same, parent deleted                                | the same                              | `deleted`   |
| `put` of an id another organization uses (#1014)        | `id`                                  | `not_found` |

- Another organization's row, deleted or not, answers exactly as an unknown id.
- A `patch` after a `put` of the same record in the batch passes, as does one on a deleted record
  that a later op of the batch deletes (a person's own edit and delete, sent again).
- A delete of a missing or deleted row stays accepted, and so does a `put`, except of an id
  another organization uses: that one answers as an unknown id whether the other row is live or
  deleted, and says nothing of it. (An id nobody uses is created, so a refusal does say the id is
  taken.) The lookup takes no lock; two `put`s racing for one id make the loser fail once on the
  primary key, and its retry is refused or applies.
- `apply` checks the same again inside its transaction, with the rows locked, and also the
  references held by another service. A delete, or a reference that goes away, between `validate`
  and `apply` fails the apply instead of reporting `applied`; the retry is refused by `validate`.

**The `ai` service is not exempt from ownership** — it never has a sync-apply endpoint for
another schema. A confirmed AI action executes through the _owning_ service's normal API and then
syncs like any edit (D-11, rule 5).

---

## 6. Cross-service write-back atomicity (the open part of D-12)

[D-12](../../requirements/decisions.md#d-12--offline-sync-write-back-atomic-validation-parity-notify-and-fix)
requires a client→server push to be **atomic** (reject one change → the whole push rolls back),
but **ownership rule 1 forbids a single DB transaction across schemas**. A push that spans
services therefore cannot be one transaction. Here is how we get the _effect_ of atomicity
without one — and, crucially, **without foreclosing any stronger option later**.

### 6.1 The invariant that preserves the future: a single server-side seam

> **The client always POSTs the whole client transaction to ONE server-side write-back endpoint.**
> Everything about _how_ it is applied lives **behind** that endpoint.

This seam is the most important decision in this section, because it is the expensive-to-change
one. With it, the apply mechanism — per-service-only, validate-first, compensation, even 2PC or a
durable workflow engine later — is swappable **with zero client change** across PWA/Android/iOS.
The **rejected** alternative of **client-side fan-out** (the device routing each op to its owning
service) is the _only_ option that would bake routing + partial-failure handling into three client
platforms and thus **soft-block** the future; we avoid it for that reason (full weighing in
[ADR-0006](../adr/0006-sync-conflict-resolution.md)).

```text
  client (uploadData)
      │  one POST: the whole client transaction (a batch of CRUD ops)
      ▼
  write-back coordinator  ── owns no domain data; groups ops by owning service ──┐
      │  1. VALIDATE-ALL  (every involved service dry-checks its ops)            │
      │        └─ any reject → abort push, nothing written  ────────────────────┤→ notify-and-fix (§8)
      │  2. APPLY         (each service applies its batch in its OWN local tx)   │
      │        └─ transient failure after validation → idempotent FORWARD-RETRY ─┘
      ▼
  owning services' sync-apply endpoints (§5.2)   →   Postgres (per-schema)
```

### 6.2 The v1 mechanism: validate-first + idempotent forward-retry ("A-lite")

1. **Validate-all first.** The coordinator asks **every** involved service to validate its ops
   **before any service writes**. Nearly all rejections (validation, authz, business rules)
   happen here — **before any durable write**, so there is nothing to roll back. This is the
   common rejection path, and it dovetails with **client-side parity** (§9), which catches most
   of it before the push even leaves the device.
2. **Apply.** If all validated, each service applies its batch in **its own local transaction**
   (record-level LWW + conflict log + history, §5.2).
3. **Forward-retry, not rollback.** The _only_ way an apply fails **after** passing validation is
   a **transient/infra fault** (a service momentarily down, a lost connection). Because ops are
   **idempotent on the client UUID PK**, PowerSync's normal retry of the whole batch simply
   **rolls forward to completion**: already-applied services no-op, the previously-failed one now
   applies. No partial _incorrect_ state is ever committed, and no compensation code is needed.

**Uploads made for another organization (#1124).** The optional request header
`X-Expected-Organization` on `POST /v1/sync/batch` names the organization the changes were made
for. It is only compared, never the tenant's source (ADR-0002). The shared org resolver answers
`409` `organization.mismatch` when it differs from the caller's organization, after resolving once
more if the answer was cached, so a service that still remembers the old organization does not
refuse, or accept, on stale data. The sync service resolves without a cache. The coordinator sends
the organization it resolved, not the received text, to each validate and apply call, and relays
an owner's `409` only with that code. Ownership lookups between services send the caller's resolved
organization the same way; a `409` there counts as unavailable.

Because the sync service caches nothing, **every** upload and sync token request needs `identity`
and `organizations` to be up, with or without the header: a failure is a `500` and the change stays
queued. Without the header the organization is not compared.

**Refusals of a push for several services (#1014).** The coordinator numbers each service's part
from zero, so it renames the `ops[i]` of a `422` to the index in the client's batch. No client
builds such a transaction today (D-12). The connector still handles one: after a refusal it keeps
only the ops the refusal names and sends the rest again, until the server takes them or none are
left, so a later refusal never holds back, or overwrites, what another service accepts. What hangs
from a refused record is refused in the next round. The refusals are written last: a failure on the
way keeps the whole transaction queued. A push for one service is kept whole, as before.

### 6.3 Why this honors D-12 — and what is deferred

- **Single-service push** (the overwhelming majority, §1): trivially atomic — one service, one
  local transaction, all-or-nothing.
- **Multi-service push** (rare, offline-only): **validate-first** guarantees a _validation_
  rejection touches **nothing**; a _post-validation_ failure is transient and **heals on
  idempotent forward-retry**. Either way there is no partial _wrong_ apply — which is D-12's real
  intent.
- **Deferred (specified, not built): compensation / true rollback.** The one case A-lite does not
  undo is "an op passes validation but then _permanently_ rejects at apply" — which good design
  avoids (validation is the gate). We therefore **do not build compensating actions in v1**; §5.2
  captures prior state so a **compensation step or a bounded saga can be added later without a
  client or contract change** (§10). The [ADR](../adr/0006-sync-conflict-resolution.md) records
  client-fan-out, 2PC/prepared-transactions, choreographed (event) saga, and a durable
  workflow-engine saga as **alternatives rejected for v1**, each reachable _behind the seam_ if
  telemetry ever justifies it.

### 6.4 Where the coordinator lives

A thin, **stateless** component behind the gateway (it may start as a gateway/BFF route and be
extracted later). It **owns no domain data** and holds **no write credentials to any schema** — it
only orchestrates calls to the owning services' sync-apply endpoints (§5.2), preserving ownership
rule 1. One client transaction = one atomic _unit of intent_ = one coordinator invocation.

---

## 7. Offline → online reconciliation flow (incl. history)

```mermaid
sequenceDiagram
    participant U as User (field)
    participant L as Local SQLite + CRUD queue
    participant PS as PowerSync
    participant C as Write-back coordinator
    participant S as Owning service(s)
    participant PG as Postgres
    participant H as History (audit_log)

    Note over U,L: OFFLINE
    U->>L: create/edit/delete (optimistic)
    L-->>U: instant local read reflects change
    Note over L: change persisted in crash-surviving CRUD queue

    Note over U,PG: CONNECTIVITY RESTORED + QUALITY GATE PASSED (§7.1)
    L->>L: client re-validates queued edits (parity, §9)
    L->>C: uploadData → POST one client transaction (batch)
    C->>S: 1) validate-all (dry run)
    alt any op invalid
        S-->>C: reject + field detail (RFC 9457)
        C-->>L: push not completed
        L-->>U: notify-and-fix: show offending op(s) (§8)
    else all valid
        C->>S: 2) apply each service's batch (own local tx)
        S->>PG: LWW apply (or keep server + log conflict)
        S->>H: record create/update/delete (occurred_at=device, recorded_at=server)
        S-->>C: per-op result (applied / superseded / ok)
        C-->>L: success → PowerSync completes the batch
    end

    Note over PS,L: CONVERGENCE (continuous, down path)
    PG-->>PS: logical replication (winners, other devices' writes, conflict-log rows)
    PS-->>L: Sync Streams send the org slice down
    L-->>U: local state converges to authoritative server state
```

**History (FR-HIS-1).** Every applied create/update/delete is recorded in `audit_log` by the
owning service **in the same apply transaction**, with **both** the device `occurred_at` and the
server `recorded_at` ([history.md](history.md) §4, #107) — so the history view stays **correct
across late sync**: a change made offline on Monday and synced Wednesday reads as _occurred Monday,
recorded Wednesday_, not backdated or lost. **LWW losers** are preserved in `sync_conflict_log`
(§4.2) and surfaced as `superseded` events in the entity's history/timeline. Recent history
replicates down (§3.2) so it is viewable offline; deep history is an online query
([history.md](history.md) §6).

### 7.1 When the client pushes — the connection-quality gate (FR-OF-3)

**"Connectivity restored" is necessary but not sufficient to start a sync attempt.** Field
sites often get **short windows of very weak signal**; a push attempted there stalls or fails
mid-transfer, repeatedly dropping the client into the reconnect/retry path. Per **FR-OF-3**,
the client gates sync on **measured link quality**, not the mere presence of a connection:

- **Trigger rule.** The client connects the sync stream / flushes the upload queue only when
  (a) connectivity exists **and** (b) a **quality probe** passes — roughly _"usable 3G or
  better."_
- **Measurement.** The portable primary signal is a **tiny probe request** to the gateway's
  health endpoint (RTT + hard timeout). Where available, the Network Information API
  (`effectiveType` / `downlink`) serves as a cheap _hint_ — but it is Chromium-only, so the
  probe is the decision-maker on every platform.
- **Thresholds are configurable** (probe timeout / RTT ceiling), with defaults tuned in
  EPIC-06 field testing — not hard-coded guesses.
- **Backoff.** Failed probes and failed pushes back off exponentially, so marginal-signal
  windows don't churn the radio and battery.
- **Manual override.** A user-triggered **"sync now"** always attempts once, gate or no gate —
  the beekeeper on the hill may know things the probe doesn't.
- **The gate is an optimization, never a correctness mechanism.** An interrupted push is
  already safe — atomic per push (§6), completed by idempotent forward-retry (§6.2). The gate
  exists to make that failure path **rare**: fewer aborted attempts, fewer
  `syncing → pending` flaps in the UI (§8), less battery burn.
- **Engine placement.** Implemented client-side around the engine's connect/upload lifecycle
  (with PowerSync: gate `connect()`/`disconnect()` and the `uploadData` trigger). It sits
  **outside** the §5 contract, so it survives an engine swap (NFR-ARC-2).

**As built (#55).** `client/lib/core/sync/`:

- `connectivity_probe.dart`'s `HttpConnectivityProbe` is the "tiny probe request." No `/v1/*`
  domain-service `/healthz` is actually reachable through the gateway today — the main Ingress
  routes `/v1/<service>` **without** stripping the prefix, but every service mounts
  `/healthz`/`/readyz` at its own root, so e.g. `/v1/sync/healthz` 404s. Instead the probe hits
  **PowerSync's own liveness endpoint**, `GET <gatewayBaseUrl>/sync-stream/probes/liveness` —
  already gateway-reachable via the existing strip-prefix route
  (`infra/helm/beekeepingit/charts/gateway/templates/powersync-route.yaml`), unauthenticated, and
  cheap (no DB, no business logic). A response within the timeout (default 3s) counts as a pass
  regardless of status code — the signal is reachability, not the probe endpoint's status-code
  contract. No new server endpoint was needed.
- `sync_gate.dart`'s `SyncGate` is the probe → exponential-backoff → probe state machine
  (`SyncGateState`: `probing` / `waitingForSignal` / `passed`; default backoff 2s → 2min,
  ×2/attempt — tuning constants, adjustable without an interface change). It depends only on
  `ConnectivityProbe`, a `Future<void> Function()` connect callback and an optional
  `Stream<void>` of connectivity-return events — never on a PowerSync type — so it sits outside
  the §5 contract as intended.
- **Re-probe on connectivity-return (#240).** A backoff decided under weak signal must not
  outlive the link that earned it: `connectivity_signal.dart`'s `ConnectivitySignal` (the browser
  `online` event on web, a never-emitting stub off it) feeds `SyncGate`, which cancels the
  pending backoff and probes at once. A return that lands _while_ a probe is in flight instead
  drops that probe's verdict to `initialBackoff` — it measured the old link — rather than letting
  it impose the grown delay. Without any of this, a write queued offline could sit unflushed for
  up to the ~2-min max backoff after the device was back online, unless the user tapped "sync
  now". Three deliberate limits keep the fix from undoing the gate:
  - it **shortens one wait, it does not reset the schedule** — a marginal link flapping
    `offline → online` is exactly what the exponential backoff is for, and restarting the
    schedule per event would pin the gate at 2s and cause the churn this section set out to
    avoid; every failed probe still grows the next delay;
  - a mid-probe return still waits `initialBackoff`, so an `online` burst can't spin the probe;
  - `navigator.onLine` stays a **hint that triggers a probe**, never a substitute for one
    ("connectivity restored is necessary but not sufficient", above).

  The signal is inert while the gate isn't running: a stopped gate is either auto-sync-off (the
  user's choice) or `passed`, where the engine owns the connection and `rearm()` is what brings
  the gate back.

- `powersync_service.dart` wires the gate around `PowerSyncDatabase.connect()`: the first
  connect and every reconnect after a `statusStream` connected→disconnected transition go
  through the gate (`SyncGate.rearm()`); `shell/sync_status.dart`'s `syncNowProvider` (#58's
  manual "sync now") calls `SyncGate.requestSync()`, which bypasses the probe/backoff entirely.
- `SyncStatus` (`shell/sync_status.dart`) gained an additive `gateState` field (default
  `passed`, so existing call sites are unaffected) and `isWaitingForSignal`; the header pill and
  account screen show "Waiting for better signal" while the gate backs off (EN/PT).
- **Auto-sync setting (FR-ST-1, #81).** The account/settings screen's Sync section adds a
  device-local "Auto-sync" toggle (`features/settings/sync_settings_repository.dart`, default
  on) that `powersync_service.dart`'s `applySyncPreconditions` honors: disabling it stops the
  gate's probe loop (no further _automatic_ connect/reconnect attempts) without disconnecting an
  already-connected engine or disturbing manual "sync now" (`SyncGate.requestSync`), which works
  regardless of the setting. Device-local rather than the server-synced Profile resource — it gates this
  device's own network use before any network call, and is genuinely per-installation.
- **Membership precondition (#622, FR-ONB-2/D-3).** Ahead of the quality probe,
  `applySyncPreconditions` also requires an **active membership** — `hasOrganizationProvider`,
  i.e. `GET /v1/organizations/me` resolved to an organization — before any connect attempt, and
  `BeekeepingitConnector.fetchCredentials` returns `null` rather than issuing a
  `GET /v1/sync/token` for a caller who has none. The sync token is org-scoped, so that request
  is answered `403` **by design** until the user finishes onboarding; issuing it anyway meant
  PowerSync's `connect()` plus its own retry loop fired ~8 consecutive 403s (a console error
  each) at every user sitting on the create-organization step. The `hasOrganizationProvider`
  listener re-applies the preconditions on the `false → true` edge, so sync starts the moment
  `POST /v1/organizations` returns 201 — no reload.

  This one is a **precondition, not a quality heuristic**: it is not the gate guessing whether a
  sync would go well, it is the client declining to send a request that cannot succeed. The
  server's own membership check on every request remains the authority, and an already-connected
  engine is never torn down — so "the gate is an optimization, never a correctness mechanism"
  (above) still holds exactly as written.

  **The one exception to the manual override** (§7.1's "a user-triggered sync now always
  attempts once, gate or no gate", which stands unchanged for its actual subject — the quality
  probe): `syncNowProvider` declines too when there is no membership, returning before it reads
  the sync session. It has to. Its first step is `db.disconnect()`, and reconnecting afterwards
  needs credentials `fetchCredentials` correctly refuses to mint — so proceeding would leave the
  engine disconnected. The override exists because the beekeeper on the hill may know things the
  probe doesn't; a missing membership is not a guess about the link but a fact about the caller,
  which the server enforces with a `403`. It is also unreachable from the UI: the router keeps a
  caller with no membership inside onboarding, where there is no account screen and so no "Sync
  now" button.

---

## 8. "Synced" status & notify-and-fix UX (FR-OF-2 / D-12)

The engine tracks queue state; the app surfaces it. Both are required by
[FR-OF-2](../../requirements/functional-requirements.md).

**Per-record sync status** shown in the UI:

| State        | Meaning                                                              |
| ------------ | -------------------------------------------------------------------- |
| `pending`    | edited offline, not yet uploaded                                     |
| `syncing`    | in an in-flight push                                                 |
| `synced`     | applied server-side and confirmed                                    |
| `superseded` | lost LWW to a newer value — surfaced from `sync_conflict_log` (§4.2) |
| `rejected`   | the push was rejected; needs the user to fix (below)                 |

**Notify-and-fix on rejection (D-12).** Because a push is atomic (§6), a rejection surfaces the
**whole push** with the **offending op(s)** highlighted, using the server's RFC 9457
`code` + `errors[]` field detail ([api-contracts.md](api-contracts.md) §7). The **pushing user**
is notified, edits the offending record(s) on the client, and the corrected push is re-queued.
The server stays authoritative throughout.

**As built — client-side retention & the needs-fix seam (#256/#260).** A rejection is unlike a
`superseded` LWW loss: the server **never accepted** the write, so — unlike a loser preserved in
`sync_conflict_log` and replicated back down (§4.2) — the **client is the only place the edit
exists**. The connector (`client/lib/core/sync/powersync_connector.dart`'s `handleUploadResponse`)
therefore, on a **validation-class `4xx`** (`422`, or a `400` malformed op — RFC 9457
`code: validation.failed`):

1. **retains** every op of the rejected push in a **local-only** dead-letter table
   `sync_rejected_ops` (`powersync_schema.dart`), keyed by server identity (the apiary id, or an
   `apiary_counter`'s `(apiary_id, counter_type)`), with the RFC 9457 field detail;
2. **surfaces** each via a `rejectedChanges` stream (mirroring `supersededChanges`) the shell turns
   into a non-blocking notice routing to the **needs-fix list**, where the user opens the offending
   record's edit screen, corrects it, and re-saves — which queues a fresh, valid op;
3. **then** `complete()`s the CRUD transaction, so the poison op leaves the queue and it **can't
   wedge** — the earlier walking-skeleton behavior _dropped_ the op here to avoid a wedge, losing
   the edit; retention removes that trade-off.

**Records the server does not have (#990, §5.2).** What the needs-fix entry keeps:

- a re-rejected record **merges** into its entry, and a refused create stays a `put`; its next edit
  goes out as a full `put` built from the entry, because the server never got it. A refused `put`
  replaces the held values, so cleared text does not come back. A later `patch` that succeeds takes
  out only the fields it carried;
- a `put` of an apiary or a journey takes with it the counters or plan items held under it that
  were refused only for their missing parent, or not for themselves at all (#1014);
- a refused create whose local row is gone is still opened by **Fix**: the repositories read the
  held values, and saving creates the record again, in one transaction with a journey's plan. Fix
  is not offered where there is nothing to open: an activity whose apiary is unknown, or a new
  stock declaration that has left the device;
- on `not_found` or `deleted` for the record's own `id`, the entry takes a copy of the **whole
  local row**, if it is still there, and an apiary's counters. The card shows the kept values and
  offers **Create again** and **Dismiss**; nothing is sent without that tap. Create again writes
  the record and counters back locally in one transaction, which queues them as `put`s, offline
  too, with the same id, or a new one if the record was deleted or its id is taken (the old local
  row then goes);
- an entry without the whole record (an older app, or a row already gone) has no Create again, nor
  does a record of another organization;
- Create again brings back the record and an apiary's counters, **not** what else hangs from it:
  activities, todos and journey plans (#1014 keeps this; the card says so). Entries dropped by
  devices running a version from before #990 are not recovered.

Dismiss asks first, except for a refused delete. The entries do not outlive the local store: it is
purged on logout, membership loss, a change of user and a change of organization (§3.5).

A **corrected re-save clears** its dead-letter row automatically (`clear-on-success`), or the user
can **Dismiss** it. The dead-letter is **local-only** so it never syncs and is wiped with the rest
of the local slice by `clear()` on logout / membership loss (§3.5). Every **other** `4xx`
(`401/403/404/429/…`) is treated as transient and **left queued** for idempotent forward-retry
(§6.2), so a recoverable auth/route fault is never discarded.

**What the needs-fix row actually says (#426/#443).** The server's `errors[].message` is
**English-only and can name internal DB columns** ("default_attributes must be a JSON object"),
so it is **never rendered** — it stays in the dead-letter row and the connector's log for
diagnostics. The **machine-readable** half of the same problem body is safe, and is what the UI
reads: `client/lib/features/sync/sync_rejection_messages.dart` maps each `(field, code)` pair
onto **app-owned EN/PT copy** (a localized field label + the rule it broke). The mapping is an
**allow-list**: a field or code the client has no copy for — and any pair whose generic copy
would misdescribe the real constraint — degrades to the generic message, so a service adding a
new validator can never leak by default. That safety-by-default has a cost, and the
stock-declaration fields paid it twice: added **after** the table was written, they degraded
silently to the generic line — no leak, but none of the guidance either, and nothing failed in
between to say so. So the table is no longer trusted to be complete by inspection: it is held
against the **shared validation description** (§9). Every `(field, code)`
[`sync-ops.validation.json`](../../contracts/validation/sync-ops.validation.json) describes must
have EN **and** PT copy, minus a short list of reasoned exemptions that is itself asserted to be
non-vacuous — so a field added to the description without copy fails the client's tests rather
than a beekeeper's rejected write (#600). The guard reaches exactly as far as the description
does: a check a service classes `serverOnly` is still invisible to it and still needs a
deliberate look.

The same truthfulness rule shapes the copy itself: an
activity's per-type attribute keys are internal schema names, so they collapse onto one
"Details" label whose wording is phrased about the **entries inside** the bag, staying true
whether one or several are wrong. The row's record name is held to it too — an activity has no
name, only a wire type enum, which is resolved through `activity_types.dart`'s
`activityTypeLabel` and dropped entirely for a type this client version doesn't know. The problem-level `code` carries no extra signal here
(a retained rejection is always `validation.failed`, since the connector only dead-letters the
`422`/`400` the sync endpoints answer with `problem.ValidationFailed`). The module deliberately
depends on neither the dead-letter read model nor widgets, so the client-side pre-push
revalidation (§9) can render locally-detected failures through the same copy.

Accessibility (WCAG 2.2 AA, gloves-friendly) and EN/PT apply as everywhere. Remaining
polish of the needs-fix screens/interaction design stays **EPIC-06**'s (#7).

---

## 9. Client↔server validation parity (D-12)

Before pushing, the client **re-validates** queued edits against the **same rules the server will
apply**, to catch failures **offline** (better UX, and it is what makes §6's validate-first phase
rarely reject). Parity is a **UX optimization, not a security boundary** — the server is always
authoritative.

**Avoiding rule drift** (the hard part) — the working approach, detailed in EPIC-06:

- express as much validation as possible **declaratively in the OpenAPI schema** (types, ranges,
  required, enums — [api-contracts.md](api-contracts.md)), which is **contract-first and codegen'd
  to both sides**, so shared constraints can't silently diverge;
- keep richer business rules in a **small shared validation description** mirrored by client and
  server, with the server as the single source of truth;
- treat any client/server divergence as a **bug caught by boundary contract tests** (NFR-TST).

**As built (#584, #585).** The middle bullet shipped with #584 and the third with #585; the first
one could not. See [ADR-0025](../adr/0025-sync-validation-parity-description.md) for the full
reasoning.

- **The shared description is a real artifact:**
  [`contracts/validation/sync-ops.validation.json`](../../contracts/validation/) (+ its own
  README) — one declarative definition of the **mechanical** rules the owning services'
  `validate*Op` enforce, for every syncable entity type. **Not** expressed in the OpenAPI schema as this
  section originally proposed: `contracts/README.md` records that Dart client codegen is deferred
  and no tool is decided, so "codegen'd to both sides" has one side today; and nearly every
  `required` here is conditional on the op kind, which JSON Schema expresses badly.
- **The client embeds it verbatim, never re-expresses it.**
  `scripts/gen-sync-validation.sh` wraps the JSON byte-for-byte into
  `client/lib/core/validation/gen/sync_validation_rules.g.dart` (committed, like the generated
  l10n); `sync_validation_rules.dart` parses it and `sync_op_validator.dart` evaluates it. A stale
  copy fails a client test. The parser **throws** on an unknown check kind, and on a known kind
  whose numeric parameters are missing, rather than accepting either — so a malformed artifact
  fails at build time. One field is descriptive-only by design: `entityTypeCheck` records the
  server's own `entity_type` guard, which the client cannot fail because it dispatches _by_
  `entity_type` (`contracts/validation/README.md`).
- **The check itself fails open.** If the description can't be loaded or evaluated at all,
  `validateSyncOps` reports no errors instead of throwing. D-12 makes this pass an optimization and
  the server the authority, so the right degraded mode is "skip the optimization", never "stop
  syncing" — a throw would escape `uploadData`, which PowerSync retries indefinitely, stalling
  every pending write behind a defect in an artifact that isn't a security control.
- **Where it runs.** `powersync_connector.dart`'s `uploadData` validates the ops **after** `_toOp`
  has built them — so what is checked is exactly the bytes that would go on the wire (counter
  identity already enriched, JSON columns already decoded) — and **before** the token fetch and any
  HTTP, so the check itself needs no network.
- **And now at save time too (#597).** The same evaluator runs a **second** time, earlier: when the
  beekeeper presses Save, with the record still open, so a rejection is a field error in the form
  instead of a needs-fix card after the next push. The pre-push pass **stays** — a queued op can
  reach the upload queue by paths no form owns. Both call sites build their op through one shared
  type, `SyncOpDraft` (`client/lib/core/sync/sync_op_draft.dart`), so the envelope cannot differ (an
  edit's _payload_ still can — PowerSync queues a column diff where the form drafts the whole row —
  but only ever in the direction where the save-time pass sees **more**, never less);
  each repository owns a `draftForSave` next to the SQL it mirrors, so the column-to-value mapping
  lives in one file and is pinned to that SQL by a test. The form-facing wrapper
  (`client/lib/features/sync/save_time_validation.dart`) renders nothing itself — it hands back the
  localized line for a column, reusing #443's `(field, code)` → EN/PT mapping unchanged, so the
  sentence in the form and the one on the needs-fix card are the same sentence. Only the columns a
  form declares it **binds** can block a save (that allow-list is itself pinned to the draft's
  columns by a test): the wire envelope (`op`/`id`/`updated_at`) is never
  reported, and a column with no field of its own is left to the pre-push pass and the server — the
  property that keeps a defect here from making a form unsaveable, on top of the fail-open evaluator
  itself. Every text limit counts **characters** (Unicode code points), in the services, the database,
  the description and the app's fields (`client/lib/core/widgets/character_limit.dart`), so the check
  covers what a field cannot: values that did not come from typing, and fields without a cap.
  Covered today: the **apiary**, **todo** and **journey** forms (and the journey quick-create
  sheet). Not yet: the activity form, the stock declaration and the apiary counters — see the
  open-items table below for why.
- **What a failure does.** It lands in the same place a server rejection does (§8): every op of the
  atomic push is retained in the local `sync_rejected_ops` dead-letter, surfaced through
  `rejectedChanges` into the needs-fix list, and the CRUD transaction is `complete()`d so the FIFO
  queue can't wedge behind an op that will never succeed as-is. The problem code is
  `validation.failed.local`, distinct from the server's `validation.failed`, so the UI can say the
  change **wasn't sent** rather than that it was refused (EN/PT), and a predicted rejection stays
  distinguishable from a real one.
- **Deliberately partial, and asymmetric on purpose.** A rule the client fails to mirror costs a
  round-trip; a rule it mirrors _wrongly_ costs the beekeeper a valid edit, with no server to
  overrule it. So a rule is mirrored only if mirroring it cannot cost a valid edit. The
  description's `serverOnly` array names every exclusion with its reason — ownership lookups, the
  per-activity-type attribute schema, the **extensible controlled vocabularies** (D-20: a newer
  value can reach an older client by down-sync and be re-uploaded, and a frozen client copy would
  reject it permanently), and apiaries' "a patch must change at least one field". The `put`/`patch`
  gating (#378) is mirrored exactly: `required` carries the op kinds it applies to.
- **What binds the two sides today.** `services/shared/syncvalidation` (+ `…/paritytest`) lets each
  owning service assert the description against **its own** constants and wire structs in an
  ordinary package test (`services/*/api/sync_validation_parity_test.go`) — caps, bounds, allowed
  op kinds, `put`/`patch` required gating, and that no described field has fallen off the struct.
  Changing a rule in Go without updating the description fails `go test`. The services' validators
  are **not** driven by the description: the server stays the authority and is checked against it.
- **What binds the two INTERPRETATIONS (#585).** The tests above compare declarations to constants;
  they never call a validator, so they cannot see a described rule a service quietly stopped
  applying, a drifted `code`/`message`/`ops[i].data.x` string, or the two evaluators reading one
  declared rule differently. A second shared artifact closes all three:
  [`contracts/validation/sync-ops.corpus.json`](../../contracts/validation/) — concrete wire ops,
  valid and invalid, `put` and `patch`, replayed through **both real evaluators** (each service's
  own `validate*Op` and the client's `validateSyncOps`) and asserted to reach the same verdict with
  the same `(field, code, message)`. One corpus, two consumers, so a hand-maintained second copy
  cannot drift. Each case declares what **both** sides must report and, separately, what **only**
  the server reports (ownership, the vocabularies, the attribute schema, `breakdown`, the
  patch-changes-any rule) with the reason — so the deliberate asymmetries read as decisions rather
  than as undetected divergence. Guarded in turn by coverage tests in
  `services/shared/syncvalidation`: every described rule must have a case, every entity must have a
  case both sides **accept**, and every message must match the description's.
- **CI has to fan the parity suites out explicitly.** Those tests live inside the four services and
  the client, and `build-publish.yml` picks a component up only when a changed path is prefixed by
  that component's own directory — so a change to `contracts/validation/` alone used to land with
  none of them run. `ci.yml`'s `parity` steps run the four service suites and the client's
  validation tests whenever the description, the corpus, `services/shared/syncvalidation/`, any
  service's sync validators or the client's validation layer change.
- **Still open:** the three write paths #597 did not reach — the activity form, the stock
  declaration and the apiary counters (see the open-items table).

---

## 10. Open items, deferred scope & hand-offs

| Item                                                                      | Status                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                     | Where                                                                                                                                                                                       |
| ------------------------------------------------------------------------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Field-level merge                                                         | **Deferred** — record-level LWW + log for v1; add per-field where the conflict log shows it hurts (§4.4)                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                   | owning service apply step; behind the seam (§6)                                                                                                                                             |
| Compensation / true cross-service rollback                                | **Specified, not built** — A-lite (validate-first + forward-retry) covers v1; prior-state capture (§5.2) keeps it a later change                                                                                                                                                                                                                                                                                                                                                                                                                                                                                           | §6.3; EPIC-06                                                                                                                                                                               |
| Clock source → HLC                                                        | **Deferred** — device `updated_at` for v1; HLC is a comparator swap if skew hurts (§4.3)                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                   | owning service                                                                                                                                                                              |
| Notify-and-fix screens                                                    | **First slice built (#256/#260)** — connector retention (dead-letter `sync_rejected_ops`) + `rejectedChanges` seam + needs-fix list/toast (§8 "As built"); screen polish still EPIC-06                                                                                                                                                                                                                                                                                                                                                                                                                                     | `client/lib/core/sync/powersync_connector.dart`, `client/lib/features/sync/` · EPIC-06 (#7)                                                                                                 |
| Connection-quality gate (FR-OF-3)                                         | **Resolved** — built in #55 (§7.1 "As built"); probe/backoff thresholds are the starting defaults, still tunable in field testing; a user-facing "Auto-sync" on/off setting was added in #81, and #240 made a pending backoff yield to connectivity-return (§7.1 "As built")                                                                                                                                                                                                                                                                                                                                               | `client/lib/core/sync/{connectivity_probe,connectivity_signal,sync_gate}.dart` (#55, #240), `client/lib/features/settings/sync_settings_repository.dart` (#81)                              |
| Validation-parity mechanism                                               | **Built (#584)** — shared rule description + verbatim client embed + pre-push check routed into the needs-fix flow (§9 "As built", [ADR-0025](../adr/0025-sync-validation-parity-description.md)); per-service constants bound to it by package tests, interpretations bound by **#585**'s corpus                                                                                                                                                                                                                                                                                                                          | `contracts/validation/`, `client/lib/core/validation/`, `client/lib/core/sync/powersync_connector.dart`, `services/shared/syncvalidation/`, `services/*/api/sync_validation_parity_test.go` |
| Save-time (in-form) validation parity                                     | **First slice built (#597)** — shared `SyncOpDraft` seam + per-repository `draftForSave` + form wiring for **apiary / todo / journey** (and journey quick-create). **Not covered:** the activity form (its own attribute-mirror validator already runs there; the description's remaining activity rules are unreachable from its controls), the **stock declaration** (no form — the payload is derived from the organization's registration number and the current hive counts, so there is no field to put an error against), and the **apiary counters** editor (digits-only + clamped, so no described rule can fail) | `client/lib/core/sync/sync_op_draft.dart`, `client/lib/features/sync/save_time_validation.dart`, the three repositories' `draftForSave`                                                     |
| History capture mechanism                                                 | **Resolved** — per-service, in the apply transaction (§7); no events/outbox/triggers in v1                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                 | [history.md](history.md) / [ADR-0007](../adr/0007-history-audit.md) (#107)                                                                                                                  |
| History retention / immutability / offline behavior                       | **Resolved** — append-only + DB-enforced immutability; retain in v1 (purge → EPIC-14); recent-history offline slice; GDPR via pseudonymity                                                                                                                                                                                                                                                                                                                                                                                                                                                                                 | [history.md](history.md) §7 / [ADR-0007](../adr/0007-history-audit.md) (Q-HIS resolved)                                                                                                     |
| Build the PowerSync subchart + per-service connector + sync/offline tests | Depends-on                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                 | EPIC-06 (#7) / EPIC-00 (#1) / EPIC-13                                                                                                                                                       |
| iOS PWA storage durability (OPFS/IndexedDB eviction)                      | Validate when iOS is in scope (D-10)                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                       | [ADR-0005](../adr/0005-sync-engine-choice.md), SP-1 §5                                                                                                                                      |
| Local-data purge on logout & membership loss                              | **Resolved** — `LocalStoreEngine.clear()` wired into `AuthController.logout()` and a background membership-loss watcher (§3.5)                                                                                                                                                                                                                                                                                                                                                                                                                                                                                             | `client/lib/core/auth/auth_controller.dart`, `client/lib/core/sync/local_data_purge.dart` (#125)                                                                                            |
| Local-data purge on active-org switch (multi-org, C-1)                    | **Deferred** — v1 is single-active-org per device; no switch UI exists yet to trigger it (§3.5)                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                            | future, when multi-org lands                                                                                                                                                                |

---

## 11. Acceptance-criteria traceability (#106)

- [x] Replicated **client slice** defined — org-scoped (user = attribution), via the sync config
      (Sync Streams) + a short-lived sync token — §3
- [x] Conflict-resolution policy documented — server-authoritative **record-level LWW + conflict
      log**; field-level merge noted where needed (deferred) — §4
- [x] **Sync-publication contract** every service must honor (down + up) — §5
- [x] Offline → online **reconciliation flow** incl. history (FR-HIS) — §7
- [x] Cross-service **write-back atomicity** mechanism decided (the open part of D-12) — §6
- [x] Sync design doc + **ADR** in `docs/`; **resolves the Q-SYNC default** — this doc +
      [ADR-0006](../adr/0006-sync-conflict-resolution.md) (Q-SYNC removed from open-questions)

## 12. Links

- Engine: [ADR-0005](../adr/0005-sync-engine-choice.md) · [SP-1 report](../spikes/sp-1-powersync-vs-electricsql.md)
- This decision: [ADR-0006](../adr/0006-sync-conflict-resolution.md)
- Builds on: [service-decomposition.md](service-decomposition.md) (#104) ·
  [data-model.md](data-model.md) (#105) · [api-contracts.md](api-contracts.md) (#108) ·
  [auth.md](auth.md) (#109)
- Intent: [decisions.md](../../requirements/decisions.md) (D-6, D-12) ·
  [functional-requirements.md](../../requirements/functional-requirements.md) (FR-OF-1/2/3, FR-HIS-1)
- Next in EPIC-DESIGN: #107 (history — [history.md](history.md)) → #110 (walking-skeleton design)
