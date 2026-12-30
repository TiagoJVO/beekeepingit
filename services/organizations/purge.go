package main

import (
	"context"
	"errors"
	"fmt"
	"log/slog"
	"os"
	"time"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgtype"

	sqlcgen "github.com/TiagoJVO/beekeepingit/services/organizations/store/sqlc/gen"
	"github.com/TiagoJVO/beekeepingit/services/servicetemplate/config"
	"github.com/TiagoJVO/beekeepingit/services/shared/dbaccess"
	"github.com/TiagoJVO/beekeepingit/services/shared/orgpurge"
)

const (
	// purgeGrace outlasts the 60s for which a service still takes a member of a
	// deleted organization for one (authn's cache), and any request in flight.
	purgeGrace = 15 * time.Minute
	// deliveryTimesKept is the daily invitation ceiling's window.
	deliveryTimesKept = 24 * time.Hour

	// The jobs of organizations.nightly_runs.
	purgeJob   = "organization-purge"
	compactJob = "powersync-compact"
)

// runNightlyDone records that a nightly job that runs no code of ours finished:
// the last container of charts/powersync's compaction CronJob (#506).
func runNightlyDone(ctx context.Context, args []string) error {
	if len(args) != 1 || args[0] != compactJob {
		return fmt.Errorf("unknown nightly job %q", args)
	}
	dbCfg, err := config.LoadDB()
	if err != nil {
		return fmt.Errorf("load db config: %w", err)
	}
	ctx, cancel := context.WithTimeout(ctx, orgpurge.Timeout)
	defer cancel()
	pool, err := orgpurge.Connect(ctx, dbCfg)
	if err != nil {
		return err
	}
	defer pool.Close()
	return sqlcgen.New(pool).RecordNightlyRun(ctx, args[0])
}

var errMoreWaiting = errors.New("more deletions are waiting than one run erases; they go in the next runs")

// runPurge is this service's end of the nightly purge (#506, history.md §7.1),
// run as its migrator role: "purge list" writes the orders that are due for the
// other services to act on; "purge", which Kubernetes only reaches when all of
// them succeeded, erases this schema's part and closes exactly those orders.
func runPurge(ctx context.Context, args []string) error {
	dbCfg, err := config.LoadDB()
	if err != nil {
		return fmt.Errorf("load db config: %w", err)
	}
	path := os.Getenv("PURGE_ORDERS_FILE")
	switch {
	case path == "":
		return errors.New("config: PURGE_ORDERS_FILE is required")
	case len(args) == 0:
		return closePurges(ctx, dbCfg, path)
	case len(args) == 1 && args[0] == "list":
		return listPurges(ctx, dbCfg, path)
	default:
		return fmt.Errorf("unknown purge arguments %q", args)
	}
}

func listPurges(ctx context.Context, dbCfg dbaccess.Config, path string) error {
	ctx, cancel := context.WithTimeout(ctx, orgpurge.Timeout)
	defer cancel()
	pool, err := orgpurge.Connect(ctx, dbCfg)
	if err != nil {
		return err
	}
	defer pool.Close()
	q := sqlcgen.New(pool)

	now, err := q.DatabaseNow(ctx)
	if err != nil {
		return fmt.Errorf("read database time: %w", err)
	}
	before := func(age time.Duration) pgtype.Timestamptz {
		return pgtype.Timestamptz{Time: now.Time.Add(-age), Valid: true}
	}
	if err := q.PruneDeletedDeliveryTimes(ctx, before(deliveryTimesKept)); err != nil {
		return fmt.Errorf("prune delivery times: %w", err)
	}
	due, err := q.ListDuePurges(ctx, sqlcgen.ListDuePurgesParams{Before: before(purgeGrace), Limit: orgpurge.MaxOrders + 1})
	if err != nil {
		return fmt.Errorf("list due purges: %w", err)
	}
	more := len(due) > orgpurge.MaxOrders
	if more {
		due = due[:orgpurge.MaxOrders]
	}
	ids := make([]uuid.UUID, len(due))
	for i, id := range due {
		ids[i] = id.Bytes
	}
	slog.InfoContext(ctx, "purge orders due", slog.Int("count", len(ids)), slog.Bool("more_waiting", more))
	return orgpurge.WriteOrders(path, ids, more)
}

func closePurges(ctx context.Context, dbCfg dbaccess.Config, path string) error {
	ctx, cancel := context.WithTimeout(ctx, orgpurge.Timeout)
	defer cancel()
	ids, err := orgpurge.ReadOrders(path)
	if err != nil {
		return err
	}
	more, err := orgpurge.MoreWaiting(path)
	if err != nil {
		return err
	}
	pool, err := orgpurge.Connect(ctx, dbCfg)
	if err != nil {
		return err
	}
	defer pool.Close()
	if len(ids) > 0 {
		err = orgpurge.Purge(ctx, pool, dbCfg.SearchPath, ids, "pending_purges",
			func(ctx context.Context, tx pgx.Tx, id uuid.UUID) error {
				return sqlcgen.New(tx).DeletePendingPurge(ctx, pgtype.UUID{Bytes: id, Valid: true})
			})
		if err != nil {
			return err
		}
	}
	if err := sqlcgen.New(pool).RecordNightlyRun(ctx, purgeJob); err != nil {
		return fmt.Errorf("record the run: %w", err)
	}
	slog.InfoContext(ctx, "purge orders closed", slog.Int("count", len(ids)))
	if more {
		return errMoreWaiting
	}
	return nil
}
