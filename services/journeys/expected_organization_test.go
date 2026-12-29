package main

// An upload made for another organization is refused before anything is saved
// (#1124, FR-TEN-2, NFR-SEC-1).

import (
	"context"
	"testing"

	"github.com/TiagoJVO/beekeepingit/services/journeys/api"
	"github.com/TiagoJVO/beekeepingit/services/servicetemplate/authn/authtest"
	"github.com/TiagoJVO/beekeepingit/services/shared/devseed"
)

func TestJourneysSync_ExpectedOrganization(t *testing.T) {
	f := newJourneysFixture(t)
	apiaries := newFakeApiaries(t, nil)
	verifier, err := api.NewApiaryVerifier(apiaries.server.URL, apiaries.server.Client())
	if err != nil {
		t.Fatalf("NewApiaryVerifier: %v", err)
	}
	authtest.AssertExpectedOrganization(t, devseed.OidcSub, devseed.UserID, devseed.OrganizationID, authtest.OwnerSync{
		Router: api.InternalSyncRouter(f.pool, verifier),
		Batch:  func(id string) any { return map[string]any{"ops": []any{journeyPutOp(id, "Journey", "harvest")}} },
		SavedIn: func(id string) (org string) {
			_ = f.pool.QueryRow(context.Background(), `SELECT organization_id::text FROM journeys.journeys WHERE id = $1`, id).Scan(&org)
			return org
		},
	})
}
