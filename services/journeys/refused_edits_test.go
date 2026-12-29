package main

// A patch of a record the server does not have is refused, never applied in
// silence and never turned into a new row (#990, FR-OF-2, D-12).

import (
	"context"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"time"

	"github.com/google/uuid"

	"github.com/TiagoJVO/beekeepingit/services/shared/devseed"
)

func (f *journeysFixture) refusedEditRows(t *testing.T) int {
	t.Helper()
	var n int
	if err := f.pool.QueryRow(context.Background(), `SELECT
		(SELECT count(*) FROM journeys.journeys) +
		(SELECT count(*) FROM journeys.journey_plan_items) +
		(SELECT count(*) FROM journeys.audit_log) +
		(SELECT count(*) FROM journeys.sync_conflict_log)`).Scan(&n); err != nil {
		t.Fatalf("count rows: %v", err)
	}
	return n
}

func (f *journeysFixture) sync(t *testing.T, caller, phase string, ops ...map[string]any) (int, string) {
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
func (f *journeysFixture) assertRefused(t *testing.T, caller, field string, op map[string]any) string {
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
func (f *journeysFixture) assertRefusedDeleted(t *testing.T, field string, op map[string]any) {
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
func (f *journeysFixture) assertApplyFails(t *testing.T, op map[string]any) {
	t.Helper()
	before := f.refusedEditRows(t)
	if code, body := f.sync(t, "", "apply", op); code != http.StatusInternalServerError {
		t.Fatalf("apply = %d %s, want 500", code, body)
	}
	if after := f.refusedEditRows(t); after != before {
		t.Fatalf("rows = %d, want %d (nothing written)", after, before)
	}
}

func (f *journeysFixture) assertAccepted(t *testing.T, ops ...map[string]any) {
	t.Helper()
	for _, phase := range []string{"validate", "apply"} {
		code, body := f.sync(t, "", phase, ops...)
		if code != http.StatusOK || strings.Contains(body, "superseded") {
			t.Fatalf("%s = %d %s, want 200, nothing superseded", phase, code, body)
		}
	}
}

func TestJourneysSync_PatchOfMissingRecordIsRefused(t *testing.T) {
	f := newJourneysFixture(t)
	existing := uuid.NewString()
	f.assertAccepted(t, journeyPutOp(existing, "Journey", "harvest"))

	unknown := f.assertRefused(t, "", "ops[0].id", journeyStatusPatchOp(uuid.NewString(), "closed"))
	foreign := f.assertRefused(t, otherOrgCaller(), "ops[0].id", journeyStatusPatchOp(existing, "closed"))
	if foreign != unknown {
		t.Fatalf("another organization's record = %s, unknown record = %s, want identical", foreign, unknown)
	}
	// A patch that carries enough to have created a row before #990.
	full := journeyPutOp(uuid.NewString(), "Journey", "harvest")
	full["op"] = "patch"
	f.assertRefused(t, "", "ops[0].id", full)
}

func TestJourneysSync_PlanItemOfMissingJourneyIsRefused(t *testing.T) {
	apiaryID := uuid.NewString()
	f := newJourneysFixture(t, apiaryID)
	existing := uuid.NewString()
	f.assertAccepted(t, journeyPutOp(existing, "Journey", "harvest"))

	unknown := f.assertRefused(t, "", "ops[0].data.journey_id", planItemPutOp(uuid.NewString(), uuid.NewString(), apiaryID))
	foreign := f.assertRefused(t, otherOrgCaller(), "ops[0].data.journey_id", planItemPutOp(uuid.NewString(), existing, apiaryID))
	// Org B does not own the apiary either, so it is also told that.
	if !strings.Contains(foreign, "journey_id does not refer") || !strings.Contains(unknown, "journey_id does not refer") {
		t.Fatalf("foreign = %s, unknown = %s, want the same journey_id refusal", foreign, unknown)
	}
}

func TestJourneysSync_AcceptedEditsOfKnownRecords(t *testing.T) {
	apiaryID := uuid.NewString()
	f := newJourneysFixture(t, apiaryID)
	id := uuid.NewString()

	f.assertAccepted(t, journeyPutOp(id, "Journey", "harvest"), planItemPutOp(uuid.NewString(), id, apiaryID), journeyStatusPatchOp(id, "closed"))
	f.assertAccepted(t, journeyStatusPatchOp(id, "closed")) // repeated upload

	later := uuid.NewString() // parent, then child, one upload each
	put := journeyPutOp(later, "Journey", "harvest")
	f.assertAccepted(t, put)
	f.assertAccepted(t, put) // put again, the answer was lost
	f.assertAccepted(t, planItemPutOp(uuid.NewString(), later, apiaryID))
	f.assertAccepted(t, journeyStatusPatchOp(later, "closed"))

	refused := uuid.NewString() // parent refused, then child
	if code, body := f.sync(t, "", "validate", journeyPutOp(refused, "", "harvest")); code != http.StatusUnprocessableEntity {
		t.Fatalf("validate = %d %s, want 422", code, body)
	}
	f.assertRefused(t, "", "ops[0].data.journey_id", planItemPutOp(uuid.NewString(), refused, apiaryID))

	del := map[string]any{"op": "delete", "entity_type": "journey", "id": uuid.NewString(), "updated_at": "2026-07-16T12:00:00Z"}
	f.assertAccepted(t, del) // unknown record
	del["id"] = id
	closing := journeyStatusPatchOp(id, "closed")
	item := planItemPutOp(uuid.NewString(), id, apiaryID)
	f.assertAccepted(t, closing, item, del) // own edit, then own delete
	f.assertAccepted(t, del)

	patch := journeyStatusPatchOp(id, "open")
	patch["updated_at"] = "2026-07-16T13:00:00Z"
	f.assertRefusedDeleted(t, "ops[0].id", patch)
	// Org B does not own the apiary either, so only the journey's answer counts.
	f.assertRefusedDeleted(t, "ops[0].data.journey_id", planItemPutOp(uuid.NewString(), id, apiaryID))
}

// A reference that goes away between validate and apply fails the apply.
func TestJourneysSync_ApplyWithLostReferenceFails(t *testing.T) {
	f := newJourneysFixture(t)
	id := uuid.NewString()
	f.assertAccepted(t, journeyPutOp(id, "Journey", "harvest"))
	f.assertApplyFails(t, planItemPutOp(uuid.NewString(), id, uuid.NewString()))
}

func TestJourneysSync_PutWithAnotherOrganizationsIDIsRefusedAsUnknown(t *testing.T) {
	apiaryID := uuid.NewString()
	f := newJourneysFixture(t, apiaryID)
	journeyID, itemID := uuid.NewString(), uuid.NewString()
	put := journeyPutOp(journeyID, "Journey", "harvest")
	item := planItemPutOp(itemID, journeyID, apiaryID)
	f.assertAccepted(t, put, item)
	f.assertAccepted(t, put, item) // its own put still applies

	// Org B's journey, which its plan item hangs from.
	own := uuid.NewString()
	if code, body := f.sync(t, otherOrgCaller(), "apply", journeyPutOp(own, "Org B", "harvest")); code != http.StatusOK {
		t.Fatalf("apply = %d %s", code, body)
	}
	foreignItem := planItemPutOp(itemID, own, apiaryID)

	wantCode, wantBody := f.sync(t, otherOrgCaller(), "validate", journeyStatusPatchOp(uuid.NewString(), "closed"))
	// A plan item has no patch, so its refusal is spelled out.
	const wantItem = `"errors":[{"field":"ops[0].id","code":"not_found","message":"id does not refer to a journey plan item in this organization"}]`
	check := func(t *testing.T) {
		t.Helper()
		before := f.refusedEditRows(t)
		if code, body := f.sync(t, otherOrgCaller(), "validate", put); code != wantCode || body != wantBody {
			t.Fatalf("validate = %d %s, want %d %s", code, body, wantCode, wantBody)
		}
		if code, body := f.sync(t, otherOrgCaller(), "validate", foreignItem); code != http.StatusUnprocessableEntity || !strings.Contains(body, wantItem) {
			t.Fatalf("validate = %d %s, want 422 %s", code, body, wantItem)
		}
		for _, op := range []map[string]any{put, foreignItem} {
			if code, body := f.sync(t, otherOrgCaller(), "apply", op); code != http.StatusInternalServerError {
				t.Fatalf("apply = %d %s, want 500", code, body)
			}
		}
		if after := f.refusedEditRows(t); after != before {
			t.Fatalf("rows = %d, want %d (nothing written)", after, before)
		}
	}
	t.Run("live", check)
	f.assertAccepted(t,
		map[string]any{"op": "delete", "entity_type": "journey_plan_item", "id": itemID, "updated_at": "2026-07-16T12:00:00Z"},
		map[string]any{"op": "delete", "entity_type": "journey", "id": journeyID, "updated_at": "2026-07-16T12:00:00Z"})
	t.Run("deleted", check)
}

// REST answers a create with another organization's id as it answers one with
// the caller's own deleted id.
func TestJourneysRest_CreateWithAnotherOrganizationsIDAnswersAsOwnDeleted(t *testing.T) {
	f := newJourneysFixture(t)
	foreignID, deletedID := uuid.NewString(), uuid.NewString()
	create := func(caller, id string) *httptest.ResponseRecorder {
		return f.doAs(t, caller, http.MethodPost, "/v1/journeys", createBody(id, "Journey", "harvest", []string{}))
	}
	for _, id := range []string{foreignID, deletedID} {
		if rec := create("", id); rec.Code != http.StatusCreated {
			t.Fatalf("create = %d %s", rec.Code, rec.Body.String())
		}
	}
	if rec := f.do(t, http.MethodDelete, "/v1/journeys/"+deletedID, nil); rec.Code != http.StatusNoContent {
		t.Fatalf("delete = %d %s", rec.Code, rec.Body.String())
	}
	foreign, deleted := create(otherOrgCaller(), foreignID), create("", deletedID)
	if foreign.Code != http.StatusConflict || deleted.Code != http.StatusConflict || foreign.Body.String() != deleted.Body.String() {
		t.Fatalf("foreign = %d %s, own deleted = %d %s, want the same 409", foreign.Code, foreign.Body.String(), deleted.Code, deleted.Body.String())
	}
}

// A plan item that loses a race for its id to another organization fails the
// apply, never "applied" with nothing saved, and the retry is refused (#1014).
func TestJourneysSync_PlanItemThatLosesARaceForItsIDIsRefusedOnRetry(t *testing.T) {
	apiaryID := uuid.NewString()
	f := newJourneysFixture(t, apiaryID)
	ctx := context.Background()
	journeyID, own, itemID := uuid.NewString(), uuid.NewString(), uuid.NewString()
	f.assertAccepted(t, journeyPutOp(journeyID, "Org A", "harvest"))
	if code, body := f.sync(t, otherOrgCaller(), "apply", journeyPutOp(own, "Org B", "harvest")); code != http.StatusOK {
		t.Fatalf("apply = %d %s", code, body)
	}
	item := planItemPutOp(itemID, own, apiaryID)

	tx, err := f.pool.Begin(ctx)
	if err != nil {
		t.Fatal(err)
	}
	defer func() { _ = tx.Rollback(ctx) }()
	if _, err := tx.Exec(ctx, `INSERT INTO journeys.journey_plan_items (id, organization_id, journey_id, apiary_id)
		VALUES ($1, $2, $3, $4)`, itemID, devseed.OrganizationID, journeyID, apiaryID); err != nil {
		t.Fatalf("insert: %v", err)
	}
	type answer struct {
		code int
		body string
	}
	done := make(chan answer, 1)
	go func() {
		code, body := f.sync(t, otherOrgCaller(), "apply", item)
		done <- answer{code, body}
	}()
	// Commit only once the apply waits on the uncommitted id.
	for start := time.Now(); ; time.Sleep(20 * time.Millisecond) {
		var waiting int
		if err := f.pool.QueryRow(ctx, `SELECT count(*) FROM pg_stat_activity WHERE wait_event_type = 'Lock'`).Scan(&waiting); err != nil {
			t.Fatal(err)
		}
		if waiting > 0 {
			break
		}
		if time.Since(start) > 10*time.Second {
			t.Fatal("apply never waited for the id")
		}
	}
	if err := tx.Commit(ctx); err != nil {
		t.Fatal(err)
	}
	if got := <-done; got.code != http.StatusInternalServerError {
		t.Fatalf("apply = %d %s, want 500", got.code, got.body)
	}
	if code, body := f.sync(t, otherOrgCaller(), "validate", item); code != http.StatusUnprocessableEntity {
		t.Fatalf("retried validate = %d %s, want 422", code, body)
	}
}
