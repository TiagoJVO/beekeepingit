package api

// The ownership lookup names the organization this service resolved, so a
// journeys service that still remembers another asks again (#1124, FR-TEN-2).

import (
	"context"
	"errors"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"

	"github.com/TiagoJVO/beekeepingit/services/servicetemplate/authn"
	"github.com/TiagoJVO/beekeepingit/services/servicetemplate/authn/authtest"
)

func TestJourneyVerifier_NamesTheCallersOrganization(t *testing.T) {
	const orgA, orgB = "a0000000-0000-4000-8000-00000000000a", "b0000000-0000-4000-8000-00000000000b"
	owners := map[string]string{"of-a": orgA, "of-b": orgB}
	m := authtest.NewMemberships(t, "user-1", orgA)
	// The owning service: the real resolver in front of an ownership read.
	owner := httptest.NewServer(m.Middleware(t, "sub-1")(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		claims, _ := authn.FromContext(r.Context())
		id := r.URL.Path[strings.LastIndex(r.URL.Path, "/")+1:]
		if owners[id] != claims.OrganizationID {
			w.WriteHeader(http.StatusNotFound)
		}
	})))
	t.Cleanup(owner.Close)
	verifier, err := NewJourneyVerifier(owner.URL, owner.Client())
	if err != nil {
		t.Fatalf("NewJourneyVerifier: %v", err)
	}
	as := func(org string) context.Context {
		return authn.ContextWithClaims(context.Background(), authn.Claims{Sub: "sub-1", OrganizationID: org})
	}
	check := func(callerOrg, id string, want bool) {
		t.Helper()
		got, err := verifier.BelongsToOrg(as(callerOrg), "Bearer t", id)
		if err != nil || got != want {
			t.Fatalf("BelongsToOrg(%s as %s) = %v, %v, want %v", id, callerOrg, got, err, want)
		}
	}

	check(orgA, "of-a", true) // warms the owner's cache
	m.Move(orgB)
	check(orgB, "of-b", true)
	check(orgB, "of-a", false)
	// The caller is the one behind: unavailable, so the change stays queued.
	if _, err := verifier.BelongsToOrg(as(orgA), "Bearer t", "of-a"); !errors.Is(err, ErrJourneyUnavailable) {
		t.Fatalf("err = %v, want ErrJourneyUnavailable", err)
	}
}
