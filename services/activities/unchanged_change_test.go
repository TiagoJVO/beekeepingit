package main

import (
	"context"
	"net/http"
	"testing"
	"time"

	"github.com/google/uuid"

	"github.com/TiagoJVO/beekeepingit/services/activities/api"
)

// A change sent again once real time has passed the phone's date is no longer
// capped, so it is newer: the row's date moves, and nothing is added to the
// history (#894, FR-HIS-1).
func TestActivitiesSync_UnchangedNewerChangeAddsNoHistory(t *testing.T) {
	apiaryID := uuid.NewString()
	f := newActivitiesFixture(t, apiaryID)

	for _, tc := range []struct {
		entity, table, schema string
		data                  map[string]any
	}{
		{"activity", "activities.activities", "activities",
			map[string]any{"apiary_id": apiaryID, "type": api.TypeGeneric, "occurred_at": "2026-07-16",
				"attributes": map[string]any{"notes": "x"}}},
	} {
		t.Run(tc.entity, func(t *testing.T) {
			id := uuid.NewString()
			start := time.Now().UTC().Add(-time.Hour).Truncate(time.Microsecond)
			send := func(op string, minute int) (at time.Time) {
				t.Helper()
				at = start.Add(time.Duration(minute) * time.Minute)
				m := map[string]any{"op": op, "entity_type": tc.entity, "id": id, "updated_at": at.Format(time.RFC3339Nano)}
				if op != "delete" {
					m["data"] = tc.data
				}
				rec := f.do(t, http.MethodPost, "/internal/sync/apply", map[string]any{"ops": []any{m}})
				if rec.Code != http.StatusOK {
					t.Fatalf("apply status = %d, body = %s", rec.Code, rec.Body.String())
				}
				return at
			}
			check := func(sent time.Time, want int) {
				t.Helper()
				var updatedAt time.Time
				var history int
				if err := f.pool.QueryRow(context.Background(),
					`SELECT updated_at,
					        (SELECT count(*) FROM `+tc.schema+`.audit_log WHERE entity_id = $1)
					      + (SELECT count(*) FROM `+tc.schema+`.sync_conflict_log WHERE entity_id = $1)
					 FROM `+tc.table+` WHERE id = $1`, id).Scan(&updatedAt, &history); err != nil {
					t.Fatalf("read row: %v", err)
				}
				if history != want || !updatedAt.Equal(sent) {
					t.Errorf("history = %d (want %d), updated_at = %v (want %v)", history, want, updatedAt, sent)
				}
			}

			check(send("put", 0), 1)
			check(send("put", 1), 1)
			check(send("delete", 2), 2)
			check(send("delete", 3), 2)
		})
	}
}
