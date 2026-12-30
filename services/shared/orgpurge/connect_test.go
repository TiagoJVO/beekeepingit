package orgpurge

import (
	"context"
	"errors"
	"fmt"
	"net"
	"testing"
	"time"

	"github.com/jackc/pgx/v5/pgconn"

	"github.com/TiagoJVO/beekeepingit/services/shared/dbaccess"
)

// A server that is not there yet is waited for; one that refuses is not.
func TestRetryable(t *testing.T) {
	// What a name that does not resolve yet really returns.
	ctx, cancel := context.WithTimeout(context.Background(), 30*time.Second)
	defer cancel()
	_, unresolved := dbaccess.Connect(ctx, dbaccess.Config{
		Host: "no-such-host.invalid", User: "u", Database: "d", SSLMode: "disable",
	})
	if unresolved == nil {
		t.Fatal("connected to a name that does not exist")
	}
	wrap := func(err error) error { return fmt.Errorf("dbaccess: ping: %w", err) }
	for name, tc := range map[string]struct {
		err  error
		want bool
	}{
		"unresolved name":   {unresolved, true},
		"DNS error":         {wrap(&net.DNSError{Err: "no such host"}), true},
		"refused":           {wrap(&net.OpError{Op: "dial", Err: errors.New("connection refused")}), true},
		"starting up":       {wrap(&pgconn.PgError{Code: "57P03"}), true},
		"rejected password": {wrap(&pgconn.PgError{Code: "28P01"}), false},
		"anything else":     {errors.New("no"), false},
	} {
		if got := retryable(tc.err); got != tc.want {
			t.Errorf("%s: retryable = %v, want %v (%v)", name, got, tc.want, tc.err)
		}
	}
}
