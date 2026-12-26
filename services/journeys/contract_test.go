package main

import (
	"net/http"
	"strings"
	"testing"

	"github.com/google/uuid"

	"github.com/TiagoJVO/beekeepingit/services/servicetemplate/contracttest"
)

func TestJourneysRest_ResponsesConformToOpenAPIContract(t *testing.T) {
	doc, err := contracttest.Load("../../contracts/openapi/journeys.openapi.yaml")
	if err != nil {
		t.Fatalf("load contract: %v", err)
	}
	apiaryID := uuid.NewString()
	f := newJourneysFixture(t, apiaryID)

	conforms := func(method, path string, status int, body any) {
		t.Helper()
		rec := f.do(t, method, path, body)
		if rec.Code != status {
			t.Fatalf("%s %s status = %d, want %d, body = %s", method, path, rec.Code, status, rec.Body.String())
		}
		doc.ValidateResponseBody(t, method, path, status, rec.Body.Bytes())
	}

	id := uuid.NewString()
	path := "/v1/journeys/" + id
	create := map[string]any{"id": id, "name": "Spring harvest", "main_activity_type": "harvest", "apiary_ids": []string{apiaryID}}
	conforms(http.MethodPost, "/v1/journeys", http.StatusCreated, create)
	conforms(http.MethodPost, "/v1/journeys", http.StatusConflict,
		map[string]any{"id": id, "name": "Other", "main_activity_type": "harvest"})
	conforms(http.MethodPost, "/v1/journeys", http.StatusUnprocessableEntity, map[string]any{})
	// Only id, name and type are needed: no plan, no defaults.
	conforms(http.MethodPost, "/v1/journeys", http.StatusCreated,
		map[string]any{"id": uuid.NewString(), "name": "No plan", "main_activity_type": "generic"})
	conforms(http.MethodGet, path, http.StatusOK, nil)
	conforms(http.MethodGet, "/v1/journeys/"+uuid.NewString(), http.StatusNotFound, nil)

	update := map[string]any{
		"name": "Summer harvest", "main_activity_type": "harvest", "apiary_ids": []string{apiaryID},
		"status": "closed", "default_attributes": map[string]any{"lot_batch": "L1"},
	}
	conforms(http.MethodPatch, path, http.StatusOK, update)
	conforms(http.MethodPatch, path, http.StatusUnprocessableEntity, map[string]any{})
	conforms(http.MethodPatch, "/v1/journeys/"+uuid.NewString(), http.StatusNotFound, update)

	// A stale offline edit gives the history a "superseded" entry.
	f.do(t, http.MethodPost, "/internal/sync/apply", map[string]any{"ops": []any{map[string]any{
		"op": "patch", "entity_type": "journey", "id": id, "updated_at": "2020-01-01T00:00:00Z",
		"data": map[string]any{"name": "Stale"},
	}}})
	conforms(http.MethodDelete, path, http.StatusNoContent, nil)
	conforms(http.MethodDelete, path, http.StatusNotFound, nil)

	history := f.do(t, http.MethodGet, path+"/history", nil)
	for _, kind := range []string{"create", "update", "superseded", "delete"} {
		if !strings.Contains(history.Body.String(), `"event_kind":"`+kind+`"`) {
			t.Fatalf("history has no %s entry: %s", kind, history.Body.String())
		}
	}
	conforms(http.MethodGet, path+"/history", http.StatusOK, nil)
	conforms(http.MethodGet, "/v1/journeys/"+uuid.NewString()+"/history", http.StatusNotFound, nil)
}
