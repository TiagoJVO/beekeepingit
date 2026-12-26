package main

import (
	"context"
	"net/http"
	"testing"
	"time"

	"github.com/google/uuid"

	"github.com/TiagoJVO/beekeepingit/services/activities/api"
)

// History written after waiting for a lock is dated when it happened, not when
// its request started, so it is never listed before the change it waited for
// (#979, FR-HIS-1).
func TestActivitiesHistory_IsDatedAfterTheLockWasTaken(t *testing.T) {
	for _, tc := range []struct {
		name, log string
		age       time.Duration // of the change that waits
	}{
		{name: "change", log: "activities.audit_log", age: -time.Minute},
		{name: "conflict", log: "activities.sync_conflict_log", age: -3 * time.Hour},
	} {
		t.Run(tc.name, func(t *testing.T) {
			apiaryID := uuid.NewString()
			f := newActivitiesFixture(t, apiaryID)
			ctx := context.Background()
			id := uuid.NewString()
			put := func(name string, age time.Duration) map[string]any {
				return map[string]any{"ops": []any{map[string]any{
					"op": "put", "entity_type": "activity", "id": id,
					"updated_at": time.Now().UTC().Add(age).Format(time.RFC3339Nano),
					"data": map[string]any{"apiary_id": apiaryID, "type": api.TypeGeneric, "occurred_at": "2026-07-16",
						"attributes": map[string]any{"notes": name}},
				}}}
			}
			if rec := f.do(t, http.MethodPost, "/internal/sync/apply", put("first", -time.Hour)); rec.Code != http.StatusOK {
				t.Fatalf("create status = %d, body = %s", rec.Code, rec.Body.String())
			}

			tx, err := f.pool.Begin(ctx)
			if err != nil {
				t.Fatalf("begin: %v", err)
			}
			defer func() { _ = tx.Rollback(ctx) }()
			if _, err := tx.Exec(ctx, `SELECT 1 FROM activities.activities WHERE id = $1 FOR UPDATE`, id); err != nil {
				t.Fatalf("lock the row: %v", err)
			}
			body, done := put("second", tc.age), make(chan int, 1)
			go func() { done <- f.do(t, http.MethodPost, "/internal/sync/apply", body).Code }()
			for deadline := time.Now().Add(10 * time.Second); ; {
				var waiting int
				if err := f.pool.QueryRow(ctx,
					`SELECT count(*) FROM pg_stat_activity WHERE wait_event_type = 'Lock'`).Scan(&waiting); err != nil {
					t.Fatalf("read activity: %v", err)
				}
				if waiting > 0 {
					break
				}
				if time.Now().After(deadline) {
					t.Fatal("the request never waited for the lock")
				}
				time.Sleep(20 * time.Millisecond)
			}

			// The request is waiting: anything it stamps from here on is later.
			var mark time.Time
			if err := f.pool.QueryRow(ctx, `SELECT clock_timestamp()`).Scan(&mark); err != nil {
				t.Fatalf("read database time: %v", err)
			}
			if err := tx.Commit(ctx); err != nil {
				t.Fatalf("commit: %v", err)
			}
			if code := <-done; code != http.StatusOK {
				t.Fatalf("status = %d", code)
			}

			var after int
			if err := f.pool.QueryRow(ctx,
				`SELECT count(*) FROM `+tc.log+` WHERE entity_id = $1 AND recorded_at >= $2`, id, mark).Scan(&after); err != nil {
				t.Fatalf("read history: %v", err)
			}
			if after != 1 {
				t.Errorf("rows dated after the lock was free = %d, want 1", after)
			}
		})
	}
}
