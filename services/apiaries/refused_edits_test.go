package main

// An edit to a record the server does not have is refused, never applied in
// silence and never turned into a new row (#990, FR-OF-2, D-12).

import (
	"context"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"time"

	"github.com/google/uuid"

	"github.com/TiagoJVO/beekeepingit/services/apiaries/api"
)

func (f *apiariesFixture) validateAs(t *testing.T, caller string, ops ...api.Op) *httptest.ResponseRecorder {
	t.Helper()
	return f.doAs(t, caller, http.MethodPost, "/internal/sync/validate", api.Batch{Ops: ops})
}

func (f *apiariesFixture) rowCount(t *testing.T) int {
	t.Helper()
	var n int
	if err := f.pool.QueryRow(context.Background(), `SELECT
		(SELECT count(*) FROM apiaries.apiaries) +
		(SELECT count(*) FROM apiaries.apiary_counters) +
		(SELECT count(*) FROM apiaries.stock_declarations) +
		(SELECT count(*) FROM apiaries.audit_log) +
		(SELECT count(*) FROM apiaries.sync_conflict_log)`).Scan(&n); err != nil {
		t.Fatalf("count rows: %v", err)
	}
	return n
}

// assertRefused checks that op is refused at validate with a not_found on
// field, that apply fails too, and that neither writes anything.
func (f *apiariesFixture) assertRefused(t *testing.T, caller, field string, op api.Op) string {
	t.Helper()
	before := f.rowCount(t)
	rec := f.validateAs(t, caller, op)
	if rec.Code != http.StatusUnprocessableEntity {
		t.Fatalf("validate status = %d, want 422, body = %s", rec.Code, rec.Body.String())
	}
	body := rec.Body.String()
	if !strings.Contains(body, `"`+field+`"`) || !strings.Contains(body, `"not_found"`) {
		t.Fatalf("validate body = %s, want not_found on %s", body, field)
	}
	if got := f.doAs(t, caller, http.MethodPost, "/internal/sync/apply", api.Batch{Ops: []api.Op{op}}); got.Code != http.StatusInternalServerError {
		t.Fatalf("apply status = %d, want 500, body = %s", got.Code, got.Body.String())
	}
	if after := f.rowCount(t); after != before {
		t.Fatalf("rows = %d, want %d (nothing written)", after, before)
	}
	return body
}

// assertRefusedDeleted checks the refusal of an edit to a deleted record: its
// own code, and the same answer as an unknown id to another organization.
func (f *apiariesFixture) assertRefusedDeleted(t *testing.T, field string, op api.Op) {
	t.Helper()
	rec := f.validateAs(t, "", op)
	body := rec.Body.String()
	if rec.Code != http.StatusUnprocessableEntity || !strings.Contains(body, `"`+field+`"`) || !strings.Contains(body, `"deleted"`) {
		t.Fatalf("validate = %d %s, want 422 deleted on %s", rec.Code, body, field)
	}
	if foreign := f.validateAs(t, otherOrgCaller(), op).Body.String(); strings.Contains(foreign, `"deleted"`) || !strings.Contains(foreign, `"not_found"`) {
		t.Fatalf("another organization = %s, want not_found", foreign)
	}
	// Deleted between validate and apply: apply fails rather than losing it.
	before := f.rowCount(t)
	if got := f.do(t, http.MethodPost, "/internal/sync/apply", api.Batch{Ops: []api.Op{op}}); got.Code != http.StatusInternalServerError {
		t.Fatalf("apply = %d %s, want 500", got.Code, got.Body.String())
	}
	if after := f.rowCount(t); after != before {
		t.Fatalf("rows = %d, want %d (nothing written)", after, before)
	}
}

func (f *apiariesFixture) assertAccepted(t *testing.T, ops ...api.Op) {
	t.Helper()
	if rec := f.validateAs(t, "", ops...); rec.Code != http.StatusOK {
		t.Fatalf("validate status = %d, want 200, body = %s", rec.Code, rec.Body.String())
	}
	for _, r := range f.apply(t, ops...).Results {
		if r.Result != "applied" {
			t.Fatalf("results = %+v, want all applied", r)
		}
	}
}

func TestApiariesSync_PatchOfMissingRecordIsRefused(t *testing.T) {
	f := newApiariesFixture(t)
	now := time.Now().UTC().Add(-time.Hour)
	apiaryID, declarationID := uuid.NewString(), uuid.NewString()
	f.assertAccepted(t, putOp(apiaryID, "Org A", 3, now), putDeclaration(declarationID, "PT-1", "2026-09-01", 4, now))

	// An apiary patch that carries enough to have created a row before #990.
	full := putOp(uuid.NewString(), "Ghost", 2, now)
	full.Op = "patch"
	cases := map[string]struct {
		unknown, existing api.Op
	}{
		"apiary":            {patchNotes(uuid.NewString(), "x", now), patchNotes(apiaryID, "x", now)},
		"apiary full":       {full, patchNotes(apiaryID, "x", now)},
		"stock declaration": {patchDeclaration(uuid.NewString(), map[string]any{"notes": "x"}, now), patchDeclaration(declarationID, map[string]any{"notes": "x"}, now)},
	}
	for name, c := range cases {
		t.Run(name, func(t *testing.T) {
			unknown := f.assertRefused(t, "", "ops[0].id", c.unknown)
			foreign := f.assertRefused(t, otherOrgCaller(), "ops[0].id", c.existing)
			if foreign != unknown && name != "apiary full" {
				t.Fatalf("another organization's record = %s, unknown record = %s, want identical", foreign, unknown)
			}
		})
	}
}

func TestApiariesSync_CounterOfMissingApiaryIsRefused(t *testing.T) {
	f := newApiariesFixture(t)
	now := time.Now().UTC().Add(-time.Hour)
	apiaryID := uuid.NewString()
	f.assertAccepted(t, putOp(apiaryID, "Org A", 3, now))

	unknown := counterOp(uuid.NewString(), counterTypeHive, 4, now)
	foreign := counterOp(apiaryID, counterTypeHive, 4, now)
	for _, op := range []string{"put", "patch"} {
		unknown.Op, foreign.Op = op, op
		a := f.assertRefused(t, "", "ops[0].data.apiary_id", unknown)
		b := f.assertRefused(t, otherOrgCaller(), "ops[0].data.apiary_id", foreign)
		if a != b {
			t.Fatalf("another organization's apiary = %s, unknown apiary = %s, want identical", b, a)
		}
	}
}

// What must keep working, one upload at a time or all in one.
func TestApiariesSync_AcceptedEditsOfKnownRecords(t *testing.T) {
	f := newApiariesFixture(t)
	now := time.Now().UTC().Add(-time.Hour)

	t.Run("create, its counter and an edit in one batch", func(t *testing.T) {
		id := uuid.NewString()
		ops := []api.Op{putOp(id, "New", 3, now), counterOp(id, counterTypeHive, 3, now), patchNotes(id, "n", now.Add(time.Second))}
		f.assertAccepted(t, ops...)
		f.assertAccepted(t, ops[2]) // repeated upload
	})
	t.Run("parent, then child", func(t *testing.T) {
		id := uuid.NewString()
		f.assertAccepted(t, putOp(id, "New", 3, now))
		f.assertAccepted(t, counterOp(id, counterTypeHive, 5, now.Add(time.Second)))
	})
	t.Run("parent refused, then child", func(t *testing.T) {
		id := uuid.NewString()
		bad := putOp(id, strings.Repeat("x", 201), 3, now)
		if rec := f.validateAs(t, "", bad); rec.Code != http.StatusUnprocessableEntity {
			t.Fatalf("validate status = %d, want 422", rec.Code)
		}
		f.assertRefused(t, "", "ops[0].data.apiary_id", counterOp(id, counterTypeHive, 5, now))
	})
	t.Run("put applied, answer lost, put again, then patch", func(t *testing.T) {
		put := putOp(uuid.NewString(), "New", 3, now)
		f.assertAccepted(t, put)
		f.assertAccepted(t, put)
		f.assertAccepted(t, patchNotes(put.ID, "n", now.Add(time.Second)))
	})
	t.Run("delete of an unknown or already deleted record", func(t *testing.T) {
		del := api.Op{Op: "delete", EntityType: "apiary", ID: uuid.NewString(), UpdatedAt: now}
		f.assertAccepted(t, del)
		put := putOp(uuid.NewString(), "New", 3, now)
		f.assertAccepted(t, put)
		del.ID, del.UpdatedAt = put.ID, now.Add(time.Minute)
		f.assertAccepted(t, del)
		f.assertAccepted(t, del)
		// A repeated put of a record deleted since: no refusal.
		if rec := f.validateAs(t, "", put); rec.Code != http.StatusOK {
			t.Fatalf("validate status = %d, want 200", rec.Code)
		}
	})
	t.Run("own edit, then own delete", func(t *testing.T) {
		id := uuid.NewString()
		f.assertAccepted(t, putOp(id, "New", 3, now))
		edit := patchNotes(id, "n", now.Add(time.Second))
		counter := counterOp(id, counterTypeHive, 4, now.Add(time.Second))
		del := api.Op{Op: "delete", EntityType: "apiary", ID: id, UpdatedAt: now.Add(2 * time.Second)}
		f.assertAccepted(t, edit, counter, del)
		f.assertAccepted(t, edit, counter, del) // the answer was lost
	})
}

func TestApiariesSync_EditOfDeletedRecordIsRefused(t *testing.T) {
	f := newApiariesFixture(t)
	now := time.Now().UTC().Add(-time.Hour)
	later := now.Add(time.Minute)
	apiaryID, declarationID := uuid.NewString(), uuid.NewString()
	f.assertAccepted(t, putOp(apiaryID, "A", 3, now), putDeclaration(declarationID, "PT-1", "2026-09-01", 4, now))
	f.assertAccepted(t,
		api.Op{Op: "delete", EntityType: "apiary", ID: apiaryID, UpdatedAt: later},
		deleteDeclaration(declarationID, later))

	// Newer or older than the delete, the person is told.
	for _, at := range []time.Time{now, later.Add(time.Minute)} {
		f.assertRefusedDeleted(t, "ops[0].id", patchNotes(apiaryID, "x", at))
		f.assertRefusedDeleted(t, "ops[0].id", patchDeclaration(declarationID, map[string]any{"notes": "x"}, at))
	}
	f.assertRefusedDeleted(t, "ops[0].data.apiary_id", counterOp(apiaryID, counterTypeHive, 5, later))
}
