// Package synctime bounds the device dates a sync push carries (sync.md §4.3).
package synctime

import "time"

// Tolerance is how far ahead of the server a device date may be.
const Tolerance = 5 * time.Minute

// Cap returns t, or now+Tolerance when t is later than that. A change is never
// refused for its date (#894): it is applied, dated at most that far ahead.
func Cap(t, now time.Time) time.Time {
	if limit := now.Add(Tolerance); t.After(limit) {
		return limit
	}
	return t
}
