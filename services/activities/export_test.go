package main

// GET /v1/activities/export (#69, #294, FR-IE-1, FR-TEN-2).

import (
	"context"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"reflect"
	"strings"
	"testing"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5/pgxpool"

	"github.com/TiagoJVO/beekeepingit/services/activities/api"
	"github.com/TiagoJVO/beekeepingit/services/servicetemplate/authn"
	"github.com/TiagoJVO/beekeepingit/services/servicetemplate/authn/authtest"
	"github.com/TiagoJVO/beekeepingit/services/servicetemplate/contracttest"
	"github.com/TiagoJVO/beekeepingit/services/shared/devseed"
)

const oddText = "Cresta d'Água \"Norte\"; =1,5\nsegunda\r\nterceira 🐝"

func (f *activitiesFixture) export(t *testing.T) ([]map[string]any, []byte) {
	t.Helper()
	rec := f.do(t, http.MethodGet, "/v1/activities/export", nil)
	if rec.Code != http.StatusOK {
		t.Fatalf("export status = %d, want 200, body = %s", rec.Code, rec.Body.String())
	}
	if got := rec.Header().Get("Cache-Control"); got != "no-store" {
		t.Errorf("Cache-Control = %q, want no-store", got)
	}
	var out struct {
		FormatVersion int              `json:"format_version"`
		Activities    []map[string]any `json:"activities"`
	}
	if err := json.Unmarshal(rec.Body.Bytes(), &out); err != nil {
		t.Fatalf("decode export: %v", err)
	}
	if out.FormatVersion != 1 {
		t.Errorf("format_version = %d, want 1", out.FormatVersion)
	}
	return out.Activities, rec.Body.Bytes()
}

func TestActivitiesExport_EmptyOrganization(t *testing.T) {
	f := newActivitiesFixture(t)
	_, body := f.export(t)
	want := `{"format_version":1,"activities":[]}`
	if got := strings.TrimSpace(string(body)); got != want {
		t.Errorf("body = %s, want %s", got, want)
	}
}

func TestActivitiesExport_AttributesUnchangedAndTenantScoped(t *testing.T) {
	apiaryID, journeyID := uuid.NewString(), uuid.NewString()
	f := newActivitiesFixtureWithJourneys(t, []string{apiaryID}, []string{journeyID})

	cases := []struct {
		kind  string
		attrs map[string]any
	}{
		{api.TypeHarvest, map[string]any{"honey_supers": 4.0, "honey_kg": 12.5, "hives_involved": 6.0, "lot_batch": "L-2026/07 Água", "notes": oddText}},
		{api.TypeFeeding, map[string]any{"feed_type": "Pólen", "feed_amount": 1.25, "hives_involved": 2.0, "notes": oddText}},
		{api.TypeTreatment, map[string]any{"treatment_context": "disease_specific", "treatment_type": "Timol", "disease": "Varroose"}},
		{api.TypeGeneric, map[string]any{"notes": oddText}},
	}
	ids := make([]string, len(cases))
	ops := []any{}
	for i, c := range cases {
		ids[i] = uuid.NewString()
		op := syncOp(ids[i], apiaryID)
		data := op["data"].(map[string]any)
		data["type"], data["attributes"] = c.kind, c.attrs
		if i == 0 {
			data["journey_id"] = journeyID
		}
		ops = append(ops, op)
	}
	deleted := uuid.NewString()
	ops = append(ops, syncOp(deleted, apiaryID))
	f.assertAccepted(t, opMaps(ops)...)
	if rec := f.do(t, http.MethodDelete, "/v1/activities/"+deleted, nil); rec.Code != http.StatusNoContent {
		t.Fatalf("delete status = %d", rec.Code)
	}
	// A key the schema no longer knows.
	if _, err := f.pool.Exec(context.Background(),
		`UPDATE activities.activities SET attributes = attributes || '{"old_key":{"a":[1.50,null]}}' WHERE id = $1`, ids[3]); err != nil {
		t.Fatal(err)
	}
	cases[3].attrs["old_key"] = map[string]any{"a": []any{1.5, nil}}

	foreign := uuid.NewString()
	rec := f.doAs(t, otherOrgCaller(), http.MethodPost, "/internal/sync/apply", map[string]any{"ops": []any{syncOp(foreign, apiaryID)}})
	if rec.Code != http.StatusOK {
		t.Fatalf("apply as org B = %d, body = %s", rec.Code, rec.Body.String())
	}

	activities, body := f.export(t)
	doc, err := contracttest.Load("../../contracts/openapi/activities.openapi.yaml")
	if err != nil {
		t.Fatalf("load contract: %v", err)
	}
	doc.ValidateResponseBody(t, http.MethodGet, "/v1/activities/export", http.StatusOK, body)

	if len(activities) != len(cases) {
		t.Fatalf("%d activities, want %d: %s", len(activities), len(cases), body)
	}
	for _, forbidden := range []string{"performed_by", "organization_id", "user_id", devseed.UserID, devseed.OrganizationID, foreign, deleted} {
		if strings.Contains(string(body), forbidden) {
			t.Errorf("export contains %q: %s", forbidden, body)
		}
	}
	byID := map[any]map[string]any{}
	for _, a := range activities {
		byID[a["id"]] = a
	}
	for i, c := range cases {
		got := byID[ids[i]]
		var journey any
		if i == 0 {
			journey = journeyID
		}
		want := map[string]any{
			"id": ids[i], "apiary_id": apiaryID, "journey_id": journey, "type": c.kind,
			"occurred_at": "2026-07-16", "attributes": c.attrs,
			"created_at": got["created_at"], "updated_at": "2026-07-16T10:00:00Z",
		}
		if !reflect.DeepEqual(got, want) {
			t.Errorf("%s = %#v\nwant %#v", c.kind, got, want)
		}
		if got["created_at"] == nil {
			t.Errorf("%s: no created_at", c.kind)
		}
	}
}

func opMaps(ops []any) []map[string]any {
	out := make([]map[string]any, len(ops))
	for i, op := range ops {
		out[i] = op.(map[string]any)
	}
	return out
}

// Through the real org resolver and role check, as main.go mounts them.
func TestActivitiesExport_WhoMayAsk(t *testing.T) {
	f := newActivitiesFixture(t)
	m := authtest.NewMemberships(t, devseed.UserID, devseed.OrganizationID)
	get := func(expected string) *httptest.ResponseRecorder {
		h := m.Middleware(t, devseed.OidcSub)(authn.RequireRole("admin", "user")(api.Router(f.pool, nil, nil)))
		req := httptest.NewRequestWithContext(context.Background(), http.MethodGet, "/export", nil)
		if expected != "" {
			req.Header.Set("X-Expected-Organization", expected)
		}
		rec := httptest.NewRecorder()
		h.ServeHTTP(rec, req)
		return rec
	}
	for name, c := range map[string]struct {
		expected string
		want     int
	}{
		"user role":            {"", http.StatusOK},
		"own organization":     {devseed.OrganizationID, http.StatusOK},
		"another organization": {uuid.NewString(), http.StatusConflict},
	} {
		if rec := get(c.expected); rec.Code != c.want {
			t.Errorf("%s: status = %d, want %d, body = %s", name, rec.Code, c.want, rec.Body.String())
		}
	}
	m.Move("")
	if rec := get(""); rec.Code != http.StatusForbidden {
		t.Errorf("no membership: status = %d, want 403", rec.Code)
	}
}

// heldWriter notes how many connections are taken while the answer is written.
type heldWriter struct {
	*httptest.ResponseRecorder
	pool *pgxpool.Pool
	held int32
}

func (w *heldWriter) Write(b []byte) (int, error) {
	w.held = w.pool.Stat().AcquiredConns()
	return w.ResponseRecorder.Write(b)
}

// A slow client must not keep a database connection (#69).
func TestActivitiesExport_HoldsNoConnectionWhileAnswering(t *testing.T) {
	f := newActivitiesFixture(t)
	w := &heldWriter{ResponseRecorder: httptest.NewRecorder(), pool: f.pool}

	f.srv.Router().ServeHTTP(w, httptest.NewRequestWithContext(context.Background(), http.MethodGet, "/v1/activities/export", nil))

	if w.Code != http.StatusOK {
		t.Fatalf("export status = %d, body = %s", w.Code, w.Body.String())
	}
	if w.held != 0 {
		t.Errorf("%d connections held while writing", w.held)
	}
}
