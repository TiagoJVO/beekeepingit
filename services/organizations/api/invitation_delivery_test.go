package api

import (
	"testing"
	"time"

	"github.com/jackc/pgx/v5/pgtype"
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
