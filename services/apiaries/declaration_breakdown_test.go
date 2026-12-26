package main

import (
	"context"
	"encoding/json"
	"testing"
	"time"

	"github.com/google/uuid"

	"github.com/TiagoJVO/beekeepingit/services/apiaries/api"
)

// The snapshot is compared as JSON values, not as text, so what Postgres
// reformats is not read as a change (#643).
func TestDeclarations_BreakdownComparedAsJSON(t *testing.T) {
	f := newApiariesFixture(t)
	id := uuid.NewString()
	t0 := time.Now().UTC().Add(-time.Hour).Truncate(time.Millisecond)
	// Keys out of jsonb's order and no spaces, as a phone sends it.
	put := api.Op{Op: "put", EntityType: "stock_declaration", ID: id, UpdatedAt: t0, Data: json.RawMessage(
		`{"registration_number":"PT-1","declared_on":"2026-09-12","total_hive_count":3,` +
			`"breakdown":[{"name":"Norte","hive_count":3,"apiary_id":"a"}]}`)}
	f.apply(t, put)

	if res := f.apply(t, put); res.Results[0].Result != "applied" {
		t.Fatalf("re-send result = %s, want applied", res.Results[0].Result)
	}
	if n := f.conflictCount(t); n != 0 {
		t.Fatalf("conflict rows = %d, want 0", n)
	}
	if n := f.declarationAuditCount(t, id); n != 1 {
		t.Fatalf("audit rows = %d, want 1", n)
	}

	edit := put
	edit.UpdatedAt = t0.Add(time.Minute)
	edit.Data = json.RawMessage(`{"registration_number":"PT-1","declared_on":"2026-09-12","total_hive_count":3,` +
		`"notes":"filed","breakdown":[{"name":"Norte","hive_count":3,"apiary_id":"a"}]}`)
	f.apply(t, edit)

	var changed []string
	if err := f.pool.QueryRow(context.Background(),
		`SELECT changed_fields FROM apiaries.audit_log WHERE entity_id = $1 AND change_type = 'update'`,
		id).Scan(&changed); err != nil {
		t.Fatalf("read changed fields: %v", err)
	}
	if len(changed) != 1 || changed[0] != "notes" {
		t.Fatalf("changed_fields = %v, want [notes]", changed)
	}
}
