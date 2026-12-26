package main

import (
	"net/http"
	"strings"
	"testing"

	"github.com/google/uuid"

	"github.com/TiagoJVO/beekeepingit/services/servicetemplate/contracttest"
)

func TestActivitiesRest_ResponsesConformToOpenAPIContract(t *testing.T) {
	doc, err := contracttest.Load("../../contracts/openapi/activities.openapi.yaml")
	if err != nil {
		t.Fatalf("load contract: %v", err)
	}
	apiaryID, journeyID := uuid.NewString(), uuid.NewString()
	f := newActivitiesFixtureWithJourneys(t, []string{apiaryID}, []string{journeyID})

	conforms := func(method, path string, status int, body any) {
		t.Helper()
		rec := f.do(t, method, path, body)
		if rec.Code != status {
			t.Fatalf("%s %s status = %d, want %d, body = %s", method, path, rec.Code, status, rec.Body.String())
		}
		doc.ValidateResponseBody(t, method, path, status, rec.Body.Bytes())
	}

	id := uuid.NewString()
	path := "/v1/activities/" + id
	create := validHarvestBody(id, apiaryID)
	create["journey_id"] = journeyID
	conforms(http.MethodPost, "/v1/activities", http.StatusCreated, create)
	other := validHarvestBody(id, apiaryID)
	other["occurred_at"] = "2026-07-15"
	conforms(http.MethodPost, "/v1/activities", http.StatusConflict, other)
	conforms(http.MethodPost, "/v1/activities", http.StatusUnprocessableEntity, map[string]any{})
	conforms(http.MethodPost, "/v1/activities", http.StatusCreated, validHarvestBody(uuid.NewString(), apiaryID))

	update := map[string]any{"type": "generic", "occurred_at": "2026-07-17"}
	conforms(http.MethodPatch, path, http.StatusOK, update)
	conforms(http.MethodPatch, path, http.StatusUnprocessableEntity, map[string]any{})
	conforms(http.MethodPatch, "/v1/activities/"+uuid.NewString(), http.StatusNotFound, update)

	// A stale offline edit gives the history a "superseded" entry.
	f.do(t, http.MethodPost, "/internal/sync/apply", map[string]any{"ops": []any{map[string]any{
		"op": "patch", "entity_type": "activity", "id": id, "updated_at": "2020-01-01T00:00:00Z",
		"data": map[string]any{"occurred_at": "2020-01-01"},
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
	conforms(http.MethodGet, "/v1/activities/"+uuid.NewString()+"/history", http.StatusNotFound, nil)
}
