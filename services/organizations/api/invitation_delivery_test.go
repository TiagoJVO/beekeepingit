package api

import (
	"bytes"
	"context"
	"crypto/tls"
	"crypto/x509"
	"errors"
	"fmt"
	"io"
	"log/slog"
	"net"
	"os"
	"strings"
	"testing"
	"time"

	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgconn"
	"github.com/jackc/pgx/v5/pgtype"

	sqlcgen "github.com/TiagoJVO/beekeepingit/services/organizations/store/sqlc/gen"
	"github.com/TiagoJVO/beekeepingit/services/shared/mail"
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

// Only a refusal of the recipient or of the message is the admin's to fix (#417). A refused
// login or sender is a fault of the relay setup.
func TestClassifySendError(t *testing.T) {
	for name, tc := range map[string]struct {
		err  error
		want string
	}{
		"login refused":       {&mail.StepError{Step: "AUTH", Code: 535}, failureUnavailable},
		"sender refused":      {&mail.StepError{Step: "MAIL FROM", Code: 550}, failureUnavailable},
		"TLS refused":         {&mail.StepError{Step: "STARTTLS", Code: 554}, failureUnavailable},
		"address refused":     {&mail.StepError{Step: "RCPT TO", Code: 550}, failureRejected},
		"message refused":     {&mail.StepError{Step: "DATA", Code: 554}, failureRejected},
		"temporary refusal":   {&mail.StepError{Step: "RCPT TO", Code: 451}, failureUnavailable},
		"no connection":       {errors.New("dial tcp: refused"), failureUnavailable},
		"no relay":            {mail.ErrNotConfigured, failureNotConfigured},
		"injected line break": {mail.ErrInvalidHeader, failureRejected},
	} {
		if got := classifySendError(tc.err); got != tc.want {
			t.Errorf("%s: classifySendError = %q, want %q", name, got, tc.want)
		}
	}
}

// emptyRowDB answers every query with a row of zero values.
type emptyRowDB struct{ fixedClockDB }

func (d emptyRowDB) QueryRow(context.Context, string, ...any) pgx.Row { return d }
func (emptyRowDB) Scan(...any) error                                  { return nil }

type failingMailer struct{ err error }

func (f failingMailer) Send(context.Context, mail.Message) error { return f.err }

// attemptLog is what one attempt that fails with sendErr writes to the log.
func attemptLog(t *testing.T, sendErr error) string {
	t.Helper()
	var logged bytes.Buffer
	previous := slog.Default()
	slog.SetDefault(slog.New(slog.NewTextHandler(&logged, nil)))
	defer slog.SetDefault(previous)

	sender := invitationSender{
		mailer:     failingMailer{sendErr},
		appBaseURL: "https://app.test",
		q:          sqlcgen.New(emptyRowDB{}),
	}
	_, reason := sender.attempt(context.Background(), "", invitationRow{Email: "invitee@example.com"})
	if reason != failureUnavailable {
		t.Errorf("reason = %q, want %q", reason, failureUnavailable)
	}
	if strings.Contains(logged.String(), "invitee@example.com") {
		t.Errorf("log %q names the recipient", logged.String())
	}
	return logged.String()
}

// The admin's code is coarse on purpose; the log says which step the relay refused.
func TestAttempt_LogsTheFailedStepAndCode(t *testing.T) {
	logged := attemptLog(t, &mail.StepError{Step: "AUTH", Code: 535})
	for _, want := range []string{"step=AUTH", "code=535"} {
		if !strings.Contains(logged, want) {
			t.Errorf("log %q does not contain %q", logged, want)
		}
	}
}

// A relay that cannot be reached answers with no code, so the log names the kind of failure
// from a fixed list, never the error's own text.
func TestAttempt_LogsTheKindOfAFailureWithoutACode(t *testing.T) {
	for name, tc := range map[string]struct {
		err  error
		want string
	}{
		"unknown host": {&net.DNSError{Err: "secret-detail", IsTimeout: true}, "dns"},
		"deadline":     {fmt.Errorf("mail: connect: %w", os.ErrDeadlineExceeded), "timeout"},
		"certificate":  {fmt.Errorf("mail: STARTTLS: %w", x509.UnknownAuthorityError{}), "tls"},
		"not TLS":      {fmt.Errorf("mail: connect: %w", tls.RecordHeaderError{Msg: "secret-detail"}), "tls"},
		"refused":      {&net.OpError{Op: "dial", Err: errors.New("secret-detail")}, "connect"},
		"dropped":      {fmt.Errorf("mail: EHLO: %w", io.EOF), "connect"},
		"anything":     {errors.New("secret-detail"), "other"},
	} {
		logged := attemptLog(t, tc.err)
		if !strings.Contains(logged, "kind="+tc.want) {
			t.Errorf("%s: log %q does not contain kind=%s", name, logged, tc.want)
		}
		if strings.Contains(logged, "secret-detail") {
			t.Errorf("%s: log %q carries the error's text", name, logged)
		}
	}
}
