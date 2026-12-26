package api

import (
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"

	"github.com/TiagoJVO/beekeepingit/services/servicetemplate/authn"
	"github.com/TiagoJVO/beekeepingit/services/servicetemplate/problem"
)

// TestApiaryWrites_BodySizeLimit proves the REST create and update stop reading
// at maxWriteBodyBytes (#893). The body is valid JSON carrying an invalid name,
// so the problem's detail tells whether it was read to the end: a body within
// the limit fails field validation, an oversized one fails to decode. Neither
// reaches the (nil) pool.
func TestApiaryWrites_BodySizeLimit(t *testing.T) {
	const apiaryID = "a0000000-0000-7000-8000-000000000001"
	routes := []struct {
		name, method, path string
	}{
		{name: "create", method: http.MethodPost, path: "/"},
		{name: "update", method: http.MethodPatch, path: "/" + apiaryID},
	}
	sizes := []struct {
		name       string
		size       int
		wantDetail string
	}{
		{name: "at the limit", size: maxWriteBodyBytes, wantDetail: "one or more fields are invalid"},
		{name: "over the limit", size: maxWriteBodyBytes + 1, wantDetail: "request body must be valid JSON"},
	}

	for _, route := range routes {
		for _, tt := range sizes {
			t.Run(route.name+" "+tt.name, func(t *testing.T) {
				const prefix, suffix = `{"name":"","padding":"`, `"}`
				body := prefix + strings.Repeat("x", tt.size-len(prefix)-len(suffix)) + suffix
				req := httptest.NewRequest(route.method, route.path, strings.NewReader(body))
				req = req.WithContext(authn.ContextWithClaims(req.Context(), authn.Claims{
					UserID:         "a0000000-0000-7000-8000-000000000002",
					OrganizationID: "a0000000-0000-7000-8000-000000000003",
				}))
				rec := httptest.NewRecorder()
				Router(nil).ServeHTTP(rec, req)

				if rec.Code != http.StatusUnprocessableEntity {
					t.Fatalf("status = %d, want 422, body = %s", rec.Code, rec.Body.String())
				}
				var p problem.Problem
				if err := json.Unmarshal(rec.Body.Bytes(), &p); err != nil {
					t.Fatalf("decode problem: %v", err)
				}
				if p.Detail != tt.wantDetail {
					t.Errorf("detail = %q, want %q", p.Detail, tt.wantDetail)
				}
			})
		}
	}
}
