package authtest

import (
	"bytes"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"strings"
	"sync"
	"sync/atomic"
	"testing"

	"github.com/google/uuid"

	"github.com/TiagoJVO/beekeepingit/services/servicetemplate/authn"
)

// Memberships stands in for identity and organizations behind the real org
// resolver: one user, whose organization a test can change.
type Memberships struct {
	URL    string
	userID string

	mu   sync.Mutex
	org  string
	hits atomic.Int32
}

// NewMemberships starts the stand-in with userID a member of orgID.
func NewMemberships(t *testing.T, userID, orgID string) *Memberships {
	t.Helper()
	m := &Memberships{userID: userID, org: orgID}
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if strings.HasPrefix(r.URL.Path, "/internal/users/") {
			_ = json.NewEncoder(w).Encode(map[string]string{"user_id": m.userID})
			return
		}
		m.hits.Add(1)
		m.mu.Lock()
		defer m.mu.Unlock()
		if m.org == "" {
			w.WriteHeader(http.StatusNotFound)
			return
		}
		_ = json.NewEncoder(w).Encode(map[string]string{"organization_id": m.org, "role": "user"})
	}))
	t.Cleanup(srv.Close)
	m.URL = srv.URL
	return m
}

// Move puts the user in orgID; "" removes the membership.
func (m *Memberships) Move(orgID string) {
	m.mu.Lock()
	defer m.mu.Unlock()
	m.org = orgID
}

// Lookups counts the membership lookups so far.
func (m *Memberships) Lookups() int { return int(m.hits.Load()) }

// Middleware is the real org resolver, with a cache of its own, for a caller
// already authenticated as sub.
func (m *Memberships) Middleware(t *testing.T, sub string) func(http.Handler) http.Handler {
	t.Helper()
	resolve, err := authn.NewOrgResolver(authn.ResolveConfig{IdentityBaseURL: m.URL, OrganizationsBaseURL: m.URL})
	if err != nil {
		t.Fatalf("authtest: NewOrgResolver: %v", err)
	}
	return func(next http.Handler) http.Handler {
		resolved := resolve(next)
		return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			ctx := authn.ContextWithClaims(r.Context(), authn.Claims{Sub: sub})
			resolved.ServeHTTP(w, r.WithContext(ctx))
		})
	}
}

// OwnerSync is an owning service's internal sync router and how to read what it
// saved.
type OwnerSync struct {
	Router http.Handler
	// Batch is a valid upload that creates the record id.
	Batch func(id string) any
	// SavedIn returns the organization of record id, or "" when it was not saved.
	SavedIn func(id string) string
}

// AssertExpectedOrganization checks an owning service against a move while it
// still remembers the old organization (#1124).
func AssertExpectedOrganization(t *testing.T, sub, userID, orgA string, o OwnerSync) {
	t.Helper()
	const orgB = "b0000000-0000-4000-8000-00000000000b"
	m := NewMemberships(t, userID, orgA)
	h := m.Middleware(t, sub)(o.Router)
	post := func(path, expected, id string) *httptest.ResponseRecorder {
		body, err := json.Marshal(o.Batch(id))
		if err != nil {
			t.Fatalf("marshal batch: %v", err)
		}
		req := httptest.NewRequest(http.MethodPost, path, bytes.NewReader(body))
		req.Header.Set("Content-Type", "application/json")
		if expected != "" {
			req.Header.Set("X-Expected-Organization", expected)
		}
		rec := httptest.NewRecorder()
		h.ServeHTTP(rec, req)
		return rec
	}
	accept := func(expected, wantOrg string) {
		t.Helper()
		id := uuid.NewString()
		for _, path := range []string{"/validate", "/apply"} {
			if rec := post(path, expected, id); rec.Code != http.StatusOK {
				t.Fatalf("%s for %q = %d %s, want 200", path, expected, rec.Code, rec.Body.String())
			}
		}
		if got := o.SavedIn(id); got != wantOrg {
			t.Fatalf("saved in %q, want %q", got, wantOrg)
		}
	}
	refuse := func(expected string) {
		t.Helper()
		id := uuid.NewString()
		for _, path := range []string{"/validate", "/apply"} {
			rec := post(path, expected, id)
			if rec.Code != http.StatusConflict || !strings.Contains(rec.Body.String(), `"organization.mismatch"`) {
				t.Fatalf("%s for %q = %d %s, want 409 organization.mismatch", path, expected, rec.Code, rec.Body.String())
			}
		}
		if got := o.SavedIn(id); got != "" {
			t.Fatalf("saved in %q, want nothing saved", got)
		}
	}

	accept(orgA, orgA)
	m.Move(orgB)
	// The resolver still remembers orgA: it asks again instead of refusing.
	accept(orgB, orgB)
	// Made before the move: refused, saved in neither.
	refuse(orgA)
	// An app that names no organization is served as before.
	accept("", orgB)
}
