package main

import (
	"context"
	"encoding/json"
	"net/http"
	"testing"
	"time"

	"github.com/google/uuid"

	"github.com/TiagoJVO/beekeepingit/services/activities/api"
)

// A change dated more than 5 minutes ahead is capped, never refused, so a phone
// with a wrong clock cannot win over everyone else's later edits (#894,
// sync.md §4.3).
func TestActivitiesSync_FutureDatesAreCapped(t *testing.T) {
	apiaryID := uuid.NewString()
	f := newActivitiesFixture(t, apiaryID)

	edit := func(op, id, name string, at time.Time) map[string]any {
		m := map[string]any{"op": op, "entity_type": "activity", "id": id, "updated_at": at.Format(time.RFC3339Nano)}
		if op != "delete" {
			m["data"] = map[string]any{"apiary_id": apiaryID, "type": api.TypeGeneric, "occurred_at": "2026-07-16",
				"attributes": map[string]any{"notes": name}}
		}
		return m
	}
	apply := func(ops ...any) []string {
		t.Helper()
		rec := f.do(t, http.MethodPost, "/internal/sync/apply", map[string]any{"ops": ops})
		if rec.Code != http.StatusOK {
			t.Fatalf("apply status = %d, body = %s", rec.Code, rec.Body.String())
		}
		var out struct {
			Results []struct {
				Result string `json:"result"`
			} `json:"results"`
		}
		if err := json.Unmarshal(rec.Body.Bytes(), &out); err != nil {
			t.Fatalf("decode: %v", err)
		}
		results := make([]string, len(out.Results))
		for i, r := range out.Results {
			results[i] = r.Result
		}
		return results
	}
	type row struct {
		name               string
		updatedAt          time.Time
		deletedAt          *time.Time
		history, conflicts int
	}
	read := func(id string) (r row) {
		t.Helper()
		if err := f.pool.QueryRow(context.Background(),
			`SELECT attributes->>'notes', updated_at, deleted_at,
			        (SELECT count(*) FROM activities.audit_log WHERE entity_id = $1),
			        (SELECT count(*) FROM activities.sync_conflict_log WHERE entity_id = $1)
			 FROM activities.activities WHERE id = $1`, id).
			Scan(&r.name, &r.updatedAt, &r.deletedAt, &r.history, &r.conflicts); err != nil {
			t.Fatalf("read row: %v", err)
		}
		return r
	}
	now := func() time.Time { return time.Now().UTC().Truncate(time.Microsecond) }
	assertCapped := func(got, sentAt time.Time) {
		t.Helper()
		if got.Before(sentAt.Add(5*time.Minute)) || got.After(now().Add(5*time.Minute)) {
			t.Fatalf("date = %v, want about 5 minutes after %v", got, sentAt)
		}
	}

	kept, id := uuid.NewString(), uuid.NewString()
	within := now().Add(4*time.Minute + 59*time.Second)
	apply(edit("put", kept, "kept", within))
	if got := read(kept).updatedAt; !got.Equal(within) {
		t.Fatalf("updated_at = %v, want %v kept", got, within)
	}

	sent := now()
	apply(edit("put", id, "wrong clock", sent.Add(time.Hour)))
	assertCapped(read(id).updatedAt, sent)

	// A colleague's edit made 6 minutes later wins.
	if got := apply(edit("put", id, "colleague", now().Add(6*time.Minute))); got[0] != "applied" {
		t.Fatalf("colleague's edit = %s, want applied", got[0])
	}

	// Two edits to one record in one batch: the last one wins.
	apply(edit("put", id, "first", now().Add(time.Hour)), edit("put", id, "second", now().Add(time.Hour)))
	if got := read(id).name; got != "second" {
		t.Fatalf("name = %q, want second", got)
	}

	// The same push sent again writes nothing.
	op := edit("put", id, "sent twice", now().Add(time.Hour))
	apply(op)
	before := read(id)
	if got := apply(op); got[0] != "applied" {
		t.Fatalf("re-send = %s, want applied", got[0])
	}
	after := read(id)
	if after.history != before.history || after.conflicts != before.conflicts || !after.updatedAt.Equal(before.updatedAt) {
		t.Fatalf("re-send changed the record: %+v -> %+v", before, after)
	}

	sent = now()
	apply(edit("delete", id, "", sent.Add(time.Hour)))
	deleted := read(id)
	if deleted.deletedAt == nil {
		t.Fatal("not deleted")
	}
	assertCapped(*deleted.deletedAt, sent)
}
