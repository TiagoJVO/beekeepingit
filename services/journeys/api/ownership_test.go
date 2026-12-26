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

func planBatch(ids []string) Batch {
	var b Batch
	for _, id := range ids {
		data, _ := json.Marshal(map[string]any{"journey_id": uuid.NewString(), "apiary_id": id})
		b.Ops = append(b.Ops, Op{Op: "put", EntityType: entityTypeJourneyPlanItem, ID: uuid.NewString(), Data: data})
	}
	return b
}

// Ownership lookups run a few at a time and give up together (#318).
func TestResolveApiaryOwnership_Bounded(t *testing.T) {
	ids := make([]string, 40)
	for i := range ids {
		ids[i] = uuid.NewString()
	}
	batch := planBatch(append(ids, ids[0], ids[1]))
	resolve := func(t *testing.T, delay time.Duration, status func(string) int) (*upstream, map[string]bool, error) {
		t.Helper()
		u := &upstream{}
		v, err := NewApiaryVerifier(u.serve(t, delay, status, "").URL, nil)
		if err != nil {
			t.Fatal(err)
		}
		owned, err := resolveApiaryOwnership(context.Background(), v, "Bearer x", batch)
		return u, owned, err
	}

	u, owned, err := resolve(t, 30*time.Millisecond, ok)
	if err != nil || len(owned) != len(ids) {
		t.Fatalf("owned = %d, err = %v", len(owned), err)
	}
	if u.max < 2 || u.max > 8 {
		t.Errorf("calls at once = %d, want 2 to 8", u.max)
	}
	for id, n := range u.calls {
		if n != 1 {
			t.Errorf("calls for %s = %d, want 1", id, n)
		}
	}

	if _, _, err := resolve(t, time.Millisecond, func(id string) int {
		if id == ids[3] {
			return http.StatusBadGateway
		}
		return http.StatusOK
	}); err == nil {
		t.Error("one failed lookup did not fail the request")
	}

	shorten(t, 100*time.Millisecond)
	start := time.Now()
	if _, _, err := resolve(t, time.Minute, ok); err == nil {
		t.Error("a hanging upstream did not fail the request")
	}
	if took := time.Since(start); took > 2*time.Second {
		t.Errorf("took %v, want about the limit", took)
	}
}
