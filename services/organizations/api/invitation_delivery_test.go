package api

import (
	"context"
	"testing"
	"time"

	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgconn"
	"github.com/jackc/pgx/v5/pgtype"

	sqlcgen "github.com/TiagoJVO/beekeepingit/services/organizations/store/sqlc/gen"
)

func TestBudgetRetryAfter(t *testing.T) {
	now := time.Date(2026, 1, 1, 12, 0, 0, 0, time.UTC)
	ago := func(d time.Duration) pgtype.Timestamptz {
		return pgtype.Timestamptz{Time: now.Add(-d), Valid: true}
	}
	for name, tc := range map[string]struct {
		oldest pgtype.Timestamptz
		want   time.Duration
	}{
		"no recorded attempt":      {pgtype.Timestamptz{}, time.Hour},
		"on a step":                {ago(20 * time.Minute), 40 * time.Minute},
		"rounded up":               {ago(19 * time.Minute), 45 * time.Minute},
		"about to leave":           {ago(time.Hour - time.Second), 5 * time.Minute},
		"leaving now":              {ago(time.Hour), 5 * time.Minute},
		"stamped ahead of the now": {ago(-time.Minute), time.Hour},
	} {
		if got := budgetRetryAfter(tc.oldest, now); got != tc.want {
			t.Errorf("%s: budgetRetryAfter = %v, want %v", name, got, tc.want)
		}
	}
}

// fixedClockDB answers DatabaseNow with a time no process clock would give.
type fixedClockDB struct{ now time.Time }

func (fixedClockDB) Exec(context.Context, string, ...any) (pgconn.CommandTag, error) {
	return pgconn.CommandTag{}, nil
}

func (fixedClockDB) Query(context.Context, string, ...any) (pgx.Rows, error) { return nil, nil }

func (d fixedClockDB) QueryRow(context.Context, string, ...any) pgx.Row { return d }

func (d fixedClockDB) Scan(dest ...any) error {
	*dest[0].(*pgtype.Timestamptz) = pgtype.Timestamptz{Time: d.now, Valid: true}
	return nil
}

func TestTxNow_IsTheDatabaseClockUnlessOneIsInjected(t *testing.T) {
	db := time.Date(2001, 2, 3, 4, 5, 6, 0, time.UTC)
	q := sqlcgen.New(fixedClockDB{now: db})

	if got, err := (invitationSender{}).txNow(context.Background(), q); err != nil || !got.Equal(db) {
		t.Errorf("txNow = %v, %v; want the database time %v", got, err, db)
	}
	injected := db.Add(time.Hour)
	sender := invitationSender{now: func() time.Time { return injected }}
	if got, err := sender.txNow(context.Background(), q); err != nil || !got.Equal(injected) {
		t.Errorf("txNow = %v, %v; want the injected time %v", got, err, injected)
	}
}
