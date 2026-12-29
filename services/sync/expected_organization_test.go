package main

// The sync service never resolves from a cache, and refuses a request made for
// another organization (#1124, FR-TEN-2, NFR-SEC-1).

import (
	"context"
	"net/http"
	"net/http/httptest"
	"testing"
	"time"

	"github.com/TiagoJVO/beekeepingit/services/servicetemplate/authn"
	"github.com/TiagoJVO/beekeepingit/services/servicetemplate/authn/authtest"
)

func TestSyncAuthn_ExpectedOrganization(t *testing.T) {
	const orgA, orgB = "a0000000-0000-4000-8000-00000000000a", "b0000000-0000-4000-8000-00000000000b"
	idp := authtest.NewIDP(t)
	m := authtest.NewMemberships(t, "user-1", orgA)
	mw, err := buildSyncAuthnMiddleware(context.Background(), env{
		oidcIssuerURL: idp.Issuer(), oidcAudience: "api", identityURL: m.URL, organizationsURL: m.URL,
	})
	if err != nil {
		t.Fatalf("buildSyncAuthnMiddleware: %v", err)
	}
	var served string
	h := mw(http.HandlerFunc(func(_ http.ResponseWriter, r *http.Request) {
		c, _ := authn.FromContext(r.Context())
		served = c.OrganizationID
	}))
	token := idp.Mint(t, "sub-1", "api")
	call := func(expected string) int {
		req := httptest.NewRequest(http.MethodPost, "/v1/sync/batch", nil)
		req.Header.Set("Authorization", "Bearer "+token)
		if expected != "" {
			req.Header.Set("X-Expected-Organization", expected)
		}
		rec := httptest.NewRecorder()
		h.ServeHTTP(rec, req)
		return rec.Code
	}

	if got := call(orgA); got != http.StatusOK {
		t.Fatalf("status = %d, want 200", got)
	}
	m.Move(orgB)
	time.Sleep(10 * time.Millisecond) // Windows' clock is coarse
	if got := call(orgA); got != http.StatusConflict {
		t.Fatalf("status for the old organization = %d, want 409", got)
	}
	time.Sleep(10 * time.Millisecond)
	if got := call(""); got != http.StatusOK || served != orgB {
		t.Fatalf("status = %d, served as %q, want 200 as %q", got, served, orgB)
	}
}
