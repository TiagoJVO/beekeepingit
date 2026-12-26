package api

import (
	"context"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"

	"github.com/go-chi/chi/v5"
	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgtype"

	sqlcgen "github.com/TiagoJVO/beekeepingit/services/organizations/store/sqlc/gen"
	"github.com/TiagoJVO/beekeepingit/services/servicetemplate/authn"
	"github.com/TiagoJVO/beekeepingit/services/servicetemplate/problem"
)

const (
	bodyLimitOrgID  = "b0000000-0000-7000-8000-000000000893"
	bodyLimitUserID = "a0000000-0000-7000-8000-000000000893"
)

// adminMembershipDB answers the caller's active-membership lookup with an admin
// row in bodyLimitOrgID. Any other database call panics on the nil DBTX: the
// requests below must be refused before one is made.
type adminMembershipDB struct{ sqlcgen.DBTX }

func (adminMembershipDB) QueryRow(context.Context, string, ...any) pgx.Row {
	return adminMembershipRow{}
}

type adminMembershipRow struct{}

func (adminMembershipRow) Scan(dest ...any) error {
	for i, value := range []string{bodyLimitUserID, bodyLimitOrgID, bodyLimitUserID, "admin", "active"} {
		switch d := dest[i].(type) {
		case *pgtype.UUID:
			if err := d.Scan(value); err != nil {
				return err
			}
		case *string:
			*d = value
		}
	}
	return nil
}

type knownUserResolver struct{ UserResolver }

func (knownUserResolver) Resolve(context.Context, string, string) (ResolvedUser, error) {
	return ResolvedUser{UserID: bodyLimitUserID}, nil
}

// TestOrganizationWrites_BodySizeLimit proves every write that takes a body
// stops reading at maxWriteBodyBytes (#893). The body is valid JSON carrying
// invalid fields, so the problem's detail tells whether it was read to the end:
// a body within the limit fails field validation, an oversized one fails to
// decode.
func TestOrganizationWrites_BodySizeLimit(t *testing.T) {
	q := sqlcgen.New(adminMembershipDB{})
	resolver := knownUserResolver{}
	router := chi.NewRouter()
	router.Post("/organizations", createOrganization(nil, q, resolver))
	router.Patch("/organizations/{orgId}", updateOrganization(nil, q, resolver))
	registerMemberAndInvitationRoutes(router, nil, q, resolver, invitationSender{})

	orgPath := "/organizations/" + bodyLimitOrgID
	routes := []struct {
		name, method, path string
	}{
		{name: "create organization", method: http.MethodPost, path: "/organizations"},
		{name: "update organization", method: http.MethodPatch, path: orgPath},
		{name: "create invitation", method: http.MethodPost, path: orgPath + "/invitations"},
		{name: "change member role", method: http.MethodPatch, path: orgPath + "/members/" + bodyLimitUserID},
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
				const prefix, suffix = `{"name":"","email":"","role":"owner","padding":"`, `"}`
				body := prefix + strings.Repeat("x", tt.size-len(prefix)-len(suffix)) + suffix
				req := httptest.NewRequest(route.method, route.path, strings.NewReader(body))
				req = req.WithContext(authn.ContextWithClaims(req.Context(), authn.Claims{
					Sub: "sub-1", EmailVerified: true,
				}))
				rec := httptest.NewRecorder()
				router.ServeHTTP(rec, req)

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
