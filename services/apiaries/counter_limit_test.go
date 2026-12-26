package main

import (
	"context"
	"encoding/json"
	"net/http"
	"testing"

	"github.com/google/uuid"
)

// A counter holds at most 1000 (#644, D-20). Only a new value is checked: an
// apiary that already holds more can still be edited.
func TestApiaries_CounterLimit(t *testing.T) {
	f := newApiariesFixture(t)
	body := func(id string, hives int) map[string]any {
		return map[string]any{
			"id": id, "name": "Norte", "hive_count": hives,
			"location": map[string]any{"type": "Point", "coordinates": []float64{-8.6, 41.1}},
		}
	}
	assertTooLarge := func(method, path string, payload any) {
		t.Helper()
		rec := f.do(t, method, path, payload)
		if rec.Code != http.StatusUnprocessableEntity {
			t.Fatalf("%s %s status = %d, want 422, body = %s", method, path, rec.Code, rec.Body.String())
		}
		var out struct {
			Errors []struct{ Field, Code string } `json:"errors"`
		}
		if err := json.Unmarshal(rec.Body.Bytes(), &out); err != nil {
			t.Fatalf("decode problem: %v", err)
		}
		if len(out.Errors) != 1 || out.Errors[0].Field != "hive_count" || out.Errors[0].Code != "too_large" {
			t.Fatalf("errors = %+v, want hive_count too_large", out.Errors)
		}
	}

	assertTooLarge(http.MethodPost, "/v1/apiaries", body(uuid.NewString(), 1001))

	id := uuid.NewString()
	if rec := f.do(t, http.MethodPost, "/v1/apiaries", body(id, 1000)); rec.Code != http.StatusCreated {
		t.Fatalf("create at the limit status = %d, body = %s", rec.Code, rec.Body.String())
	}
	assertTooLarge(http.MethodPatch, "/v1/apiaries/"+id, map[string]any{"hive_count": 1001})

	// A value saved before the limit existed.
	if _, err := f.pool.Exec(context.Background(),
		`UPDATE apiaries.apiary_counters SET value = 5000 WHERE apiary_id = $1`, id); err != nil {
		t.Fatalf("seed an old high value: %v", err)
	}
	rec := f.do(t, http.MethodPatch, "/v1/apiaries/"+id, map[string]any{"name": "Sul"})
	if rec.Code != http.StatusOK {
		t.Fatalf("rename status = %d, body = %s", rec.Code, rec.Body.String())
	}
	if got := f.countersFor(t, id); len(got) != 1 || got[0].Value != 5000 {
		t.Fatalf("counters = %+v, want the stored 5000 untouched", got)
	}
}
