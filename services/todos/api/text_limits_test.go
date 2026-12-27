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
	return Op{Op: "patch", EntityType: entityTypeTodo, ID: "55555555-5555-5555-5555-555555555555", Data: raw, UpdatedAt: time.Now()}
}

func TestTextLimits(t *testing.T) {
	create := func(b todoCreateRequest) []problem.FieldError {
		_, _, _, _, _, _, _, errs := validateTodoCreate(b)
		return errs
	}
	update := func(b todoUpdateRequest) []problem.FieldError {
		_, _, _, _, _, _, errs := validateTodoUpdate(b)
		return errs
	}
	checkLimit(t, "create title", maxTitleLength, func(s string) []problem.FieldError {
		return create(todoCreateRequest{Title: s})
	})
	checkLimit(t, "create description", maxDescriptionLength, func(s string) []problem.FieldError {
		return create(todoCreateRequest{Description: &s})
	})
	checkLimit(t, "update title", maxTitleLength, func(s string) []problem.FieldError {
		return update(todoUpdateRequest{Title: s})
	})
	checkLimit(t, "update description", maxDescriptionLength, func(s string) []problem.FieldError {
		return update(todoUpdateRequest{Description: &s})
	})
	for field, limit := range map[string]int{"title": maxTitleLength, "description": maxDescriptionLength} {
		checkLimit(t, "sync "+field, limit, func(s string) []problem.FieldError {
			return validateTodoOp(0, syncData(t, map[string]any{field: s}), nil, nil)
		})
	}
}
