package api

import (
	"context"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/google/uuid"
)

// upstream is a slow fake owner service that records how it was called.
type upstream struct {
	mu          sync.Mutex
	calls       map[string]int
	active, max int
}

func (u *upstream) serve(t *testing.T, delay time.Duration, status func(id string) int, body string) *httptest.Server {
	t.Helper()
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		id := r.URL.Query().Get("user_id")
		if id == "" {
			id = r.URL.Path[strings.LastIndex(r.URL.Path, "/")+1:]
		}
		u.mu.Lock()
		if u.calls == nil {
			u.calls = map[string]int{}
		}
		u.calls[id]++
		u.active++
		u.max = max(u.max, u.active)
		u.mu.Unlock()
		select {
		case <-time.After(delay):
		case <-r.Context().Done():
		}
		u.mu.Lock()
		u.active--
		u.mu.Unlock()
		w.WriteHeader(status(id))
		_, _ = w.Write([]byte(body))
	}))
	t.Cleanup(srv.Close)
	return srv
}

func ok(string) int { return http.StatusOK }

func shorten(t *testing.T, d time.Duration) {
	t.Helper()
	before := lookupTimeout
	lookupTimeout = d
	t.Cleanup(func() { lookupTimeout = before })
}

// Ownership lookups run a few at a time, and both kinds share one deadline
// (#318).
func TestResolveOwnership_Bounded(t *testing.T) {
	ids := make([]string, 40)
	for i := range ids {
		ids[i] = uuid.NewString()
	}
	var batch Batch
	for i, id := range append(ids, ids[0]) {
		data, _ := json.Marshal(map[string]any{"apiary_id": id, "assignee_id": ids[i%len(ids)]})
		batch.Ops = append(batch.Ops, Op{Op: "put", ID: uuid.NewString(), Data: data})
	}
	resolve := func(t *testing.T, apiaries, others *upstream, delay time.Duration) error {
		t.Helper()
		av, err := NewApiaryVerifier(apiaries.serve(t, delay, ok, "").URL, nil)
		if err != nil {
			t.Fatal(err)
		}
		ov, err := NewMemberVerifier(others.serve(t, delay, ok, `{"organization_id":"org"}`).URL, nil)
		if err != nil {
			t.Fatal(err)
		}
		_, _, err = resolveOwnership(context.Background(), ov, av, "Bearer x", "org", batch)
		return err
	}

	apiaries, others := &upstream{}, &upstream{}
	if err := resolve(t, apiaries, others, 30*time.Millisecond); err != nil {
		t.Fatal(err)
	}
	for _, u := range []*upstream{apiaries, others} {
		if u.max < 2 || u.max > 8 || len(u.calls) != len(ids) {
			t.Errorf("at once = %d (want 2 to 8), ids = %d", u.max, len(u.calls))
		}
		for id, n := range u.calls {
			if n != 1 {
				t.Errorf("calls for %s = %d, want 1", id, n)
			}
		}
	}

	// Each kind alone takes 5 rounds of 100ms; together they do not fit.
	shorten(t, 800*time.Millisecond)
	if err := resolve(t, &upstream{}, &upstream{}, 100*time.Millisecond); err == nil {
		t.Error("the two lookups did not share one deadline")
	}
}
