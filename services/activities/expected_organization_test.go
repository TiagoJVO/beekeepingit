package main

// An upload made for another organization is refused before anything is saved
// (#1124, FR-TEN-2, NFR-SEC-1).

import (
	"context"
	"testing"

	"github.com/google/uuid"

	"github.com/TiagoJVO/beekeepingit/services/activities/api"
	"github.com/TiagoJVO/beekeepingit/services/servicetemplate/authn/authtest"
	"github.com/TiagoJVO/beekeepingit/services/shared/devseed"
)

func TestActivitiesSync_ExpectedOrganization(t *testing.T) {
	apiaryID := uuid.NewString()
	f := newActivitiesFixture(t, apiaryID)
	apiaries := newFakeApiaries(t, map[string]bool{apiaryID: true})
	verifier, err := api.NewApiaryVerifier(apiaries.server.URL, apiaries.server.Client())
	if err != nil {
		t.Fatalf("NewApiaryVerifier: %v", err)
	}
	journeys, err := api.NewJourneyVerifier(apiaries.server.URL, apiaries.server.Client())
	if err != nil {
		t.Fatalf("NewJourneyVerifier: %v", err)
	}
	authtest.AssertExpectedOrganization(t, devseed.OidcSub, devseed.UserID, devseed.OrganizationID, authtest.OwnerSync{
		Router: api.InternalSyncRouter(f.pool, verifier, journeys),
		Batch:  func(id string) any { return map[string]any{"ops": []any{syncOp(id, apiaryID)}} },
		SavedIn: func(id string) (org string) {
			_ = f.pool.QueryRow(context.Background(), `SELECT organization_id::text FROM activities.activities WHERE id = $1`, id).Scan(&org)
			return org
		},
	})
}
