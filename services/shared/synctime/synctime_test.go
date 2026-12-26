package synctime_test

import (
	"testing"
	"time"

	"github.com/TiagoJVO/beekeepingit/services/shared/synctime"
)

func TestCap(t *testing.T) {
	now := time.Date(2026, 12, 26, 10, 0, 0, 0, time.UTC)
	limit := now.Add(5 * time.Minute)
	for name, tc := range map[string]struct{ in, want time.Time }{
		"past":            {now.Add(-time.Hour), now.Add(-time.Hour)},
		"just inside":     {limit.Add(-time.Second), limit.Add(-time.Second)},
		"at the limit":    {limit, limit},
		"just outside":    {limit.Add(time.Second), limit},
		"far in the past": {time.Time{}, time.Time{}},
	} {
		if got := synctime.Cap(tc.in, now); !got.Equal(tc.want) {
			t.Errorf("%s: Cap(%v) = %v, want %v", name, tc.in, got, tc.want)
		}
	}
}
