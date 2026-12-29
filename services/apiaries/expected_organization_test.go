package main

// An upload made for another organization is refused before anything is saved
// (#1124, FR-TEN-2, NFR-SEC-1).

import (
	"context"
	"testing"
	"time"

	"github.com/TiagoJVO/beekeepingit/services/apiaries/api"
	"github.com/TiagoJVO/beekeepingit/services/servicetemplate/authn/authtest"
	"github.com/TiagoJVO/beekeepingit/services/shared/devseed"
)

func TestApiariesSync_ExpectedOrganization(t *testing.T) {
	f := newApiariesFixture(t)
	authtest.AssertExpectedOrganization(t, devseed.OidcSub, devseed.UserID, devseed.OrganizationID, authtest.OwnerSync{
		Router: api.InternalSyncRouter(f.pool),
		Batch: func(id string) any {
			return api.Batch{Ops: []api.Op{putOp(id, "A", 3, time.Now().UTC().Add(-time.Hour))}}
		},
		SavedIn: func(id string) (org string) {
			_ = f.pool.QueryRow(context.Background(), `SELECT organization_id::text FROM apiaries.apiaries WHERE id = $1`, id).Scan(&org)
			return org
		},
	})
}
