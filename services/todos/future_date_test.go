package main

import (
	"context"
	"encoding/json"
	"net/http"
	"testing"
	"time"

	"github.com/google/uuid"

	"github.com/TiagoJVO/beekeepingit/services/todos/api"
)

// A change dated more than 5 minutes ahead is capped, never refused, so a phone
// with a wrong clock cannot win over everyone else's later edits (#894,
// sync.md §4.3).
func TestTodosSync_FutureDatesAreCapped(t *testing.T) {
	f := newTodosFixture(t, nil)

	edit := func(op, id, name string, at time.Time) map[string]any {
		m := map[string]any{"op": op, "entity_type": "todo", "id": id, "updated_at": at.Format(time.RFC3339Nano)}
		if op != "delete" {
			m["data"] = map[string]any{"title": name, "priority": api.PriorityMedium, "status": api.StatusOpen}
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
			`SELECT title, updated_at, deleted_at,
			        (SELECT count(*) FROM todos.audit_log WHERE entity_id = $1),
			        (SELECT count(*) FROM todos.sync_conflict_log WHERE entity_id = $1)
			 FROM todos.todos WHERE id = $1`, id).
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

// completed_at is capped with the same instant, and a time the database writes
// differently ("...00.120Z") is not read as a change.
func TestTodosSync_CompletedAtInTheFuture(t *testing.T) {
	f := newTodosFixture(t, nil)
	id := uuid.NewString()
	apply := func(updatedAt time.Time, completedAt string) {
		t.Helper()
		op := todoSyncOp("put", id, updatedAt.Format(time.RFC3339Nano), map[string]any{
			"title": "x", "priority": api.PriorityMedium, "status": api.StatusDone, "completed_at": completedAt,
		})
		rec := f.do(t, http.MethodPost, "/internal/sync/apply", map[string]any{"ops": []any{op}})
		if rec.Code != http.StatusOK {
			t.Fatalf("apply status = %d, body = %s", rec.Code, rec.Body.String())
		}
	}
	stored := func() (completedAt, updatedAt time.Time, history int) {
		t.Helper()
		if err := f.pool.QueryRow(context.Background(),
			`SELECT completed_at, updated_at, (SELECT count(*) FROM todos.audit_log WHERE entity_id = $1)
			 FROM todos.todos WHERE id = $1`, id).Scan(&completedAt, &updatedAt, &history); err != nil {
			t.Fatalf("read todo: %v", err)
		}
		return completedAt, updatedAt, history
	}

	far := time.Now().UTC().Add(time.Hour)
	// A create carries no completed_at: completing is a later change.
	apply(far.Add(-2*time.Hour), "")
	apply(far, far.Format(time.RFC3339Nano))
	completedAt, updatedAt, _ := stored()
	if completedAt.After(time.Now().Add(5*time.Minute)) || !completedAt.Equal(updatedAt) {
		t.Fatalf("completed_at = %v, updated_at = %v, want both capped to the same instant", completedAt, updatedAt)
	}

	past := time.Now().UTC().Add(-time.Hour).Format("2006-01-02T15:04:05") + ".120Z"
	apply(far, past)
	_, updatedAt, history := stored()
	apply(far, past)
	if _, again, rows := stored(); rows != history || !again.Equal(updatedAt) {
		t.Fatalf("re-send changed the todo: history %d -> %d, updated_at %v -> %v", history, rows, updatedAt, again)
	}
}
