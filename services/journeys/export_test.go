package main

// GET /v1/journeys/export (#69, FR-IE-1, FR-TEN-2).

import (
	"context"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"reflect"
	"slices"
	"strings"
	"testing"

	"github.com/google/uuid"

	"github.com/TiagoJVO/beekeepingit/services/journeys/api"
	"github.com/TiagoJVO/beekeepingit/services/servicetemplate/authn"
	"github.com/TiagoJVO/beekeepingit/services/servicetemplate/authn/authtest"
	"github.com/TiagoJVO/beekeepingit/services/servicetemplate/contracttest"
	"github.com/TiagoJVO/beekeepingit/services/shared/devseed"
)

const oddText = "Cresta d'Água \"Norte\"; =1,5 🐝"

func (f *journeysFixture) export(t *testing.T) ([]map[string]any, []byte) {
	t.Helper()
	rec := f.do(t, http.MethodGet, "/v1/journeys/export", nil)
	if rec.Code != http.StatusOK {
		t.Fatalf("export status = %d, want 200, body = %s", rec.Code, rec.Body.String())
	}
	if got := rec.Header().Get("Cache-Control"); got != "no-store" {
		t.Errorf("Cache-Control = %q, want no-store", got)
	}
	var out struct {
		FormatVersion int              `json:"format_version"`
		Journeys      []map[string]any `json:"journeys"`
	}
	if err := json.Unmarshal(rec.Body.Bytes(), &out); err != nil {
		t.Fatalf("decode export: %v", err)
	}
	if out.FormatVersion != 1 {
		t.Errorf("format_version = %d, want 1", out.FormatVersion)
	}
	return out.Journeys, rec.Body.Bytes()
}

func TestJourneysExport_EmptyOrganization(t *testing.T) {
	f := newJourneysFixture(t)
	_, body := f.export(t)
	want := `{"format_version":1,"journeys":[]}`
	if got := strings.TrimSpace(string(body)); got != want {
		t.Errorf("body = %s, want %s", got, want)
	}
}

func TestJourneysExport_EveryFieldOfTheCallersOrganizationOnly(t *testing.T) {
	first, second, taken := uuid.NewString(), uuid.NewString(), uuid.NewString()
	f := newJourneysFixture(t, first, second, taken)
	live, gone, foreign, removedItem := uuid.NewString(), uuid.NewString(), uuid.NewString(), uuid.NewString()
	defaults := map[string]any{"feed_type": "Pólen", "feed_amount": 1.5}
	apply := func(caller string, ops ...any) {
		t.Helper()
		rec := f.doAs(t, caller, http.MethodPost, "/internal/sync/apply", map[string]any{"ops": ops})
		if rec.Code != http.StatusOK {
			t.Fatalf("apply = %d, body = %s", rec.Code, rec.Body.String())
		}
	}
	apply("",
		journeyPutOpWithDefaultAttributes(live, oddText, "feeding", defaults),
		planItemPutOp(uuid.NewString(), live, first),
		planItemPutOp(uuid.NewString(), live, second),
		planItemPutOp(removedItem, live, taken),
		journeyPutOp(gone, "Gone", "harvest"),
		planItemPutOp(uuid.NewString(), gone, first),
	)
	apply("", map[string]any{"op": "delete", "entity_type": "journey_plan_item", "id": removedItem, "updated_at": "2026-07-16T11:00:00Z"})
	if rec := f.do(t, http.MethodDelete, "/v1/journeys/"+gone, nil); rec.Code != http.StatusNoContent {
		t.Fatalf("delete status = %d, body = %s", rec.Code, rec.Body.String())
	}
	apply(otherOrgCaller(), journeyPutOp(foreign, "Foreign", "harvest"), planItemPutOp(uuid.NewString(), foreign, second))

	journeys, body := f.export(t)
	doc, err := contracttest.Load("../../contracts/openapi/journeys.openapi.yaml")
	if err != nil {
		t.Fatalf("load contract: %v", err)
	}
	doc.ValidateResponseBody(t, http.MethodGet, "/v1/journeys/export", http.StatusOK, body)

	if len(journeys) != 2 {
		t.Fatalf("%d journeys, want 2: %s", len(journeys), body)
	}
	for _, forbidden := range []string{"organization_id", "user_id", "performed_by", devseed.UserID, devseed.OrganizationID, foreign, "Foreign"} {
		if strings.Contains(string(body), forbidden) {
			t.Errorf("export contains %q: %s", forbidden, body)
		}
	}
	byID := map[any]map[string]any{}
	for _, j := range journeys {
		byID[j["id"]] = j
	}
	got := byID[live]
	// A set: apiaries added in one upload have no order.
	planned := []string{first, second}
	slices.Sort(planned)
	slices.SortFunc(got["apiary_ids"].([]any), func(a, b any) int { return strings.Compare(a.(string), b.(string)) })
	want := map[string]any{
		"id": live, "name": oddText, "main_activity_type": "feeding", "status": "open",
		"default_attributes": defaults, "apiary_ids": []any{planned[0], planned[1]},
		"created_at": got["created_at"], "updated_at": "2026-07-16T10:00:00Z", "deleted_at": nil,
	}
	if !reflect.DeepEqual(got, want) {
		t.Errorf("journey = %#v\nwant %#v", got, want)
	}
	d := byID[gone]
	if d["deleted_at"] == nil || d["default_attributes"] != nil || !reflect.DeepEqual(d["apiary_ids"], []any{first}) {
		t.Errorf("deleted journey = %#v", d)
	}
}

// Through the real org resolver and role check, as main.go mounts them.
func TestJourneysExport_WhoMayAsk(t *testing.T) {
	f := newJourneysFixture(t)
	m := authtest.NewMemberships(t, devseed.UserID, devseed.OrganizationID)
	get := func(expected string) *httptest.ResponseRecorder {
		h := m.Middleware(t, devseed.OidcSub)(authn.RequireRole("admin", "user")(api.Router(f.pool, nil)))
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
