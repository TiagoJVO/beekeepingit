package main

import (
	"context"
	"encoding/json"
	"net/http"
	"testing"
	"time"

	"github.com/google/uuid"

	"github.com/TiagoJVO/beekeepingit/services/shared/devseed"
)

// A counter change is part of its apiary's history (#642, FR-HIS-1), for the
// owning organization only (FR-TEN-2).
func TestApiaries_HistoryIncludesCounterChanges(t *testing.T) {
	f := newApiariesFixture(t)
	id := uuid.NewString()
	t0 := time.Now().UTC().Add(-time.Hour).Truncate(time.Millisecond)
	f.apply(t, putOp(id, "Norte", 3, t0))
	f.apply(t, counterOp(id, "super", 7, t0.Add(time.Minute)))

	rec := f.do(t, http.MethodGet, "/v1/apiaries/"+id+"/history", nil)
	if rec.Code != http.StatusOK {
		t.Fatalf("history status = %d, body = %s", rec.Code, rec.Body.String())
	}
	var out struct {
		Data []struct {
			EntityType  string     `json:"entity_type"`
			EventKind   string     `json:"event_kind"`
			ActorUserID string     `json:"actor_user_id"`
			OccurredAt  *time.Time `json:"occurred_at"`
			Change      map[string]any
		} `json:"data"`
	}
	if err := json.Unmarshal(rec.Body.Bytes(), &out); err != nil {
		t.Fatalf("decode: %v", err)
	}
	found := false
	for _, e := range out.Data {
		if e.EntityType != "apiary_counter" {
			continue
		}
		found = true
		if e.EventKind != "create" || e.ActorUserID != devseed.UserID ||
			e.OccurredAt == nil || !e.OccurredAt.Equal(t0.Add(time.Minute)) {
			t.Errorf("counter entry = %+v", e)
		}
	}
	if !found {
		t.Fatalf("no apiary_counter entry in %s", rec.Body.String())
	}

	other := callerClaims("sub-other", uuid.NewString(), uuid.NewString(), "admin")
	if rec := f.doAs(t, other, http.MethodGet, "/v1/apiaries/"+id+"/history", nil); rec.Code != http.StatusNotFound {
		t.Fatalf("other organization status = %d, want 404", rec.Code)
	}
}

// A newer change to the same value moves the stored date but writes no history
// row, which would read as an empty update (#642).
func TestApiaries_CounterSameValueWritesNoHistory(t *testing.T) {
	f := newApiariesFixture(t)
	id := uuid.NewString()
	t0 := time.Now().UTC().Add(-time.Hour).Truncate(time.Millisecond)
	f.apply(t, putOp(id, "Norte", 3, t0))
	f.apply(t, counterOp(id, "super", 7, t0.Add(time.Minute)))
	before := len(f.counterAuditLogFor(t, id))

	later := t0.Add(2 * time.Minute)
	if res := f.apply(t, counterOp(id, "super", 7, later)); res.Results[0].Result != "applied" {
		t.Fatalf("result = %s, want applied", res.Results[0].Result)
	}

	if after := len(f.counterAuditLogFor(t, id)); after != before {
		t.Fatalf("counter history rows = %d, want %d", after, before)
	}
	var updatedAt time.Time
	if err := f.pool.QueryRow(context.Background(),
		`SELECT updated_at FROM apiaries.apiary_counters WHERE apiary_id = $1 AND counter_type = 'super'`,
		id).Scan(&updatedAt); err != nil {
		t.Fatalf("read updated_at: %v", err)
	}
	if !updatedAt.Equal(later) {
		t.Fatalf("updated_at = %v, want %v", updatedAt, later)
	}
}
