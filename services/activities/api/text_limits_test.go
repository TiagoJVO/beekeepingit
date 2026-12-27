package api

import (
	"encoding/json"
	"strings"
	"testing"
	"time"

	"github.com/TiagoJVO/beekeepingit/services/servicetemplate/problem"
)

// Text limits count characters (code points), not UTF-8 bytes (NFR-I18N-1, #1002).
var limitUnits = []string{"ã", "🐝"}

func tooLong(errs []problem.FieldError) bool {
	for _, e := range errs {
		if e.Code == "too_long" {
			return true
		}
	}
	return false
}

func checkLimit(t *testing.T, field string, limit int, validate func(text string) []problem.FieldError) {
	t.Helper()
	for _, unit := range limitUnits {
		if errs := validate(strings.Repeat(unit, limit)); tooLong(errs) {
			t.Errorf("%s: %d x %q refused: %+v", field, limit, unit, errs)
		}
		if !tooLong(validate(strings.Repeat(unit, limit+1))) {
			t.Errorf("%s: %d x %q accepted", field, limit+1, unit)
		}
	}
}

func syncData(t *testing.T, data map[string]any) Op {
	t.Helper()
	raw, err := json.Marshal(data)
	if err != nil {
		t.Fatal(err)
	}
	return Op{Op: "patch", EntityType: entityTypeActivity, ID: "55555555-5555-5555-5555-555555555555", Data: raw, UpdatedAt: time.Now()}
}

func TestTextLimits(t *testing.T) {
	for _, f := range []struct {
		activityType, key string
		limit             int
	}{
		{"harvest", "lot_batch", maxLotBatchLength},
		{"harvest", "notes", maxNotesLength},
		{"generic", "notes", maxNotesLength},
	} {
		attrs := func(s string) map[string]any {
			a := map[string]any{f.key: s}
			if f.activityType == "harvest" {
				a["honey_supers"] = 1
			}
			return a
		}
		checkLimit(t, "REST "+f.activityType+" "+f.key, f.limit, func(s string) []problem.FieldError {
			_, _, _, _, errs := validateActivityCreate(activityCreateRequest{Type: f.activityType, Attributes: mustJSON(t, attrs(s))})
			return errs
		})
		checkLimit(t, "sync "+f.activityType+" "+f.key, f.limit, func(s string) []problem.FieldError {
			return validateActivityOp(0, syncData(t, map[string]any{"type": f.activityType, "attributes": attrs(s)}), nil, nil)
		})
	}
}

func mustJSON(t *testing.T, v any) json.RawMessage {
	t.Helper()
	raw, err := json.Marshal(v)
	if err != nil {
		t.Fatal(err)
	}
	return raw
}
