package main

// GET /v1/apiaries/export (#69, FR-IE-1, FR-TEN-2).

import (
	"context"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"reflect"
	"strings"
	"testing"
	"time"

	"github.com/google/uuid"

	"github.com/TiagoJVO/beekeepingit/services/apiaries/api"
	"github.com/TiagoJVO/beekeepingit/services/servicetemplate/authn"
	"github.com/TiagoJVO/beekeepingit/services/servicetemplate/authn/authtest"
	"github.com/TiagoJVO/beekeepingit/services/servicetemplate/contracttest"
	"github.com/TiagoJVO/beekeepingit/services/shared/devseed"
)

const oddText = "Serra d'Água \"Norte\"; =1,5\nsegunda\r\nterceira 🐝"

// More than 9 decimals, so a rounded export would differ.
const exportLon, exportLat = -8.601234567891234, 41.101234567891234

type apiaryExport struct {
	FormatVersion     int              `json:"format_version"`
	Apiaries          []map[string]any `json:"apiaries"`
	StockDeclarations []map[string]any `json:"stock_declarations"`
}

func (f *apiariesFixture) export(t *testing.T, caller string) (apiaryExport, []byte) {
	t.Helper()
	rec := f.doAs(t, caller, http.MethodGet, "/v1/apiaries/export", nil)
	if rec.Code != http.StatusOK {
		t.Fatalf("export status = %d, want 200, body = %s", rec.Code, rec.Body.String())
	}
	if got := rec.Header().Get("Cache-Control"); got != "no-store" {
		t.Errorf("Cache-Control = %q, want no-store", got)
	}
	var out apiaryExport
	if err := json.Unmarshal(rec.Body.Bytes(), &out); err != nil {
		t.Fatalf("decode export: %v", err)
	}
	return out, rec.Body.Bytes()
}

func TestApiariesExport_EmptyOrganization(t *testing.T) {
	f := newApiariesFixture(t)
	_, body := f.export(t, "")
	want := `{"format_version":1,"apiaries":[],"stock_declarations":[]}`
	if got := strings.TrimSpace(string(body)); got != want {
		t.Errorf("body = %s, want %s", got, want)
	}
}

func TestApiariesExport_EveryFieldOfTheCallersOrganizationOnly(t *testing.T) {
	f := newApiariesFixture(t)
	t0 := time.Now().UTC().Add(-time.Hour).Truncate(time.Millisecond)
	other := callerClaims("22222222-2222-4222-8222-222222222222", "a0000000-0000-7000-8000-000000000002", "b0000000-0000-7000-8000-000000000002", "admin")

	live, gone, declared, removed := uuid.NewString(), uuid.NewString(), uuid.NewString(), uuid.NewString()
	data, _ := json.Marshal(map[string]any{
		"name": oddText, "notes": oddText, "place_label": "Montargil", "registration_number": "PT-7",
		"hive_count": 3, "location_lon": exportLon, "location_lat": exportLat,
	})
	f.apply(t,
		api.Op{Op: "put", EntityType: "apiary", ID: live, Data: data, UpdatedAt: t0},
		counterOp(live, "super", 4, t0),
		counterOp(live, "empty_hive", 5, t0),
		counterOp(live, "swarm", 0, t0),
		putOp(gone, "Gone", 1, t0),
		patchNotes(gone, "private", t0.Add(time.Second)),
	)
	if rec := f.do(t, http.MethodDelete, "/v1/apiaries/"+gone, nil); rec.Code != http.StatusNoContent {
		t.Fatalf("delete status = %d", rec.Code)
	}
	breakdown := `[{"apiary_id":"` + live + `","name":"Água \"x\"","hive_count":3,"extra":{"a":[1.5,null]}}]`
	decl, _ := json.Marshal(map[string]any{
		"registration_number": "PT-7", "declared_on": "2026-09-12", "total_hive_count": 3,
		"breakdown": json.RawMessage(breakdown), "notes": oddText,
	})
	f.apply(t,
		api.Op{Op: "put", EntityType: "stock_declaration", ID: declared, Data: decl, UpdatedAt: t0},
		putDeclaration(removed, "PT-7", "2025-09-12", 1, t0),
		deleteDeclaration(removed, t0.Add(time.Second)),
	)
	foreignApiary, foreignDecl := uuid.NewString(), uuid.NewString()
	f.applyAs(t, other,
		putOp(foreignApiary, "Foreign apiary", 9, t0),
		counterOp(foreignApiary, "super", 9, t0),
		putDeclaration(foreignDecl, "XX-9", "2026-09-12", 9, t0),
	)

	out, body := f.export(t, "")
	doc, err := contracttest.Load("../../contracts/openapi/apiaries.openapi.yaml")
	if err != nil {
		t.Fatalf("load contract: %v", err)
	}
	doc.ValidateResponseBody(t, http.MethodGet, "/v1/apiaries/export", http.StatusOK, body)

	if out.FormatVersion != 1 || len(out.Apiaries) != 2 || len(out.StockDeclarations) != 1 {
		t.Fatalf("version %d, %d apiaries, %d declarations; want 1, 2, 1: %s", out.FormatVersion, len(out.Apiaries), len(out.StockDeclarations), body)
	}
	for _, forbidden := range []string{"organization_id", "performed_by", "user_id", devseed.OrganizationID, devseed.UserID, foreignApiary, foreignDecl, "Foreign", "XX-9", removed, "private"} {
		if strings.Contains(string(body), forbidden) {
			t.Errorf("export contains %q: %s", forbidden, body)
		}
	}

	byID := map[any]map[string]any{}
	for _, a := range out.Apiaries {
		byID[a["id"]] = a
	}
	a := byID[live]
	want := map[string]any{
		"id": live, "name": oddText, "notes": oddText, "place_label": "Montargil", "registration_number": "PT-7",
		"location":   map[string]any{"type": "Point", "coordinates": []any{exportLon, exportLat}},
		"counters":   map[string]any{"hive": 3.0, "super": 4.0, "empty_hive": 5.0, "swarm": 0.0},
		"created_at": a["created_at"], "updated_at": a["updated_at"], "deleted_at": nil,
	}
	if !reflect.DeepEqual(a, want) {
		t.Errorf("apiary = %#v\nwant %#v", a, want)
	}
	if a["created_at"] == nil || a["updated_at"] != t0.Format(time.RFC3339Nano) {
		t.Errorf("timestamps = %v / %v", a["created_at"], a["updated_at"])
	}
	d := byID[gone]
	if d["deleted_at"] == nil || d["notes"] != nil {
		t.Errorf("deleted apiary = %#v, want deleted_at set and null notes", d)
	}

	s := out.StockDeclarations[0]
	var wantBreakdown any
	if err := json.Unmarshal([]byte(breakdown), &wantBreakdown); err != nil {
		t.Fatal(err)
	}
	wantDecl := map[string]any{
		"id": declared, "registration_number": "PT-7", "declared_on": "2026-09-12", "total_hive_count": 3.0,
		"breakdown": wantBreakdown, "notes": oddText,
		"created_at": s["created_at"], "updated_at": s["updated_at"],
	}
	if !reflect.DeepEqual(s, wantDecl) {
		t.Errorf("declaration = %#v\nwant %#v", s, wantDecl)
	}
}

// Through the real org resolver and role check, as main.go mounts them.
func TestApiariesExport_WhoMayAsk(t *testing.T) {
	f := newApiariesFixture(t)
	m := authtest.NewMemberships(t, devseed.UserID, devseed.OrganizationID)
	get := func(expected string) *httptest.ResponseRecorder {
		h := m.Middleware(t, devseed.OidcSub)(authn.RequireRole("admin", "user")(api.Router(f.pool)))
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
