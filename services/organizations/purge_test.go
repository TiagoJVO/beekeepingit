package main

import (
	"context"
	"errors"
	"net/http"
	"os"
	"path/filepath"
	"testing"

	"github.com/google/uuid"

	"github.com/TiagoJVO/beekeepingit/services/organizations/store"
	"github.com/TiagoJVO/beekeepingit/services/shared/orgpurge"
	"github.com/TiagoJVO/beekeepingit/services/shared/orgpurge/orgpurgetest"
)

const purgeFixture = "testdata/purge_fixture.sql"

// The whole of this service's part, with the chart's roles: the API deletes as
// the runtime role, the nightly job erases the rest as the migrator (#506,
// FR-TEN-2, FR-HIS-1).
func TestPurge_ErasesADeletedOrganization(t *testing.T) {
	ctx := context.Background()
	db := orgpurgetest.Start(t, "postgres:16-alpine", "organizations", store.MigrationsFS())
	const aliceSub, bobSub = "a0000506-0001-4506-8506-000000000001", "a0000506-0002-4506-8506-000000000002"
	f := newOrgFixtureOn(t, db.Svc, map[string]stubUser{
		aliceSub: {UserID: "a0000000-0000-7000-8000-000000050601"},
		bobSub:   {UserID: "a0000000-0000-7000-8000-000000050602"},
	}, nil)
	gone, kept := uuid.New(), uuid.New()
	for sub, org := range map[string]uuid.UUID{aliceSub: gone, bobSub: kept} {
		if rec := f.do(t, http.MethodPost, "/v1/organizations", f.token(t, sub),
			map[string]string{"id": org.String(), "name": "Purge Co."}); rec.Code != http.StatusCreated {
			t.Fatalf("create status = %d, body = %s", rec.Code, rec.Body.String())
		}
		db.Seed(t, purgeFixture, org)
	}
	for table, digest := range db.Rows(t, kept) {
		if digest == "" && table != "pending_purges" {
			t.Fatalf("the purge fixture has no row in organizations.%s: add one", table)
		}
	}
	for table, digest := range db.Rows(t, gone) {
		if digest == "" && table != "pending_purges" {
			t.Fatalf("the purge fixture has no row in organizations.%s: add one", table)
		}
	}
	if rec := f.do(t, http.MethodPost, "/v1/organizations/"+gone.String()+"/leave", f.token(t, aliceSub),
		map[string]string{"expected_outcome": "delete_organization"}); rec.Code != http.StatusNoContent {
		t.Fatalf("delete status = %d, body = %s", rec.Code, rec.Body.String())
	}
	others := db.Rows(t, kept)

	path := filepath.Join(t.TempDir(), "orders")
	for k, v := range map[string]string{
		"DB_HOST": db.Migrator.Host, "DB_PORT": db.Migrator.Port, "DB_NAME": db.Migrator.Database,
		"DB_SSLMODE": db.Migrator.SSLMode, "DB_USER": db.Migrator.User, "DB_PASSWORD": db.Migrator.Password,
		"DB_SEARCH_PATH": db.Migrator.SearchPath, "PURGE_ORDERS_FILE": path,
	} {
		t.Setenv(k, v)
	}
	// One night: list, then (were the other services done) close.
	list := func() []uuid.UUID {
		t.Helper()
		_ = os.Remove(path + ".more")
		if err := runPurge(ctx, []string{"list"}); err != nil {
			t.Fatalf("purge list: %v", err)
		}
		ids, err := orgpurge.ReadOrders(path)
		if err != nil {
			t.Fatalf("read orders: %v", err)
		}
		return ids
	}
	orders := func() (n int) {
		t.Helper()
		if err := db.Admin.QueryRow(ctx, `SELECT count(*) FROM organizations.pending_purges`).Scan(&n); err != nil {
			t.Fatalf("count orders: %v", err)
		}
		return n
	}

	// Younger than 15 minutes: left alone.
	if ids := list(); len(ids) != 0 {
		t.Fatalf("a young order was listed: %v", ids)
	}
	if err := runPurge(ctx, nil); err != nil || orders() != 1 {
		t.Fatalf("purge of nothing: %v, orders %d", err, orders())
	}

	db.Exec(t, `UPDATE organizations.pending_purges SET deleted_at = now() - interval '16 minutes'`,
		`INSERT INTO organizations.deleted_delivery_times (attempted_at) VALUES (now() - interval '25 hours'), (now())`,
		`REVOKE DELETE ON organizations.audit_log FROM organizations_migrator`)
	if ids := list(); len(ids) != 1 || ids[0] != gone {
		t.Fatalf("orders = %v, want %s", ids, gone)
	}
	var times int
	if err := db.Admin.QueryRow(ctx, `SELECT count(*) FROM organizations.deleted_delivery_times`).Scan(&times); err != nil || times != 1 {
		t.Errorf("delivery times kept = %d (%v), want the recent one", times, err)
	}
	// Half-way: the order stays.
	if err := runPurge(ctx, nil); err == nil || orders() != 1 {
		t.Fatalf("purge without the right = %v, orders %d; want an error and the order kept", err, orders())
	}
	db.Exec(t, `GRANT DELETE ON organizations.audit_log TO organizations_migrator`)
	for range 2 {
		if err := runPurge(ctx, nil); err != nil {
			t.Fatalf("purge: %v", err)
		}
		db.RequireErased(t, gone)
		if orders() != 0 {
			t.Fatalf("orders = %d, want the order closed", orders())
		}
	}
	for table, digest := range db.Rows(t, kept) {
		if digest != others[table] {
			t.Errorf("organizations.%s: another organization's rows changed", table)
		}
	}
	db.RequireRuntimeCannotEraseHistory(t)

	// More than a night's worth: 20 go, the run says so, the rest follow.
	db.Exec(t, `INSERT INTO organizations.pending_purges (organization_id, deleted_at)
		SELECT gen_random_uuid(), now() - interval '1 day' FROM generate_series(1, 21)`)
	if ids := list(); len(ids) != orgpurge.MaxOrders {
		t.Fatalf("listed %d orders, want %d", len(ids), orgpurge.MaxOrders)
	}
	if err := runPurge(ctx, nil); !errors.Is(err, errMoreWaiting) || orders() != 1 {
		t.Fatalf("first night = %v, orders %d; want errMoreWaiting and 1", err, orders())
	}
	list()
	if err := runPurge(ctx, nil); err != nil || orders() != 0 {
		t.Fatalf("second night = %v, orders %d", err, orders())
	}
}
