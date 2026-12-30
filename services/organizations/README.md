# services/organizations

The **organizations** service. It owns the `organizations.organizations`
(tenant root), `organizations.memberships` and `organizations.invitations`
tables, resolves a user to its **active membership** (the `organization_id`
and `role` the request runs under) for the shared auth middleware's org/role
resolution ([auth.md](../../docs/architecture/auth.md) §5.1 steps 2–3,
[walking-skeleton.md](../../docs/architecture/walking-skeleton.md) §4.2/§5.2),
and exposes the client-facing organization-creation surface (FR-ONB-2,
FR-TEN-2, NFR-ROL-1, [#26](https://github.com/TiagoJVO/beekeepingit/issues/26))
plus admin-only membership + email invitations (FR-ONB-3, D-3,
[#27](https://github.com/TiagoJVO/beekeepingit/issues/27)).

Stamped from [`services/servicetemplate`](../servicetemplate/README.md); DB
access via [`services/shared/dbaccess`](../shared/README.md). Its own Go module,
linked through the repo-root `go.work`.

## Surface

| Route                                                         | Auth     | Purpose                                                                                                                                                                                                                                                                                                                         |
| ------------------------------------------------------------- | -------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `POST /v1/organizations`                                      | OIDC JWT | Create an organization; the caller becomes its first `admin` member, in the same DB transaction (D-3). `409` if the caller already has an active membership elsewhere.                                                                                                                                                          |
| `GET /v1/organizations/me`                                    | OIDC JWT | The caller's own organization, resolved from their active membership. Before a `404`, auto-accepts a pending invitation matching the caller's own JWT-verified, verified-flag-gated email (FR-ONB-3) if one exists — the signal the client's org-completion gate probes for.                                                    |
| `GET /v1/organizations/{orgId}`                               | OIDC JWT | An organization by id; `404` (not `403`) unless `{orgId}` is the caller's own org (ADR-0002 — the path never widens scope).                                                                                                                                                                                                     |
| `PATCH /v1/organizations/{orgId}`                             | OIDC JWT | Update the org's mutable fields (`name`, `address`); admin only (`403` for a non-admin member), `404` if `{orgId}` isn't the caller's own org. Optimistic concurrency via `If-Match`/ETag (`409` on a stale write); the change is recorded in entity history (FR-HIS-1, #289).                                                  |
| `GET /v1/organizations/{orgId}/members`                       | OIDC JWT | List the org's members (admin only, `403` for a non-admin member). Keyset-paginated.                                                                                                                                                                                                                                            |
| `PATCH /v1/organizations/{orgId}/members/{userId}`            | OIDC JWT | Change a member's role within the fixed `admin`/`user` model (admin only). `409` if it would demote the org's last admin (D-3); `404` if not an active member of this org (#290).                                                                                                                                               |
| `DELETE /v1/organizations/{orgId}/members/{userId}`           | OIDC JWT | Remove a member (soft `status` → `removed`); the member loses org access on their next request. Admin only. `409` if it would remove the org's last admin (D-3); `404` if not an active member of this org (#290). Also revokes the org's pending invitation to the member's address; `502` if identity does not answer (#970). |
| `GET /v1/organizations/{orgId}/invitations`                   | OIDC JWT | List the org's invitations, any status (admin only). Keyset-paginated.                                                                                                                                                                                                                                                          |
| `POST /v1/organizations/{orgId}/invitations`                  | OIDC JWT | Invite an email to join at a role (default `user`, admin or platform operator). `409` if that email already has a pending invitation to this org.                                                                                                                                                                               |
| `DELETE /v1/organizations/{orgId}/invitations/{invitationId}` | OIDC JWT | Revoke a still-pending invitation (admin only); `404` if it's already resolved or doesn't exist in this org.                                                                                                                                                                                                                    |
| `GET /v1/organizations/{orgId}/leave-check`                   | OIDC JWT | What leaving would do now (#506, `auth.md` §8.28).                                                                                                                                                                                                                                                                              |
| `POST /v1/organizations/{orgId}/leave`                        | OIDC JWT | Leave; the last member's leave deletes the organization.                                                                                                                                                                                                                                                                        |
| `GET /v1/organizations/me/invitations`                        | OIDC JWT | Pending invitations to the caller's verified address.                                                                                                                                                                                                                                                                           |
| `POST /v1/organizations/me/invitations/{invitationId}/accept` | OIDC JWT | Accept one, leaving the current organization in the same transaction.                                                                                                                                                                                                                                                           |
| `GET /v1/organizations/purge-status`                          | none     | `{"overdue": bool}`: a purge or nightly job more than 36 hours late.                                                                                                                                                                                                                                                            |
| `GET /internal/memberships/active?user_id=`                   | OIDC JWT | Resolve a user → `{ organization_id, role }` for its active membership / 404. **Internal only** — never routed through the gateway.                                                                                                                                                                                             |
| `GET /healthz`, `GET /readyz`                                 | none     | Liveness / readiness (readiness pings the DB).                                                                                                                                                                                                                                                                                  |

All `/v1` routes run behind OIDC authn only, **not** the shared
`authn.NewOrgResolver` — see `api/organizations.go`'s package doc for why (a
brand-new caller must reach `POST /organizations`, and looping back into this
same service's own membership table over HTTP would be redundant).

Member removal and role changes are built ([#290](https://github.com/TiagoJVO/beekeepingit/issues/290)):
both are admin-only, org-scoped, and refuse to remove or demote the org's **last
admin** (D-3's last-admin guard), made race-safe by row-locking the organization
(`SELECT … FOR UPDATE`) as a single per-org serialization point. Admin transfer is
promote-then-demote (no distinct operation). A removed member who is invited
again gets their old membership back (#459). Invitation expiry remains still-open
detail (D-3, FR-ONB-3).

History recording (FR-HIS-1, [#165](https://github.com/TiagoJVO/beekeepingit/issues/165)):
organization creation, organization update (PATCH, #289), membership creation
(the create pair in the same D-3 transaction), membership role change / removal
(#290), and invitation invite/accept/revoke each write one
`organizations.audit_log` row in the same local transaction as their domain write
([docs/architecture/history.md](../../docs/architecture/history.md) §4).
`entity_type` (`organization` | `membership` | `invitation`) distinguishes the
three entities sharing this one table (history.md §3/§9). `actor_scope`
(`member` | `platform_operator`, migration `00005`,
[#470](https://github.com/TiagoJVO/beekeepingit/issues/470)) additionally
distinguishes a row written by an ordinary org member/admin from one written
by a verified platform operator acting outside their own membership (#466's
carve-out, `api/platform_authz.go`) — recorded explicitly at write time by
every writer (`api/audit.go`'s `writeAuditLog`/`actorScopeFor`), never
inferred later. Append-only immutability (DB role grants) is out of scope
here — that's [#62](https://github.com/TiagoJVO/beekeepingit/issues/62).

## Commands

Besides serving: `migrate` (deploy), and for the nightly purge (#506), as the schema's migrator,
`purge list` (writes the due orders to `PURGE_ORDERS_FILE`), `purge` (erases this schema's part and
closes them) and `nightly-done powersync-compact` (records the compaction's finished run).

## Configuration

Inherits the template's env vars (see
[servicetemplate/README.md](../servicetemplate/README.md)). Additionally:

| Variable                | Notes                                                                                                                                                                                                                                                                                                                  |
| ----------------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `SEED_DEV_DATA`         | When `true`, idempotently seeds the dev/CI org + active admin membership (`shared/devseed`). Dev/CI only.                                                                                                                                                                                                              |
| `INTERNAL_IDENTITY_URL` | The identity service's in-cluster base URL — resolves the caller's `sub` to a `user_id` (auth.md §5.1 step 1). The accept-on-login path (#27) matches invitations against the JWT's own verified `email` claim, **not** identity's resolve response — see `api/organizations.go`'s `ResolvedUser` doc comment for why. |

Invitation email also reads `SMTP_*` (`services/shared/mail`), `APP_BASE_URL` and
`INVITATION_DAILY_CEILING`: the most invitation emails all organizations together may cause in 24
hours (#417). Unset or `0` is off; anything that is not a number stops the service at startup.

## Development

```sh
cd services/organizations
sqlc generate -f store/sqlc/sqlc.yaml
go build ./...
go test ./...   # httptest + testcontainers/Postgres integration test (needs Docker)
```

Schema changes go through **both** `store/migrations/*.sql` (goose) and
`store/sqlc/schema.sql` (sqlc) — keep them in lock-step.
