package main

// An upload made for another organization is refused before anything is saved
// (#1124, FR-TEN-2, NFR-SEC-1).

import (
	"context"
	"testing"

	"github.com/TiagoJVO/beekeepingit/services/servicetemplate/authn/authtest"
	"github.com/TiagoJVO/beekeepingit/services/shared/devseed"
	"github.com/TiagoJVO/beekeepingit/services/todos/api"
)

func TestTodosSync_ExpectedOrganization(t *testing.T) {
	f := newTodosFixture(t, nil)
	members, err := api.NewMemberVerifier(f.organizations.server.URL, f.organizations.server.Client())
	if err != nil {
		t.Fatalf("NewMemberVerifier: %v", err)
	}
	apiaries, err := api.NewApiaryVerifier("http://127.0.0.1:0", nil)
	if err != nil {
		t.Fatalf("NewApiaryVerifier: %v", err)
	}
	authtest.AssertExpectedOrganization(t, devseed.OidcSub, devseed.UserID, devseed.OrganizationID, authtest.OwnerSync{
		Router: api.InternalSyncRouter(f.pool, members, apiaries),
		Batch: func(id string) any {
			return map[string]any{"ops": []any{map[string]any{
				"op": "put", "entity_type": "todo", "id": id, "updated_at": "2026-07-16T10:00:00Z",
				"data": map[string]any{"title": "A", "priority": api.PriorityMedium, "status": api.StatusOpen},
			}}}
		},
		SavedIn: func(id string) (org string) {
			_ = f.pool.QueryRow(context.Background(), `SELECT organization_id::text FROM todos.todos WHERE id = $1`, id).Scan(&org)
			return org
		},
	})
}
