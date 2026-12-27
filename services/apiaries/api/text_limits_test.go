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

func syncData(t *testing.T, entity string, data map[string]any) Op {
	t.Helper()
	raw, err := json.Marshal(data)
	if err != nil {
		t.Fatal(err)
	}
	return Op{Op: "patch", EntityType: entity, ID: "55555555-5555-5555-5555-555555555555", Data: raw, UpdatedAt: time.Now()}
}

func TestTextLimits_REST(t *testing.T) {
	create := func(set func(b *apiaryCreateRequest, s string)) func(string) []problem.FieldError {
		return func(s string) []problem.FieldError {
			var b apiaryCreateRequest
			set(&b, s)
			_, errs := validateCreate(b)
			return errs
		}
	}
	update := func(set func(b *apiaryUpdateRequest, s string)) func(string) []problem.FieldError {
		return func(s string) []problem.FieldError {
			var b apiaryUpdateRequest
			set(&b, s)
			return validateUpdate(map[string]json.RawMessage{}, b, b.Name != nil)
		}
	}
	checkLimit(t, "create name", maxNameLength, create(func(b *apiaryCreateRequest, s string) { b.Name = s }))
	checkLimit(t, "create notes", maxNotesLength, create(func(b *apiaryCreateRequest, s string) { b.Notes = &s }))
	checkLimit(t, "create place_label", maxPlaceLabelLength, create(func(b *apiaryCreateRequest, s string) { b.PlaceLabel = &s }))
	checkLimit(t, "create registration_number", maxRegistrationNumberLength, create(func(b *apiaryCreateRequest, s string) { b.RegistrationNumber = &s }))
	checkLimit(t, "update name", maxNameLength, update(func(b *apiaryUpdateRequest, s string) { b.Name = &s }))
	checkLimit(t, "update notes", maxNotesLength, update(func(b *apiaryUpdateRequest, s string) { b.Notes = &s }))
	checkLimit(t, "update place_label", maxPlaceLabelLength, update(func(b *apiaryUpdateRequest, s string) { b.PlaceLabel = &s }))
	checkLimit(t, "update registration_number", maxRegistrationNumberLength, update(func(b *apiaryUpdateRequest, s string) { b.RegistrationNumber = &s }))
}

func TestTextLimits_Sync(t *testing.T) {
	for _, f := range []struct {
		entity, field string
		limit         int
	}{
		{entityTypeApiary, "name", maxNameLength},
		{entityTypeApiary, "notes", maxNotesLength},
		{entityTypeApiary, "place_label", maxPlaceLabelLength},
		{entityTypeApiary, "registration_number", maxRegistrationNumberLength},
		{entityTypeStockDeclaration, "registration_number", maxRegistrationNumberLength},
		{entityTypeStockDeclaration, "notes", maxDeclarationNotesLength},
	} {
		checkLimit(t, f.entity+" "+f.field, f.limit, func(s string) []problem.FieldError {
			return validateOp(0, syncData(t, f.entity, map[string]any{f.field: s}))
		})
	}
}
