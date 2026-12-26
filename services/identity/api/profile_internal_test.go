package api

import (
	"context"
	"encoding/json"
	"errors"
	"os"
	"strings"
	"testing"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgconn"
	"github.com/jackc/pgx/v5/pgtype"

	sqlcgen "github.com/TiagoJVO/beekeepingit/services/identity/store/sqlc/gen"
	"github.com/TiagoJVO/beekeepingit/services/servicetemplate/authn"
	"github.com/TiagoJVO/beekeepingit/services/shared/history"
)

// fakeAuditDB is a minimal sqlcgen.DBTX stub that lets a test force
// InsertAuditLog to fail without spinning up a real Postgres container —
// InsertAuditLog is a `:exec` query, so only Exec is ever reached by
// writeProfileAuditLog; Query/QueryRow are unused stand-ins.
type fakeAuditDB struct {
	execErr error
}

func (f *fakeAuditDB) Exec(_ context.Context, _ string, _ ...interface{}) (pgconn.CommandTag, error) {
	return pgconn.CommandTag{}, f.execErr
}

func (f *fakeAuditDB) Query(_ context.Context, _ string, _ ...interface{}) (pgx.Rows, error) {
	return nil, errors.New("fakeAuditDB: Query not implemented")
}

func (f *fakeAuditDB) QueryRow(_ context.Context, _ string, _ ...interface{}) pgx.Row {
	return nil
}

// TestWriteProfileAuditLog_InsertFailure_WrapsErrorWithContext is the
// regression test for the code-review HIGH #2 finding: writeProfileAuditLog
// used to return q.InsertAuditLog's error raw/unwrapped, breaking this
// module's own error-wrapping convention (main.go, store/seed.go both use
// fmt.Errorf("...: %w", err)). Before the fix this test fails on the
// strings.Contains assertion because the returned error is exactly
// insertErr, with no added context.
func TestWriteProfileAuditLog_InsertFailure_WrapsErrorWithContext(t *testing.T) {
	insertErr := errors.New("insert boom")
	q := sqlcgen.New(&fakeAuditDB{execErr: insertErr})

	entityID := pgtype.UUID{Bytes: uuid.New(), Valid: true}
	actorID := pgtype.UUID{Bytes: uuid.New(), Valid: true}
	after := sqlcgen.IdentityUser{Name: "Ana", Email: "ana@example.com", Locale: "en-GB"}

	err := writeProfileAuditLog(context.Background(), q, entityID, actorID, history.ChangeCreate, sqlcgen.IdentityUser{}, after)
	if err == nil {
		t.Fatal("writeProfileAuditLog with a failing InsertAuditLog succeeded, want an error")
	}
	if !errors.Is(err, insertErr) {
		t.Fatalf("error = %v, want it to wrap the underlying InsertAuditLog error (%v)", err, insertErr)
	}
	if !strings.Contains(err.Error(), "insert profile audit log:") {
		t.Fatalf("error = %q, want it prefixed with \"insert profile audit log:\" per this module's error-wrapping convention", err.Error())
	}
}

// #824 (NFR-SEC-1): a display name is cleaned where it is written and read, not
// only where the apps draw it.
func TestSanitizeDisplayName_Corpus(t *testing.T) {
	raw, err := os.ReadFile("../../../contracts/validation/display-name.corpus.json")
	if err != nil {
		t.Fatalf("read corpus: %v", err)
	}
	var cases []struct {
		Input  string  `json:"input"`
		Output *string `json:"output"`
	}
	if err := json.Unmarshal(raw, &cases); err != nil || len(cases) == 0 {
		t.Fatalf("decode corpus: %v (%d cases)", err, len(cases))
	}
	for _, c := range cases {
		want := ""
		if c.Output != nil {
			want = *c.Output
		}
		if got := sanitizeDisplayName(c.Input); got != want {
			t.Errorf("sanitizeDisplayName(%+q) = %+q, want %+q", c.Input, got, want)
		}
	}
}

func TestParseProfileUpdateRequest_SanitizesName(t *testing.T) {
	long := strings.Repeat("a", maxNameLength)
	for name, tc := range map[string]struct {
		in, want, code string
	}{
		"right-to-left override":    {in: "Ana\u202e Silva", want: "Ana Silva"},
		"zero-width space":          {in: "An\u200ba", want: "Ana"},
		"embedded newline":          {in: "Ana\nSilva", want: "Ana Silva"},
		"no-break space padding":    {in: "\u00a0Ana\u00a0", want: "Ana"},
		"all invisible":             {in: "\u200b\u202e", code: "required"},
		"long only before cleaning": {in: "\u200b" + long, want: long},
		"too long after cleaning":   {in: long + "a", code: "too_long"},
	} {
		t.Run(name, func(t *testing.T) {
			params, fieldErrs := parseProfileUpdateRequest(profileUpdateRequest{Name: &tc.in})
			if tc.code != "" {
				if len(fieldErrs) != 1 || fieldErrs[0].Field != "name" || fieldErrs[0].Code != tc.code || params.SetName {
					t.Fatalf("errors = %+v set = %v, want one %s error on name", fieldErrs, params.SetName, tc.code)
				}
				return
			}
			if len(fieldErrs) != 0 || !params.SetName || params.Name != tc.want {
				t.Fatalf("name = %+q errors = %+v, want %+q", params.Name, fieldErrs, tc.want)
			}
		})
	}
}

func TestSeedParamsFromClaims_SanitizesName(t *testing.T) {
	seed := func(name string) string {
		return seedParamsFromClaims(pgtype.UUID{}, authn.Claims{Sub: "sub", Name: name}).Name
	}
	for in, want := range map[string]string{
		"Ana\u202e\nSilva\u200b":                    "Ana Silva",
		"\u200b\u00a0":                              "",
		strings.Repeat("a", maxNameLength+1):        strings.Repeat("a", maxNameLength),
		strings.Repeat("a", maxNameLength-1) + " b": strings.Repeat("a", maxNameLength-1),
	} {
		if got := seed(in); got != want {
			t.Errorf("seeded name for %+q = %+q, want %+q", in, got, want)
		}
	}
}

// A name stored before it was cleaned on write is cleaned on the way out, and
// one with nothing readable left counts as missing.
func TestToProfileResponse_SanitizesStoredName(t *testing.T) {
	got := toProfileResponse(sqlcgen.IdentityUser{Name: "Ana\u202e"}, authn.Claims{})
	if got.Name != "Ana" || !got.ProfileComplete {
		t.Errorf("name/complete = %+q/%v, want Ana/true", got.Name, got.ProfileComplete)
	}
	got = toProfileResponse(sqlcgen.IdentityUser{Name: "\u200b"}, authn.Claims{})
	if got.Name != "" || got.ProfileComplete {
		t.Errorf("name/complete = %+q/%v, want empty/false", got.Name, got.ProfileComplete)
	}
}
