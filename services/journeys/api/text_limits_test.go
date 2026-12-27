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
	return Op{Op: "patch", EntityType: entityTypeJourney, ID: "55555555-5555-5555-5555-555555555555", Data: raw, UpdatedAt: time.Now()}
}

func TestTextLimits(t *testing.T) {
	checkLimit(t, "REST name", maxNameLength, func(s string) []problem.FieldError {
		_, errs := validateJourneyFields(s, "harvest", nil)
		return errs
	})
	checkLimit(t, "sync name", maxNameLength, func(s string) []problem.FieldError {
		return validateJourneyOp(0, syncData(t, map[string]any{"name": s}))
	})
}
