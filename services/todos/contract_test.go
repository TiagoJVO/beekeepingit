package main

import (
	"net/http"
	"testing"

	"github.com/google/uuid"

	"github.com/TiagoJVO/beekeepingit/services/servicetemplate/contracttest"
	"github.com/TiagoJVO/beekeepingit/services/shared/devseed"
)

func TestTodosRest_ResponsesConformToOpenAPIContract(t *testing.T) {
	doc, err := contracttest.Load("../../contracts/openapi/todos.openapi.yaml")
	if err != nil {
		t.Fatalf("load contract: %v", err)
	}
	apiaryID, userID := uuid.NewString(), uuid.NewString()
	f := newTodosFixtureWithApiaries(t, map[string]string{userID: devseed.OrganizationID}, []string{apiaryID})

	conforms := func(method, path string, status int, body any) {
		t.Helper()
		rec := f.do(t, method, path, body)
		if rec.Code != status {
			t.Fatalf("%s %s status = %d, want %d, body = %s", method, path, rec.Code, status, rec.Body.String())
		}
		doc.ValidateResponseBody(t, method, path, status, rec.Body.Bytes())
	}

	id := uuid.NewString()
	path := "/v1/todos/" + id
	create := map[string]any{
		"id": id, "title": "Inspect hive 3", "priority": "medium", "description": "Check the queen",
		"due_date": "2026-08-01", "assignee_id": userID, "apiary_id": apiaryID,
	}
	conforms(http.MethodPost, "/v1/todos", http.StatusCreated, create)
	conforms(http.MethodPost, "/v1/todos", http.StatusConflict, validTodoBody(id))
	conforms(http.MethodPost, "/v1/todos", http.StatusUnprocessableEntity, map[string]any{})
	// Every optional field unset.
	conforms(http.MethodPost, "/v1/todos", http.StatusCreated, validTodoBody(uuid.NewString()))

	update := map[string]any{"title": "Inspect hive 4", "priority": "high", "due_date": "", "assignee_id": nil}
	conforms(http.MethodPatch, path, http.StatusOK, update)
	conforms(http.MethodPatch, path, http.StatusUnprocessableEntity, map[string]any{})
	conforms(http.MethodPatch, "/v1/todos/"+uuid.NewString(), http.StatusNotFound, update)

	for _, action := range []string{"/complete", "/reopen"} {
		conforms(http.MethodPost, path+action, http.StatusOK, nil)
		conforms(http.MethodPost, "/v1/todos/"+uuid.NewString()+action, http.StatusNotFound, nil)
	}

	conforms(http.MethodDelete, path, http.StatusNoContent, nil)
	conforms(http.MethodDelete, path, http.StatusNotFound, nil)
}
