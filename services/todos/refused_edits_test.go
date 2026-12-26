package main

// A patch of a record the server does not have is refused, never applied in
// silence and never turned into a new row (#990, FR-OF-2, D-12).

import (
	"context"
	"net/http"
	"strings"
	"testing"

	"github.com/google/uuid"

	"github.com/TiagoJVO/beekeepingit/services/todos/api"
)

func (f *todosFixture) refusedEditRows(t *testing.T) int {
	t.Helper()
	var n int
	if err := f.pool.QueryRow(context.Background(), `SELECT
		(SELECT count(*) FROM todos.todos) +
		(SELECT count(*) FROM todos.audit_log) +
		(SELECT count(*) FROM todos.sync_conflict_log)`).Scan(&n); err != nil {
		t.Fatalf("count rows: %v", err)
	}
	return n
}

func (f *todosFixture) sync(t *testing.T, caller, phase string, ops ...map[string]any) (int, string) {
	t.Helper()
	all := make([]any, len(ops))
	for i, op := range ops {
		all[i] = op
	}
	rec := f.doAs(t, caller, http.MethodPost, "/internal/sync/"+phase, map[string]any{"ops": all})
	return rec.Code, rec.Body.String()
}

// assertRefused checks that op is refused at validate with a not_found on
// field, that apply fails too, and that neither writes anything.
func (f *todosFixture) assertRefused(t *testing.T, caller, field string, op map[string]any) string {
	t.Helper()
	before := f.refusedEditRows(t)
	code, body := f.sync(t, caller, "validate", op)
	if code != http.StatusUnprocessableEntity || !strings.Contains(body, `"`+field+`"`) || !strings.Contains(body, `"not_found"`) {
		t.Fatalf("validate = %d %s, want 422 not_found on %s", code, body, field)
	}
	if got, b := f.sync(t, caller, "apply", op); got != http.StatusInternalServerError {
		t.Fatalf("apply = %d %s, want 500", got, b)
	}
	if after := f.refusedEditRows(t); after != before {
		t.Fatalf("rows = %d, want %d (nothing written)", after, before)
	}
	return body
}

// assertRefusedDeleted checks the refusal of an edit to a deleted record: its
// own code, and the same answer as an unknown id to another organization.
func (f *todosFixture) assertRefusedDeleted(t *testing.T, field string, op map[string]any) {
	t.Helper()
	code, body := f.sync(t, "", "validate", op)
	if code != http.StatusUnprocessableEntity || !strings.Contains(body, `"`+field+`"`) || !strings.Contains(body, `"deleted"`) {
		t.Fatalf("validate = %d %s, want 422 deleted on %s", code, body, field)
	}
	if _, foreign := f.sync(t, otherOrgCaller(), "validate", op); strings.Contains(foreign, `"deleted"`) || !strings.Contains(foreign, `"not_found"`) {
		t.Fatalf("another organization = %s, want not_found", foreign)
	}
	// Deleted between validate and apply: apply fails rather than losing it.
	f.assertApplyFails(t, op)
}

// assertApplyFails checks that apply, reached without validate, fails and
// writes nothing.
func (f *todosFixture) assertApplyFails(t *testing.T, op map[string]any) {
	t.Helper()
	before := f.refusedEditRows(t)
	if code, body := f.sync(t, "", "apply", op); code != http.StatusInternalServerError {
		t.Fatalf("apply = %d %s, want 500", code, body)
	}
	if after := f.refusedEditRows(t); after != before {
		t.Fatalf("rows = %d, want %d (nothing written)", after, before)
	}
}

func (f *todosFixture) assertAccepted(t *testing.T, ops ...map[string]any) {
	t.Helper()
	for _, phase := range []string{"validate", "apply"} {
		code, body := f.sync(t, "", phase, ops...)
		if code != http.StatusOK || strings.Contains(body, "superseded") {
			t.Fatalf("%s = %d %s, want 200, nothing superseded", phase, code, body)
		}
	}
}

func TestTodosSync_PatchOfMissingRecordIsRefused(t *testing.T) {
	f := newTodosFixture(t, nil)
	existing := uuid.NewString()
	create := map[string]any{"title": "y", "priority": api.PriorityHigh}
	f.assertAccepted(t, todoSyncOp("put", existing, "2026-07-16T10:00:00Z", create))
	title := map[string]any{"title": "z"}

	unknown := f.assertRefused(t, "", "ops[0].id", todoSyncOp("patch", uuid.NewString(), "2026-07-16T11:00:00Z", title))
	foreign := f.assertRefused(t, otherOrgCaller(), "ops[0].id", todoSyncOp("patch", existing, "2026-07-16T11:00:00Z", title))
	if foreign != unknown {
		t.Fatalf("another organization's record = %s, unknown record = %s, want identical", foreign, unknown)
	}
	// A patch that carries enough to have created a row before #990.
	f.assertRefused(t, "", "ops[0].id", todoSyncOp("patch", uuid.NewString(), "2026-07-16T11:00:00Z", create))
}

func TestTodosSync_AcceptedEditsOfKnownRecords(t *testing.T) {
	f := newTodosFixture(t, nil)
	create := map[string]any{"title": "y", "priority": api.PriorityHigh}
	title := map[string]any{"title": "z"}
	id := uuid.NewString()
	patch := todoSyncOp("patch", id, "2026-07-16T11:00:00Z", title)

	f.assertAccepted(t, todoSyncOp("put", id, "2026-07-16T10:00:00Z", create), patch) // one batch
	f.assertAccepted(t, patch)                                                        // repeated upload

	lost := todoSyncOp("put", uuid.NewString(), "2026-07-16T10:00:00Z", create)
	f.assertAccepted(t, lost)
	f.assertAccepted(t, lost) // put again, the answer was lost
	f.assertAccepted(t, todoSyncOp("patch", lost["id"].(string), "2026-07-16T11:00:00Z", title))

	f.assertAccepted(t, todoSyncOp("delete", uuid.NewString(), "2026-07-16T12:00:00Z", nil)) // unknown record
	del := todoSyncOp("delete", id, "2026-07-16T12:00:00Z", nil)
	f.assertAccepted(t, patch, del) // own edit, then own delete
	f.assertAccepted(t, patch, del) // the answer was lost
	f.assertAccepted(t, del)

	f.assertRefusedDeleted(t, "ops[0].id", todoSyncOp("patch", id, "2026-07-16T13:00:00Z", title))
	f.assertRefusedDeleted(t, "ops[0].id", patch)
}

// A finished to-do created again keeps the date it was finished on.
func TestTodosSync_PutKeepsCompletedAt(t *testing.T) {
	f := newTodosFixture(t, nil)
	id := uuid.NewString()
	f.assertAccepted(t, todoSyncOp("put", id, "2026-07-16T10:00:00Z", map[string]any{
		"title": "y", "priority": api.PriorityHigh, "status": api.StatusDone,
		"completed_at": "2026-07-15T08:00:00Z",
	}))
	var got string
	if err := f.pool.QueryRow(context.Background(),
		`SELECT coalesce(to_char(completed_at AT TIME ZONE 'UTC', 'YYYY-MM-DD HH24:MI'), '') FROM todos.todos WHERE id = $1`, id).Scan(&got); err != nil {
		t.Fatalf("read completed_at: %v", err)
	}
	if got != "2026-07-15 08:00" {
		t.Fatalf("completed_at = %q, want the date sent", got)
	}
}

// A reference that goes away between validate and apply fails the apply.
func TestTodosSync_ApplyWithLostReferenceFails(t *testing.T) {
	f := newTodosFixture(t, nil)
	for _, field := range []string{"apiary_id", "assignee_id"} {
		f.assertApplyFails(t, todoSyncOp("put", uuid.NewString(), "2026-07-16T10:00:00Z", map[string]any{
			"title": "y", "priority": api.PriorityHigh, field: uuid.NewString(),
		}))
	}
}
