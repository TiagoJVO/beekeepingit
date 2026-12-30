// Package orgpurge erases deleted organizations' rows from a service's own
// schema, history included (#506, history.md §7.1). It runs in the nightly
// purge Job as the schema's migrator role, never in a serving process: no
// runtime role can delete history.
//
// The Job's containers share one file, the ids to erase, one per line: the
// organizations service writes it, every service deletes by it, and
// organizations closes the orders once all of them have.
package orgpurge

import (
	"bufio"
	"context"
	"errors"
	"fmt"
	"io/fs"
	"log/slog"
	"net"
	"os"
	"strings"
	"time"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgconn"
	"github.com/jackc/pgx/v5/pgxpool"

	"github.com/TiagoJVO/beekeepingit/services/shared/dbaccess"
)

const (
	// MaxOrders is the most organizations one run erases. Every service holds
	// to it, not only the one that writes the file.
	MaxOrders = 20

	// Timeout bounds one command, under the Job's activeDeadlineSeconds.
	Timeout = 10 * time.Minute

	// moreSuffix names the file that says orders were left for the next run.
	moreSuffix = ".more"

	connectWait  = 2 * time.Minute
	connectRetry = 2 * time.Second
)

// WriteOrders writes the ids to erase, and the marker when more are waiting.
func WriteOrders(path string, ids []uuid.UUID, more bool) error {
	var b strings.Builder
	for _, id := range ids {
		b.WriteString(id.String() + "\n")
	}
	if more {
		if err := os.WriteFile(path+moreSuffix, nil, 0o600); err != nil {
			return fmt.Errorf("orgpurge: write marker: %w", err)
		}
	}
	// Renamed into place, so that a half-written list is never read.
	if err := os.WriteFile(path+".tmp", []byte(b.String()), 0o600); err != nil {
		return fmt.Errorf("orgpurge: write orders: %w", err)
	}
	if err := os.Rename(path+".tmp", path); err != nil {
		return fmt.Errorf("orgpurge: write orders: %w", err)
	}
	return nil
}

// ReadOrders reads the ids to erase. Anything but canonical UUIDs, at most
// MaxOrders of them, is refused whole. An empty file means nothing to do.
func ReadOrders(path string) ([]uuid.UUID, error) {
	f, err := os.Open(path)
	if err != nil {
		return nil, fmt.Errorf("orgpurge: read orders: %w", err)
	}
	defer f.Close() //nolint:errcheck // read only
	var ids []uuid.UUID
	lines := bufio.NewScanner(f)
	for lines.Scan() {
		id, err := uuid.Parse(lines.Text())
		// Parse also takes urn:, braces and no hyphens.
		if err != nil || !strings.EqualFold(id.String(), lines.Text()) {
			return nil, fmt.Errorf("orgpurge: line %d is not a UUID", len(ids)+1)
		}
		ids = append(ids, id)
		if len(ids) > MaxOrders {
			return nil, fmt.Errorf("orgpurge: more than %d orders, nothing is deleted", MaxOrders)
		}
	}
	if err := lines.Err(); err != nil {
		return nil, fmt.Errorf("orgpurge: read orders: %w", err)
	}
	return ids, nil
}

// MoreWaiting reports whether the run that wrote path left orders behind.
func MoreWaiting(path string) (bool, error) {
	_, err := os.Stat(path + moreSuffix)
	if errors.Is(err, fs.ErrNotExist) {
		return false, nil
	}
	if err != nil {
		return false, fmt.Errorf("orgpurge: read marker: %w", err)
	}
	return true, nil
}

// Connect is dbaccess.Connect that waits for a server it cannot reach yet: a
// new pod may run before its network rules do.
func Connect(ctx context.Context, cfg dbaccess.Config) (*pgxpool.Pool, error) {
	if cfg.SearchPath == "" {
		return nil, errors.New("orgpurge: DB_SEARCH_PATH must name the service's schema")
	}
	deadline := time.Now().Add(connectWait)
	for {
		pool, err := dbaccess.Connect(ctx, cfg)
		if err == nil || !retryable(err) || time.Now().After(deadline) {
			return pool, err
		}
		select {
		case <-ctx.Done():
			return nil, err
		case <-time.After(connectRetry):
		}
	}
}

// retryable says whether the server may only not be there yet: no route, no
// name, or starting up (57P03, cannot_connect_now).
func retryable(err error) bool {
	var (
		opErr  *net.OpError
		dnsErr *net.DNSError
		pgErr  *pgconn.PgError
	)
	return errors.As(err, &opErr) || errors.As(err, &dnsErr) || (errors.As(err, &pgErr) && pgErr.Code == "57P03")
}

// Tables returns the tables of schema that have an organization_id column, read
// from the catalog so that a new one is erased without being listed here.
// pg_catalog, not information_schema, which hides what the role may not touch.
func Tables(ctx context.Context, pool *pgxpool.Pool, schema string) ([]string, error) {
	rows, err := pool.Query(ctx, `
		SELECT c.relname
		FROM pg_catalog.pg_class c
		JOIN pg_catalog.pg_namespace n ON n.oid = c.relnamespace
		JOIN pg_catalog.pg_attribute a ON a.attrelid = c.oid
		WHERE n.nspname = $1 AND c.relkind IN ('r', 'p') AND NOT c.relispartition
		  AND a.attname = 'organization_id' AND NOT a.attisdropped
		ORDER BY c.relname`, schema)
	if err != nil {
		return nil, fmt.Errorf("orgpurge: list tables: %w", err)
	}
	return pgx.CollectRows(rows, pgx.RowTo[string])
}

// Purge erases each organization from every table of schema that has an
// organization_id, but skip, in one transaction per organization; then, when
// given, runs in that same transaction. One that fails does not stop the rest.
func Purge(ctx context.Context, pool *pgxpool.Pool, schema string, ids []uuid.UUID, skip string,
	then func(context.Context, pgx.Tx, uuid.UUID) error,
) error {
	all, err := Tables(ctx, pool, schema)
	if err != nil {
		return err
	}
	// A wrong schema would otherwise erase nothing and let the order close.
	if len(all) == 0 {
		return fmt.Errorf("orgpurge: schema %q has no table with an organization_id", schema)
	}
	var tables []string
	for _, t := range all {
		if t != skip {
			tables = append(tables, t)
		}
	}
	statement := deleteStatement(schema, tables)

	var failed []error
	for _, id := range ids {
		counts := make([]int64, len(tables))
		err := pgx.BeginFunc(ctx, pool, func(tx pgx.Tx) error {
			into := make([]any, len(counts))
			for i := range counts {
				into[i] = &counts[i]
			}
			if err := tx.QueryRow(ctx, statement, id.String()).Scan(into...); err != nil {
				return err
			}
			if then != nil {
				return then(ctx, tx, id)
			}
			return nil
		})
		if err != nil {
			failed = append(failed, fmt.Errorf("orgpurge: %s: %w", id, err))
			continue
		}
		rows := make([]any, 0, len(tables))
		for i, t := range tables {
			rows = append(rows, slog.Int64(t, counts[i]))
		}
		slog.InfoContext(ctx, "organization purged", slog.String("schema", schema),
			slog.String("organization_id", id.String()), slog.Group("deleted", rows...))
	}
	return errors.Join(failed...)
}

// deleteStatement deletes from all the tables in one statement, so that foreign
// keys between them are checked when all the rows are gone, in any order.
func deleteStatement(schema string, tables []string) string {
	deletes := make([]string, len(tables))
	counts := make([]string, len(tables))
	for i, t := range tables {
		deletes[i] = fmt.Sprintf("d%d AS (DELETE FROM %s WHERE organization_id = $1 RETURNING 1)",
			i, pgx.Identifier{schema, t}.Sanitize())
		counts[i] = fmt.Sprintf("(SELECT count(*) FROM d%d)", i)
	}
	return "WITH " + strings.Join(deletes, ", ") + " SELECT " + strings.Join(counts, ", ")
}

// Run is the purge command of a service that only holds an organization's data:
// erase what the file at path lists.
func Run(ctx context.Context, cfg dbaccess.Config, path string) error {
	ctx, cancel := context.WithTimeout(ctx, Timeout)
	defer cancel()
	ids, err := ReadOrders(path)
	if err != nil {
		return err
	}
	slog.InfoContext(ctx, "purge orders", slog.String("schema", cfg.SearchPath), slog.Int("count", len(ids)))
	if len(ids) == 0 {
		return nil
	}
	pool, err := Connect(ctx, cfg)
	if err != nil {
		return err
	}
	defer pool.Close()
	return Purge(ctx, pool, cfg.SearchPath, ids, "", nil)
}
