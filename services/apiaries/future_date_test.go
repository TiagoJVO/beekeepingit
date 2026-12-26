package main

import (
	"context"
	"encoding/json"
	"testing"
	"time"

	"github.com/google/uuid"

	"github.com/TiagoJVO/beekeepingit/services/apiaries/api"
)

// A change dated more than 5 minutes ahead is capped, never refused, so a phone
// with a wrong clock cannot win over everyone else's later edits (#894,
// sync.md §4.3).
func TestApiariesSync_FutureDatesAreCapped(t *testing.T) {
	f := newApiariesFixture(t)
	now := func() time.Time { return time.Now().UTC().Truncate(time.Microsecond) }
	date := func(query, id string) (at time.Time) {
		t.Helper()
		if err := f.pool.QueryRow(context.Background(), query, id).Scan(&at); err != nil {
			t.Fatalf("read date: %v", err)
		}
		return at
	}
	history := func(id string) (n int) {
		t.Helper()
		if err := f.pool.QueryRow(context.Background(),
			`SELECT (SELECT count(*) FROM apiaries.audit_log WHERE entity_id = $1)
			      + (SELECT count(*) FROM apiaries.sync_conflict_log WHERE entity_id = $1)`, id).Scan(&n); err != nil {
			t.Fatalf("count history: %v", err)
		}
		return n
	}
	assertCapped := func(got, sentAt time.Time) {
		t.Helper()
		if got.Before(sentAt.Add(5*time.Minute)) || got.After(now().Add(5*time.Minute)) {
			t.Fatalf("date = %v, want about 5 minutes after %v", got, sentAt)
		}
	}
	const apiaryDate = `SELECT updated_at FROM apiaries.apiaries WHERE id = $1`

	kept, id := uuid.NewString(), uuid.NewString()
	within := now().Add(4*time.Minute + 59*time.Second)
	f.apply(t, putOp(kept, "kept", 1, within))
	if got := date(apiaryDate, kept); !got.Equal(within) {
		t.Fatalf("updated_at = %v, want %v kept", got, within)
	}

	sent := now()
	f.apply(t, putOp(id, "wrong clock", 1, sent.Add(time.Hour)))
	assertCapped(date(apiaryDate, id), sent)

	// A colleague's edit made 6 minutes later wins.
	if got := f.apply(t, patchNotes(id, "colleague", now().Add(6*time.Minute))); got.Results[0].Result != "applied" {
		t.Fatalf("colleague's edit = %s, want applied", got.Results[0].Result)
	}

	// Two edits to one record in one batch: the last one wins.
	f.apply(t, patchNotes(id, "first", now().Add(time.Hour)), patchNotes(id, "second", now().Add(time.Hour)))
	if got := f.getApiary(t, id); got.Notes == nil || *got.Notes != "second" {
		t.Fatalf("notes = %v, want second", got.Notes)
	}

	// The same push sent again writes nothing, even with coordinates the
	// database keeps with fewer decimals.
	resend := func(op api.Op, entityID, dateQuery string) {
		t.Helper()
		f.apply(t, op)
		rows, at := history(entityID), date(dateQuery, entityID)
		if got := f.apply(t, op); got.Results[0].Result != "applied" {
			t.Fatalf("re-send = %s, want applied", got.Results[0].Result)
		}
		if again, atAgain := history(entityID), date(dateQuery, entityID); again != rows || !atAgain.Equal(at) {
			t.Fatalf("re-send changed %s: history %d -> %d, date %v -> %v", op.EntityType, rows, again, at, atAgain)
		}
	}
	resend(patchLocation(id, -8.612345678912, 41.123456789123, now().Add(time.Hour)), id, apiaryDate)
	resend(patchHive(id, 9, now().Add(time.Hour)), id, apiaryDate)

	const counterDate = `SELECT updated_at FROM apiaries.apiary_counters WHERE apiary_id = $1 AND counter_type = 'super'`
	sent = now()
	resend(counterOp(id, "super", 4, sent.Add(time.Hour)), id, counterDate)
	assertCapped(date(counterDate, id), sent)

	declaration := uuid.NewString()
	const declarationDate = `SELECT updated_at FROM apiaries.stock_declarations WHERE id = $1`
	f.apply(t, putDeclaration(declaration, "PT-1", "2026-09-12", 3, now().Add(-time.Hour)))
	sent = now()
	data, _ := json.Marshal(map[string]any{"notes": "filed"})
	resend(api.Op{Op: "patch", EntityType: "stock_declaration", ID: declaration, Data: data, UpdatedAt: sent.Add(time.Hour)},
		declaration, declarationDate)
	assertCapped(date(declarationDate, declaration), sent)

	sent = now()
	resend(deleteDeclaration(declaration, sent.Add(time.Hour)), declaration, declarationDate)
	assertCapped(date(`SELECT deleted_at FROM apiaries.stock_declarations WHERE id = $1`, declaration), sent)
}
