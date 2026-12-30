<!-- Generated: 2026-07-18 | Files scanned: 149 | Token estimate: ~1050 -->

# Backend Codemap

Go microservices (`go.work`), one module each, chi router, sqlc + pgx + goose.
All bootstrap from `services/servicetemplate`; `services/shared` is a library.
Router: `github.com/go-chi/chi/v5`. Errors: RFC 9457 problem+json.

## Middleware chain

```text
servicetemplate.New:  otelhttp → Recover → RequestID → RequestLogger
   + GET /healthz, GET /readyz            (unauthenticated)
Domain routes mounted behind:  authnMW(JWT) → orgMW(org-resolver) → roleMW(RequireRole)
   authn.NewMiddleware  services/servicetemplate/authn/authn.go   (verify OIDC JWT)
   authn.NewOrgResolver services/servicetemplate/authn/resolver.go(sub→user, →membership)
   authn.RequireRole    services/servicetemplate/authn/authz.go   (role gate)
```

## Routes → handler (file)

### identity (main.go; authnMW)

```text
GET   /v1/profile              → getProfile      api/profile.go
PATCH /v1/profile              → updateProfile   api/profile.go
GET   /internal/users/by-sub/{sub} → getUserBySub   api/users.go
GET   /internal/users/names        → getUsersByNames api/users.go (batch user_id→name, #44)
GET   /internal/users/by-id/{id}/email → getUserEmailByID api/users.go (#970)
```

### organizations (main.go; authnMW; resolver→identity)

```text
POST   /v1/organizations                         → createOrganization  api/organizations.go (email_verified-gated; #362)
GET    /v1/organizations/me                       → getMyOrganization   api/organizations.go
GET    /v1/organizations/{orgId}                  → getOrganization     api/organizations.go
PATCH  /v1/organizations/{orgId}                  → updateOrganization  api/organizations.go (admin; If-Match ETag; #289)
GET    /v1/organizations/{orgId}/members          → listMembers         api/invitations.go (admin)
GET    /v1/organizations/{orgId}/members/names    → listMemberNames     api/invitations.go (any member or platform operator, #44/#922)
GET    /v1/organizations/{orgId}/invitations      → listInvitations     api/invitations.go
POST   /v1/organizations/{orgId}/invitations      → createInvitation    api/invitations.go (admin or platform operator, #1115)
POST   /v1/organizations/{orgId}/invitations/{id}/resend → resendInvitation api/invitations.go (admin, #641)
DELETE /v1/organizations/{orgId}/invitations/{id} → revokeInvitation    api/invitations.go (admin)
GET    /v1/organizations/{orgId}/leave-check      → leaveCheck          api/leave.go (#506)
POST   /v1/organizations/{orgId}/leave            → leave/delete        api/leave.go (#506)
GET    /v1/organizations/me/invitations           → listMyInvitations   api/my_invitations.go (#506)
POST   /v1/organizations/me/invitations/{id}/accept → accept/switch     api/my_invitations.go (#506)
GET    /v1/organizations/purge-status             → PurgeStatus         api/purge_status.go (public, #506)
CLI    purge list | purge | nightly-done          → purge.go (nightly job; other services: purge)
GET    /internal/memberships/active               → getActiveMembership api/memberships.go
```

### apiaries (main.go; authnMW→orgMW→RequireRole(admin,user))

```text
GET    /v1/apiaries                    → listApiaries       api/apiaries.go
GET    /v1/apiaries/export             → exportApiaries     api/export.go (#69; with stock declarations)
GET    /v1/apiaries/{id}               → getApiary          api/apiaries.go
GET    /v1/apiaries/{id}/distance      → getApiaryDistance  api/apiaries.go (geo.go, PostGIS)
POST   /v1/apiaries                    → createApiary       api/write.go
PATCH  /v1/apiaries/{id}               → updateApiary       api/write.go (If-Match ETag)
DELETE /v1/apiaries/{id}               → deleteApiary       api/write.go (soft-delete)
POST   /internal/sync/validate         → validateBatch      api/sync.go
POST   /internal/sync/apply            → applyBatch         api/sync.go
         entity_type=apiary             → applyOp            api/sync.go
         entity_type=apiary_counter     → applyCounterOp     api/sync.go (counters.go)
         entity_type=stock_declaration  → applyDeclarationOp api/declarations.go (#298)
```

REST writes serve online-only/direct callers (Admin App, scripts); the PWA uses sync.

`stock_declarations` (FR-AP-10, #298) has NO REST surface — sync only, like
`apiary_counters`. The client's stock-declarations screen is its only consumer
(the app never files anything with any authority).

### activities (main.go; authnMW→orgMW→RequireRole(admin,user))

```text
POST   /internal/activities/validate → validateHandler  api/validate.go (stateless, #38)
GET    /v1/activities/export         → exportActivities api/export.go (#69)
POST   /v1/activities                → createActivity   api/write.go (#39; online-only/direct callers)
PATCH  /v1/activities/{id}           → updateActivity   api/write.go (#40; ownership re-verified only if apiary_id sent)
DELETE /v1/activities/{id}           → deleteActivity   api/write.go (#41; soft-delete/tombstone)
POST   /internal/sync/validate       → validateActivityBatch api/sync.go (#39/#40/#41/#46; put/patch/delete)
POST   /internal/sync/apply          → applyActivityBatch    api/sync.go (#39/#40/#41/#46; LWW + tombstone)
```

#38's scope was the data model (`api/types.go`'s type registry + JSONB
attribute validation) + tenancy — the validate-only route proved the wiring.
#39 added the create write path; #40/#41 extend the same REST + sync-apply
surface with edit and delete (a tombstone, never a hard delete — the
PowerSync Sync Streams filter `deleted_at IS NULL`). Every write path that
touches `apiary_id` verifies it belongs to the caller's org via
`api/apiaries_client.go`'s `ApiaryVerifier` (an HTTP call to apiaries' own
`GET /v1/apiaries/{id}` — this service has no DB access to the apiaries
schema) BEFORE writing anything; `performed_by` is derived server-side from
claims, never the client (FR-TEN-2). List is #42/#43. #46 (D-21) adds the
same guard for the optional `journey_id` field via `api/journeys_client.go`'s
`JourneyVerifier` (HTTP call to journeys' own `GET /v1/journeys/{id}`) —
closes a cross-org IDOR where `journey_id` was previously accepted with no
ownership check; `journey_id` is set once at create and never touched by
edit.

### journeys (main.go; authnMW→orgMW→RequireRole(admin,user))

```text
GET    /v1/journeys/export           → exportJourneys api/export.go (#69)
GET    /v1/journeys/{id}             → getJourney     api/write.go (#46; org-scoped; 404s cross-org, ADR-0002 — also the target activities' JourneyVerifier calls)
POST   /v1/journeys                  → createJourney  api/write.go (#45; status always starts open)
PATCH  /v1/journeys/{id}             → updateJourney  api/write.go (#45; full plan-items replace; D-21 close rides here)
DELETE /v1/journeys/{id}             → deleteJourney  api/write.go (#45; soft-delete/tombstone)
POST   /internal/sync/validate       → validateJourneyBatch api/sync.go (`journey`/`journey_plan_item` ops)
POST   /internal/sync/apply          → applyJourneyBatch    api/sync.go (LWW on `journey`; set-membership on `journey_plan_item`)
```

#45 ships the full CRUD surface in one story (name, one main activity type —
D-21 narrows FR-JO-4 — and an apiaries-to-visit plan). Two sync entity types,
mirroring apiaries' own `apiary`/`apiary_counter` split: `journey` (the row
itself) and `journey_plan_item` (one row per planned apiary, put/delete only
— no patch). Every write touching `apiary_id` verifies it via
`api/apiaries_client.go`'s `ApiaryVerifier` (same zero-trust HTTP-call
pattern as activities'); `journey_id` itself is verified with a plain
org-scoped DB read (same schema, no HTTP call needed) wherever THIS service
consults it internally. Journey↔activity attribution is NOT owned here —
it's `activities.journey_id` (D-21, supersedes the pre-D-21
`journey_activities` link-table idea), consumed by #46's activity-form
picker; #46 also added `GET /v1/journeys/{id}` above specifically so
activities' own `JourneyVerifier` has an org-scoped endpoint to call.

### todos (main.go; authnMW→orgMW→RequireRole(admin,user))

```text
POST   /v1/todos                    → createTodo    api/write.go (#50)
PATCH  /v1/todos/{id}                → updateTodo    api/write.go (#50; full resubmit)
POST   /v1/todos/{id}/complete      → completeTodo  api/write.go (#50; status=done+completed_at)
POST   /v1/todos/{id}/reopen        → reopenTodo    api/write.go (#50; status=open, clears completed_at)
DELETE /v1/todos/{id}                → deleteTodo    api/write.go (#50; soft-delete/tombstone)
POST   /internal/sync/validate      → validateTodoBatch api/sync.go (#50; put/patch/delete)
POST   /internal/sync/apply         → applyTodoBatch    api/sync.go (#50; LWW + tombstone)
```

#50 shipped the full model + lifecycle in one story (no data-model-only
predecessor, unlike activities' #38→#39 split). No per-type JSONB attributes
bag — every FR-TD-1 field is a plain typed column; `priority`/`status` are
Go-validated vocabularies (D-20), not a DB enum/CHECK. `assignee_id` (D-23,
optional) is verified against organizations via `api/members_client.go`'s
`MemberVerifier` (an HTTP call to organizations' own internal
`GET /internal/memberships/active?user_id=` — the same endpoint
`authn.NewOrgResolver` already calls) BEFORE writing anything;
`actor_user_id` (audit) is derived server-side from claims, never the client
(FR-TEN-2). Complete/reopen have no bespoke sync wire op — offline they queue
as an ordinary patch touching only status/completed_at, applied by the same
LWW path as any edit. #51 adds the optional `apiary_id` field (FR-TD-1: "may
be associated with a specific apiary, or left as a general, org-level
todo") the same way: verified against apiaries via `api/apiaries_client.go`'s
`ApiaryVerifier` (`GET /v1/apiaries/{id}`, mirroring activities' own
apiary_id guard) BEFORE writing anything; deleting an apiary is NOT
actively reconciled here (apiaries tombstones via `deleted_at`, mirroring
activities' own no-clear-on-delete precedent) — a stale `apiary_id` is
tolerated at client read time instead. List/filter (#53) is out of scope.

### sync (main.go; no DB; authnMW→orgMW on /v1)

```text
GET   /v1/sync/token           → TokenHandler   api/handlers.go (mint short-TTL org token)
POST  /v1/sync/batch           → BatchHandler   api/handlers.go → Coordinator (coordinator.go)
GET   /internal/sync/jwks.json → JWKSHandler    api/handlers.go (unauth; PowerSync validates)
```

`Coordinator.handle` (api/coordinator.go): groups ops by owning service via a
`routes` map keyed by `entity_type` (`activity` → activities, #39;
`journey`/`journey_plan_item` → journeys, #45; `todo` → todos, #50; everything
else, including any unrecognized entity_type → apiaries, the default),
validate-all → if every group 200s, apply-all → merge results. Single-group
batches (the common case) use the byte-identical pre-#39 fast path. 422 from
any group aborts the whole push (nothing written anywhere); upstream error →
502 (batch stays queued, idempotent retry).

## Service → store mapping (per DB-backed service)

```text
api/*.go (handlers)
  → store/sqlc/gen/*.sql.go   (typed queries, sqlc-generated from queries/*.sql)
  → pgxpool.Pool              (dbaccess.Connect, services/shared/dbaccess/pool.go)
migrations: store/migrations/*.sql (goose) + migrations_embed.go; applied by the deploy-time
  `<binary> migrate` Job as the migrator role, NOT at boot (ADR-0023/#541) — migrate.go/runMigrate
schema.sql = sqlc's virtual (codegen-only) schema; mirrors cumulative migrations
```

## Shared building blocks

- `servicetemplate/`: `authn` (JWT/authz/resolver), `config`, `health`, `logging`, `otelboot` (OTel), `problem` (RFC 9457), `contracttest`.
- `shared/`: `dbaccess` (pool, migrate, tenancy), `objectstore` (MinIO), `history` (audit delta), `devseed`, `mail` (SMTP sender, header-injection safe, #641).

## Contracts

OpenAPI specs in `contracts/openapi/*.yaml`, one per service;
services validate responses against them in tests (`servicetemplate/contracttest`).

See [data.md](data.md) for tables, [dependencies.md](dependencies.md) for the module graph.
