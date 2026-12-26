package main

import (
	"context"
	"net/http"
	"testing"
	"time"

	"github.com/google/uuid"

	"github.com/TiagoJVO/beekeepingit/services/todos/api"
)

// A change sent again once real time has passed the phone's date is no longer
// capped, so it is newer: the row's date moves, and nothing is added to the
// history (#894, FR-HIS-1).
func TestTodosSync_UnchangedNewerChangeAddsNoHistory(t *testing.T) {
	f := newTodosFixture(t, nil)

	for _, tc := range []struct {
		entity, table, schema string
		data                  map[string]any
	}{
		{"todo", "todos.todos", "todos",
			map[string]any{"title": "x", "priority": api.PriorityMedium, "status": api.StatusOpen}},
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

// "Complete" sent twice from a phone more than 5 minutes ahead: completed_at is
// capped anew each time, and the second push still adds nothing (#894).
func TestTodosSync_CompletingTwiceFromAFastClockAddsOneRow(t *testing.T) {
	f := newTodosFixture(t, nil)
	id := uuid.NewString()
	apply := func(op string, at time.Time, data map[string]any) {
		t.Helper()
		body := map[string]any{"ops": []any{todoSyncOp(op, id, at.Format(time.RFC3339Nano), data)}}
		if rec := f.do(t, http.MethodPost, "/internal/sync/apply", body); rec.Code != http.StatusOK {
			t.Fatalf("apply status = %d, body = %s", rec.Code, rec.Body.String())
		}
	}
	apply("put", time.Now().UTC().Add(-time.Hour), map[string]any{
		"title": "x", "priority": api.PriorityMedium, "status": api.StatusOpen,
	})

	far := time.Now().UTC().Add(time.Hour)
	done := map[string]any{"status": api.StatusDone, "completed_at": far.Format(time.RFC3339Nano)}
	apply("patch", far, done)
	apply("patch", far, done)

	var rows int
	if err := f.pool.QueryRow(context.Background(),
		`SELECT count(*) FROM todos.audit_log WHERE entity_id = $1 AND change_type = 'update'`, id).Scan(&rows); err != nil {
		t.Fatalf("count history: %v", err)
	}
	if rows != 1 {
		t.Fatalf("update rows = %d, want 1", rows)
	}
}
