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

// TestUpdateProfile_BodySizeLimit proves the profile update stops reading at
// maxWriteBodyBytes (#893). The body is valid JSON carrying an invalid name, so
// the problem's detail tells whether it was read to the end: a body within the
// limit fails field validation, an oversized one fails to decode. Neither
// reaches the (nil) pool.
func TestUpdateProfile_BodySizeLimit(t *testing.T) {
	tests := []struct {
		name       string
		size       int
		wantDetail string
	}{
		{name: "at the limit", size: maxWriteBodyBytes, wantDetail: "one or more fields are invalid"},
		{name: "over the limit", size: maxWriteBodyBytes + 1, wantDetail: "request body must be valid JSON"},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			const prefix, suffix = `{"name":"","padding":"`, `"}`
			body := prefix + strings.Repeat("x", tt.size-len(prefix)-len(suffix)) + suffix
			req := httptest.NewRequest(http.MethodPatch, "/profile", strings.NewReader(body))
			req = req.WithContext(authn.ContextWithClaims(req.Context(), authn.Claims{Sub: "sub-1"}))
			rec := httptest.NewRecorder()
			PublicRouter(nil).ServeHTTP(rec, req)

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
