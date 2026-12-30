<!-- Generated: 2026-07-14 | Files scanned: 30 | Token estimate: ~950 -->

# Data Codemap

Postgres (CloudNativePG) + PostGIS. Schema-per-service (no cross-schema FKs;
services own their data). Every owned row carries `organization_id` (tenancy).
Soft-delete via `deleted_at`. Append-only `audit_log` per schema (`FR-HIS`).
Migrations: goose, `services/<svc>/store/migrations/*.sql`, applied by a
deploy-time Job (ADR-0023), never at boot.

## Roles (two per schema, ADR-0024/#545)

```text
<schema>_migrator  owns every relation in <schema> (tables, indexes, sequences,
                   audit_log, goose_db_version); USAGE+CREATE on that schema
                   only; member of nothing. The migrate Job's credential.
<schema>_svc       owns nothing; USAGE only (CREATE revoked); DML on domain
                   tables; INSERT/SELECT on history; nothing on the ledger.
                   The running service's credential.
beekeepingit       database + schema owner. Grants ON SCHEMA. Owns no table,
                   and is not mounted into any pod running application code.
```

No role is a member of any other, either direction — that is the isolation
(negative proof: `services/shared/dbaccess/migrator_isolation_test.go`).

## Schemas & tables

### `identity`

```text
users        (id PK, oidc_sub UNIQUE, name, email, locale, created_at, updated_at)
audit_log    (id PK, organization_id NULL, entity_type, entity_id, change_type,
              actor_user_id, occurred_at, recorded_at, changed_fields[], change JSONB)
```

`organization_id` is NULL here — users are global, not org-owned (history.md §9).

### `organizations`

```text
organizations (id PK, name, address, registration_number, created_by, created_at, updated_at)
                                                 -- registration_number = the ORG DEFAULT
                                                    beekeeper number (FR-AP-9, #296); '' when
                                                    unset, apiaries may override it
memberships   (id PK, organization_id FK→organizations, user_id, role[admin|user],
               status[active|invited|removed], UNIQUE(organization_id,user_id))
invitations   (id PK, organization_id FK→organizations, email, role,
               status[pending|accepted|expired|revoked], invited_by, timestamps,
               delivery_status[pending|sent|failed], delivery_error, delivery_attempts,
               last_delivery_at — the outbound-email axis, #641; delivery_attempt_times, #864)
audit_log     (… entity_type[organization|membership|invitation], change JSONB)
invitations.requires_acceptance — not accepted at sign-in (#506)
pending_purges (organization_id PK, deleted_by, deleted_at) · deleted_delivery_times (id PK, attempted_at)
nightly_runs   (job PK, finished_at)
```

### `apiaries`

```text
apiaries          (id PK, organization_id, name, created_at, updated_at, recorded_at,
                   deleted_at, location geography(Point,4326) NULL, notes NULL≤10k,
                   place_label NULL≤200, registration_number NULL≤50)
                                                 -- hive_count column RETIRED (#256)
                                                 -- registration_number = per-apiary OVERRIDE of
                                                    the org default (FR-AP-9, #296); NULL =
                                                    inherit
apiary_counters   (id PK, organization_id, apiary_id FK→apiaries ON DELETE CASCADE,
                   counter_type, value≥0, UNIQUE(apiary_id,counter_type))   -- 1-N (#256)
stock_declarations(id PK, organization_id, registration_number, declared_on DATE,
                   total_hive_count≥0, breakdown JSONB[array], notes NULL≤2k,
                   created_at, updated_at, recorded_at, deleted_at)
                   -- what the beekeeper declared, on a date (FR-AP-10, #298). Keyed
                      by REGISTRATION NUMBER, not apiary; identity is its own row id
                      (unlike apiary_counters); NOT the live hive counter. A log
                      only — no windows/thresholds are derived from it (D-19).
sync_conflict_log (id PK, org_id, entity_type, entity_id, winning/losing_payload JSONB,
                   winner[server|client], actor_user_id, occurred_at, recorded_at)
audit_log         (… change_type[create|update|delete], changed_fields[], change JSONB)
```

`counter_type` validated in Go (`api/counters.go`), not a DB enum (extensible-enum convention).

### `activities`

```text
activities        (id PK, organization_id, apiary_id NULL-FK(soft), performed_by NULL-FK(soft),
                   journey_id NULL(soft, unused until M4), type, occurred_at DATE,
                   attributes JSONB, created_at, updated_at, recorded_at, deleted_at)
sync_conflict_log  (… same shape as apiaries.sync_conflict_log)
audit_log          (… same shape as apiaries.audit_log)
```

`type` + per-type `attributes` keys validated in Go (`api/types.go`'s type registry), not a
DB enum/CHECK (extensible-enum convention). #38 shipped the schema + validation only; #39
added create, #40/#41 added edit/delete (delete via `deleted_at` tombstone, same convention
as `apiaries.apiaries`) — both REST (`api/write.go`) and sync-apply (`api/sync.go`, LWW on
`updated_at`).

### `journeys`

```text
journeys           (id PK, organization_id, name, main_activity_type, status[open|closed],
                    created_at, updated_at, recorded_at, deleted_at)
journey_plan_items (id PK, organization_id, journey_id FK→journeys ON DELETE CASCADE,
                    apiary_id NULL-FK(soft), created_at, deleted_at,
                    UNIQUE(journey_id,apiary_id) WHERE deleted_at IS NULL)
sync_conflict_log  (… same shape as apiaries.sync_conflict_log; `journey` entity only —
                    `journey_plan_item` ops are pure set-membership, nothing to LWW-compare)
audit_log          (… same shape as apiaries.audit_log; a plan add/remove is folded into a
                    `journey`-entity "update" row, changed_fields=["apiary_ids"])
```

`main_activity_type` + `status` validated in Go (`api/types.go`), not a DB enum/CHECK —
`main_activity_type`'s known set is a HAND-KEPT MIRROR of `activities/api/types.go`'s own
registry (no cross-module import — services depend on each other's data by ID, never code).
#45 shipped the full CRUD surface (create/edit/close/delete) in one story. Journey↔activity
attribution is `activities.journey_id` (D-21), NOT a table in this schema.

### `todos`

```text
todos             (id PK, organization_id, title, description NULL, due_date DATE NULL,
                   priority[low|medium|high], status[open|done] DEFAULT 'open',
                   completed_at NULL, assignee_id NULL-FK(soft, org member),
                   apiary_id NULL-FK(soft, apiary), created_at, updated_at,
                   recorded_at, deleted_at)
sync_conflict_log  (… same shape as apiaries.sync_conflict_log)
audit_log          (… same shape as apiaries.audit_log)
```

`priority`/`status` validated in Go (`api/types.go`, D-20), not a DB enum/CHECK
(extensible-enum convention). No JSONB attributes bag — every FR-TD-1 field is a plain typed
column, unlike `activities.activities`. `assignee_id` (D-23, optional) is a cross-service soft
reference verified against `organizations.memberships` via `api/members_client.go` (an HTTP
call — todos has no DB access to the organizations schema). `apiary_id` (#51, optional,
FR-TD-1: "may be associated with a specific apiary, or left as a general, org-level todo") is
likewise a cross-service soft reference, verified against `apiaries` via
`api/apiaries_client.go` (`GET /v1/apiaries/{id}`, mirroring activities' own apiary_id guard);
apiary deletion is NOT actively reconciled here (no clear-on-delete mechanism, mirroring
activities' own precedent) — a stale `apiary_id` is tolerated at client read time. #50 shipped
the full model + lifecycle in one story: create/edit (REST full resubmit) + complete/reopen
(narrow status/completed_at update) + delete (`deleted_at` tombstone) — both REST
(`api/write.go`) and sync-apply (`api/sync.go`, LWW on `updated_at`; complete/reopen apply as
an ordinary patch, no bespoke wire op). List/filter (#53) is out of scope.

## Relationships

```text
identity.users ──(oidc_sub ← JWT sub; user_id ref, no FK)──► organizations.memberships
organizations.organizations ─1─N─► memberships, invitations
apiaries.apiaries ─1─N─► apiary_counters (hive count lives here, not on apiaries)
apiaries.stock_declarations — org-scoped, keyed by registration_number (a VALUE,
                              not an FK: what the declaration was filed under)
apiaries.apiaries ─1─N─► audit_log / sync_conflict_log  (by entity_id, same schema)
```

Cross-service links are by id only (id resolved via internal APIs, e.g. org-resolver),
never SQL FKs — each schema is independently owned.

## Client-side (on-device SQLite, PowerSync — powersync_schema.dart)

```text
apiaries          (id, organization_id, name, notes, place_label, registration_number,
                   location_lon REAL, location_lat REAL, created_at, updated_at)
apiary_counters   (id, organization_id, apiary_id, counter_type, value, timestamps)
stock_declarations(id, registration_number, declared_on, total_hive_count,
                   breakdown TEXT(JSON-encoded array), notes, created_at, updated_at)
sync_rejected_ops (LOCAL-ONLY dead-letter: dedup_key, fix_apiary_id, op, payload,
                   error_code, error_detail, rejected_at)               -- D-12
activities        (id, organization_id, apiary_id, performed_by, journey_id, type,
                   occurred_at, attributes TEXT(JSON-encoded), created_at, updated_at)
journeys          (id, organization_id, name, main_activity_type, status, created_at,
                   updated_at)
journey_plan_items(id, organization_id, journey_id, apiary_id, created_at)
                   -- #45: two local tables, two sync entity types (`journey`/
                   -- `journey_plan_item`), mirroring apiaries/apiary_counters' own split
todos             (id, organization_id, title, description, due_date, priority, status,
                   completed_at, assignee_id, apiary_id, created_at, updated_at)
                   -- #50: plain typed columns, no JSON-encoded attributes column needed;
                   -- #51: apiary_id added (optional apiary association, FR-TD-1)
audit_log         (id, organization_id, entity_type, entity_id, change_type, actor_user_id,
                   occurred_at, recorded_at, changed_fields TEXT(JSON), change TEXT(JSON))
sync_conflict_log (id, organization_id, entity_type, entity_id, winning_payload TEXT(JSON),
                   losing_payload TEXT(JSON), winner, actor_user_id, occurred_at, recorded_at)
                   -- #60, FR-HIS-1: READ-ONLY on the device (server-authored history —
                   -- no CRUD ops, no entityTypeForTable mapping). POLYMORPHIC: both
                   -- apiaries.* and activities.* stream into these same two tables,
                   -- keyed by (entity_type, entity_id) — history.md §3. The client
                   -- UNIONs them per entity, mirroring the server's ListEntityTimeline.
```

Projection: server `location geography` → client `location_lon/lat` via `ST_X`/`ST_Y`
in PowerSync Sync Streams (`infra/helm/.../powersync/values.yaml`). Tombstones excluded
down-sync (no local `deleted_at`).

`apiaries`, `stock_declarations`, `activities`, `journeys`, `journey_plan_items`, `todos` also
carry PowerSync's hidden `_metadata`/`_deleted` columns (`trackMetadata: true`) — never domain
data: they exist only so a delete can persist its device-time LWW comparator with the queued op
(#276, sync.md §4.5). Every syncable table with a delete path belongs on that list. Not on
`apiary_counters` (never deleted locally) or the read-only/local-only tables.

## Migration history

```text
identity:       00001 create_users · 00002 rename keycloak_sub→oidc_sub · 00003 audit_log
organizations:  00001 create_organizations · 00002 create_invitations · 00003 audit_log
                … · 00006 BASELINE · 00007 add_organization_registration_number
                00008 add_invitation_delivery_and_org_locale · 00009 delivery_attempt_times
                00010 add_organization_deletion
apiaries:       00001 create_apiaries · 00002 audit_log · 00003 add_location(PostGIS)
                00004 add_notes · 00005 create_apiary_counters · 00006 add_place_label
                00007 org-scoped counter unique · 00008 BASELINE (squash of 00001-00008)
                00009 add_apiary_registration_number · 00010 create_stock_declarations
activities:     00001 create_activities(+sync_conflict_log) · 00002 audit_log
journeys:       00001 create_journeys(+journey_plan_items,+sync_conflict_log) · 00002 audit_log
todos:          00001 create_todos(+sync_conflict_log) · 00002 audit_log · 00003 add_apiary_id
shared/dbaccess:00001 create_example_items (template reference only)
```

## Conventions

- **sqlc**: `store/sqlc/queries/*.sql` → `store/sqlc/gen/*.sql.go`; `schema.sql` is a
  codegen-only virtual mirror of the cumulative migrations (kept in sync by hand).
- **History**: writes append an `audit_log` row (delta via `shared/history`); immutability holds
  because the runtime role `<schema>_svc` never owns a table — that schema's `<schema>_migrator`
  does — so granting it `INSERT`/`SELECT` and withholding `UPDATE`/`DELETE` is durable and it
  cannot self-`GRANT` back in (`infra/helm/.../postgres/templates/table-grants-job.yaml`,
  ADR-0023/#541, ADR-0024/#545). The guarantee binds the service's **runtime role**, not its
  deploy artifact — the migration SQL ships in the service's own image (history.md §7.1).

See [backend.md](backend.md) for the query layer, [architecture.md](architecture.md) for sync.
