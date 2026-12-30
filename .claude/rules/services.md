---
paths: ["services/**"]
---

# Rule: Go services and data

- **Tenancy is enforced only in our code** (ADR-0002). There is no row-level security, so a query
  on an owned table without `organization_id` leaks data between organizations.
  `dbaccess.UnscopedTables` checks tables, not queries. Test access from another organization.
- **Each service uses only its own schema**: no foreign keys or joins to another (D-6).
- **History** is written in the same transaction as the change (`FR-HIS-1`) and is append-only.
  Table names ending in `_log` are reserved for it (ADR-0024).
- **Migrations** are new, numbered, forward-only files, and must work with the version of the code
  that is still running. Update `store/sqlc/schema.sql` in the same change.
- **Organization data joins the purge** (#506): a new table gets a row in the service's
  `testdata/purge_fixture.sql`; a new service gets a `purge` command and `holdsOrganizationData`.
- **Generated code** in `store/sqlc/gen/` is committed and never edited by hand.
- **Synced tables:** delete by setting `deleted_at`. After a hard delete, a queued offline edit can
  bring the row back.
  `updated_at` decides which edit wins, and IDs can be created on the device.
- **Integration tests** run on real Postgres in containers (`task go:test -- services/<name>`).
