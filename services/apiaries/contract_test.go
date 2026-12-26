package main

import (
	"net/http"
	"strings"
	"testing"
	"time"

	"github.com/google/uuid"

	"github.com/TiagoJVO/beekeepingit/services/servicetemplate/contracttest"
)

func TestApiariesRest_History_ResponsesConformToOpenAPIContract(t *testing.T) {
	doc, err := contracttest.Load("../../contracts/openapi/apiaries.openapi.yaml")
	if err != nil {
		t.Fatalf("load contract: %v", err)
	}
	f := newApiariesFixture(t)
	id := uuid.NewString()
	path := "/v1/apiaries/" + id + "/history"

	// Create, a counter change, a stale edit ("superseded") and a delete.
	now := time.Now().UTC()
	f.apply(t, putOp(id, "Encosta Nova", 3, now))
	f.apply(t, counterOp(id, "super", 2, now.Add(time.Second)))
	f.apply(t, patchNotes(id, "stale", now.Add(-time.Hour)))
	if rec := f.do(t, http.MethodDelete, "/v1/apiaries/"+id, nil); rec.Code != http.StatusNoContent {
		t.Fatalf("delete status = %d, want 204, body = %s", rec.Code, rec.Body.String())
	}

	rec := f.getApiaryHistory(t, id)
	if rec.Code != http.StatusOK {
		t.Fatalf("history status = %d, want 200, body = %s", rec.Code, rec.Body.String())
	}
	for _, want := range []string{`"create"`, `"superseded"`, `"delete"`, `"apiary_counter"`} {
		if !strings.Contains(rec.Body.String(), want) {
			t.Fatalf("history has no %s entry: %s", want, rec.Body.String())
		}
	}
	doc.ValidateResponseBody(t, http.MethodGet, path, http.StatusOK, rec.Body.Bytes())

	unknown := "/v1/apiaries/" + uuid.NewString() + "/history"
	recUnknown := f.do(t, http.MethodGet, unknown, nil)
	if recUnknown.Code != http.StatusNotFound {
		t.Fatalf("unknown history status = %d, want 404, body = %s", recUnknown.Code, recUnknown.Body.String())
	}
	doc.ValidateResponseBody(t, http.MethodGet, unknown, http.StatusNotFound, recUnknown.Body.Bytes())
}
