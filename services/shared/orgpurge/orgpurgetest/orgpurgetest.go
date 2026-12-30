// Package orgpurgetest is each service's proof that the nightly purge (#506)
// erases all of an organization in its schema and nothing of another, run
// against a real Postgres with the chart's roles and grants.
package orgpurgetest

import (
	"context"
	"io/fs"
	"os"
	"path/filepath"
	"regexp"
	"strings"
	"testing"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgxpool"
	tcpostgres "github.com/testcontainers/testcontainers-go/modules/postgres"

	"github.com/TiagoJVO/beekeepingit/services/shared/dbaccess"
	"github.com/TiagoJVO/beekeepingit/services/shared/orgpurge"
)

// chartValues holds postgres.historyTables, from a service's own folder.
const chartValues = "../../infra/helm/beekeepingit/charts/postgres/values.yaml"

// DB is one service's schema as a cluster has it: owned and migrated by
// <schema>_migrator, served by <schema>_svc under the chart's grants.
type DB struct {
	Schema        string
	Admin         *pgxpool.Pool
	Migrator, Svc dbaccess.Config
}

// Start runs Postgres (image), runs setup as the superuser, migrates the schema
// as its migrator role and applies the grants of charts/postgres'
// `postgres.runtimeGrantsPsqlArgs`.
func Start(t *testing.T, image, schema string, migrations fs.FS, setup ...string) *DB {
	t.Helper()
	ctx := context.Background()
	pg, err := tcpostgres.Run(ctx, image,
		tcpostgres.WithUsername("admin"), tcpostgres.WithPassword("admin"), tcpostgres.WithDatabase("beekeepingit"),
		tcpostgres.BasicWaitStrategies(),
	)
	if err != nil {
		t.Fatalf("start postgres container: %v", err)
	}
	t.Cleanup(func() {
		if err := pg.Terminate(ctx); err != nil {
			t.Logf("terminate postgres container: %v", err)
		}
	})
	host, err := pg.Host(ctx)
	if err != nil {
		t.Fatalf("container host: %v", err)
	}
	port, err := pg.MappedPort(ctx, "5432/tcp")
	if err != nil {
		t.Fatalf("container mapped port: %v", err)
	}
	config := func(role string) dbaccess.Config {
		return dbaccess.Config{Host: host, Port: port.Port(), User: role, Password: role,
			Database: "beekeepingit", SSLMode: "disable", SearchPath: schema}
	}
	admin := config("admin")
	admin.SearchPath = ""
	pool, err := dbaccess.Connect(ctx, admin)
	if err != nil {
		t.Fatalf("connect: %v", err)
	}
	t.Cleanup(pool.Close)

	db := &DB{Schema: schema, Admin: pool, Migrator: config(schema + "_migrator"), Svc: config(schema + "_svc")}
	db.Exec(t, append(setup,
		"CREATE ROLE "+schema+"_migrator LOGIN PASSWORD '"+schema+"_migrator'",
		"CREATE ROLE "+schema+"_svc LOGIN PASSWORD '"+schema+"_svc'",
		"CREATE SCHEMA IF NOT EXISTS "+schema,
		"ALTER SCHEMA "+schema+" OWNER TO "+schema+"_migrator",
		"GRANT USAGE ON SCHEMA "+schema+" TO "+schema+"_svc",
		// As the cluster's: deletes from a published table need its key.
		"CREATE PUBLICATION powersync FOR TABLES IN SCHEMA "+schema,
	)...)
	if err := dbaccess.Migrate(ctx, db.Migrator, migrations); err != nil {
		t.Fatalf("migrate: %v", err)
	}
	db.Exec(t, "GRANT SELECT, INSERT, UPDATE, DELETE ON ALL TABLES IN SCHEMA "+schema+" TO "+schema+"_svc")
	for _, table := range historyTables(t) {
		var exists bool
		if err := pool.QueryRow(ctx, "SELECT to_regclass($1) IS NOT NULL", schema+"."+table).Scan(&exists); err != nil {
			t.Fatalf("look up %s: %v", table, err)
		}
		if exists {
			db.Exec(t, "REVOKE UPDATE, DELETE, TRUNCATE ON "+schema+"."+table+" FROM "+schema+"_svc")
		}
	}
	return db
}

func historyTables(t *testing.T) []string {
	t.Helper()
	values, err := os.ReadFile(chartValues)
	if err != nil {
		t.Fatalf("read the chart's history tables: %v", err)
	}
	list := regexp.MustCompile(`(?m)^historyTables:\r?\n((?:  - \w+\r?\n)+)`).FindStringSubmatch(string(values))
	if list == nil {
		t.Fatalf("no historyTables in %s", chartValues)
	}
	return strings.Fields(strings.ReplaceAll(list[1], "- ", ""))
}

// Exec runs statements as the superuser.
func (db *DB) Exec(t *testing.T, statements ...string) {
	t.Helper()
	for _, s := range statements {
		if _, err := db.Admin.Exec(context.Background(), s); err != nil {
			t.Fatalf("%s: %v", s, err)
		}
	}
}

// Seed applies the service's fixture for one organization: every {{org}} in it
// becomes the id.
func (db *DB) Seed(t *testing.T, fixture string, org uuid.UUID) {
	t.Helper()
	sql, err := os.ReadFile(filepath.Clean(fixture))
	if err != nil {
		t.Fatalf("read fixture: %v", err)
	}
	db.Exec(t, strings.ReplaceAll(string(sql), "{{org}}", org.String()))
}

// Rows returns, for every table of the schema with an organization_id, a digest
// of the organization's rows: "" when it has none.
func (db *DB) Rows(t *testing.T, org uuid.UUID) map[string]string {
	t.Helper()
	ctx := context.Background()
	tables, err := orgpurge.Tables(ctx, db.Admin, db.Schema)
	if err != nil || len(tables) == 0 {
		t.Fatalf("tables of %s: %v %v", db.Schema, tables, err)
	}
	rows := map[string]string{}
	for _, table := range tables {
		var digest string
		if err := db.Admin.QueryRow(ctx, "SELECT coalesce(md5(string_agg(t::text, ',' ORDER BY t::text)), '') FROM "+
			pgx.Identifier{db.Schema, table}.Sanitize()+" t WHERE organization_id = $1", org.String()).Scan(&digest); err != nil {
			t.Fatalf("read %s: %v", table, err)
		}
		rows[table] = digest
	}
	return rows
}

// RequireSeeded fails when the fixture leaves a table without a row of org, so
// that a new table cannot be added without the purge being proved on it.
func (db *DB) RequireSeeded(t *testing.T, org uuid.UUID) map[string]string {
	t.Helper()
	rows := db.Rows(t, org)
	for table, digest := range rows {
		if digest == "" {
			t.Fatalf("the purge fixture has no row in %s.%s: add one", db.Schema, table)
		}
	}
	return rows
}

// RequireErased fails when a row of org is left anywhere.
func (db *DB) RequireErased(t *testing.T, org uuid.UUID) {
	t.Helper()
	for table, digest := range db.Rows(t, org) {
		if digest != "" {
			t.Errorf("%s.%s still holds rows of the purged organization", db.Schema, table)
		}
	}
}

// RequireRuntimeCannotEraseHistory fails when the serving role may delete from
// audit_log.
func (db *DB) RequireRuntimeCannotEraseHistory(t *testing.T) {
	t.Helper()
	conn, err := pgx.Connect(context.Background(), db.Svc.DSN())
	if err != nil {
		t.Fatalf("connect as the runtime role: %v", err)
	}
	defer conn.Close(context.Background()) //nolint:errcheck // test
	_, err = conn.Exec(context.Background(), "DELETE FROM "+db.Schema+".audit_log")
	if err == nil || !strings.Contains(err.Error(), "permission denied") {
		t.Fatalf("delete from audit_log as %s_svc = %v, want permission denied", db.Schema, err)
	}
}

// Orders writes the file the Job's containers share.
func Orders(t *testing.T, ids ...uuid.UUID) string {
	t.Helper()
	path := filepath.Join(t.TempDir(), "orders")
	if err := orgpurge.WriteOrders(path, ids, false); err != nil {
		t.Fatalf("write orders: %v", err)
	}
	return path
}

// Check is the whole proof for a service whose purge is orgpurge.Run.
func Check(t *testing.T, db *DB, fixture string) {
	t.Helper()
	ctx := context.Background()
	gone, kept := uuid.New(), uuid.New()
	db.Seed(t, fixture, gone)
	db.Seed(t, fixture, kept)
	before := db.RequireSeeded(t, gone)
	others := db.RequireSeeded(t, kept)
	db.RequireRuntimeCannotEraseHistory(t)

	unchanged := func() {
		t.Helper()
		for table, digest := range db.Rows(t, kept) {
			if digest != others[table] {
				t.Errorf("%s.%s: another organization's rows changed", db.Schema, table)
			}
		}
	}

	// Half-way: one table refuses, so nothing of the organization goes.
	table := db.Schema + ".audit_log"
	db.Exec(t, "REVOKE DELETE ON "+table+" FROM "+db.Schema+"_migrator")
	if err := orgpurge.Run(ctx, db.Migrator, Orders(t, gone)); err == nil {
		t.Fatal("purge succeeded without the right to delete from audit_log")
	}
	for name, digest := range db.Rows(t, gone) {
		if digest != before[name] {
			t.Errorf("%s: a failed purge deleted rows", name)
		}
	}
	db.Exec(t, "GRANT DELETE ON "+table+" TO "+db.Schema+"_migrator")

	orders := Orders(t, gone)
	for range 2 {
		if err := orgpurge.Run(ctx, db.Migrator, orders); err != nil {
			t.Fatalf("purge: %v", err)
		}
		db.RequireErased(t, gone)
		unchanged()
	}
	db.RequireRuntimeCannotEraseHistory(t)

	// An empty list is nothing to do; a list that is not there fails.
	if err := orgpurge.Run(ctx, db.Migrator, Orders(t)); err != nil {
		t.Errorf("purge of an empty list: %v", err)
	}
	if err := orgpurge.Run(ctx, db.Migrator, filepath.Join(t.TempDir(), "missing")); err == nil {
		t.Error("purge without its list succeeded")
	}
}
