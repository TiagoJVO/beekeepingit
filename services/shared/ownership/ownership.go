// Package ownership asks another service which of a set of ids belong to the
// caller's organization: a few at a time, and failing as a whole (#318).
package ownership

import (
	"context"
	"sync"
	"time"

	"golang.org/x/sync/errgroup"
)

const (
	// Timeout is the limit for all the lookups of one request together. It is
	// below the sync service's 10 s, so a slow owner fails here first.
	Timeout = 5 * time.Second
	// maxAtOnce bounds the load one request puts on the owning service.
	maxAtOnce = 8
)

// Check calls lookup once per distinct id. The first error cancels the rest and
// is returned: a caller must write nothing when it cannot ask.
func Check(ctx context.Context, ids []string, lookup func(context.Context, string) (bool, error)) (map[string]bool, error) {
	group, ctx := errgroup.WithContext(ctx)
	group.SetLimit(maxAtOnce)
	var mu sync.Mutex
	owned := make(map[string]bool, len(ids))
	seen := make(map[string]bool, len(ids))
	for _, id := range ids {
		if seen[id] {
			continue
		}
		seen[id] = true
		group.Go(func() error {
			if err := ctx.Err(); err != nil {
				return err
			}
			belongs, err := lookup(ctx, id)
			if err != nil {
				return err
			}
			mu.Lock()
			defer mu.Unlock()
			owned[id] = belongs
			return nil
		})
	}
	if err := group.Wait(); err != nil {
		return nil, err
	}
	return owned, nil
}
