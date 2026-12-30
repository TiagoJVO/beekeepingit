package main

import (
	"testing"

	"github.com/TiagoJVO/beekeepingit/services/apiaries/store"
	"github.com/TiagoJVO/beekeepingit/services/shared/orgpurge/orgpurgetest"
)

// The nightly purge erases all of a deleted organization here, history
// included, and nothing of another (#506, FR-TEN-2, FR-HIS-1).
func TestPurge_ErasesADeletedOrganization(t *testing.T) {
	db := orgpurgetest.Start(t, "postgis/postgis:16-3.5", "apiaries", store.MigrationsFS(), "CREATE EXTENSION IF NOT EXISTS postgis")
	orgpurgetest.Check(t, db, "testdata/purge_fixture.sql")
}
