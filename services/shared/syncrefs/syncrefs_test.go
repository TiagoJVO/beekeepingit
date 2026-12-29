package syncrefs_test

import (
	"errors"
	"slices"
	"testing"

	"github.com/google/uuid"

	"github.com/TiagoJVO/beekeepingit/services/shared/syncrefs"
)

func TestRefused(t *testing.T) {
	live, unknown, created := uuid.New(), uuid.New(), uuid.New()
	gone, goneHere := uuid.New(), uuid.New()
	refs := []syncrefs.Ref{
		{Op: 0, ID: live.String()},
		{Op: 1, ID: unknown.String()},
		{Op: 2, ID: created.String()}, // before its put
		{Op: 3, ID: created.String(), Creates: true},
		{Op: 4, ID: created.String()},
		{Op: 5, ID: "not a uuid"},
		{Op: 6, ID: gone.String()},
		{Op: 7, ID: goneHere.String()}, // this batch deletes it too: a re-send
		{Op: 8, ID: goneHere.String(), Deletes: true},
		{Op: 9, ID: gone.String(), Deletes: true}, // before the edit below
		{Op: 10, ID: gone.String()},
	}
	got, err := syncrefs.Refused(refs, func([]uuid.UUID) (map[uuid.UUID]bool, error) {
		return map[uuid.UUID]bool{live: false, gone: true, goneHere: true}, nil
	}, noneTaken)
	want := []syncrefs.Refusal{{Op: 1}, {Op: 2}, {Op: 10, Deleted: true}}
	// Op 6 has a later delete in the batch, so it passes too.
	if err != nil || !slices.Equal(got, want) {
		t.Fatalf("Refused = %v, %v, want %v", got, err, want)
	}
}

func TestRefused_NothingToLookUp(t *testing.T) {
	_, err := syncrefs.Refused([]syncrefs.Ref{{ID: uuid.NewString(), Creates: true}}, func([]uuid.UUID) (map[uuid.UUID]bool, error) {
		return nil, errors.New("must not be called")
	}, noneTaken)
	if err != nil {
		t.Fatal(err)
	}
}

// A put of an id another organization uses is refused, and so is what follows it.
func TestRefused_PutOfATakenID(t *testing.T) {
	taken, free := uuid.New(), uuid.New()
	got, err := syncrefs.Refused([]syncrefs.Ref{
		{Op: 0, ID: taken.String(), Creates: true},
		{Op: 1, ID: taken.String()},
		{Op: 2, ID: free.String(), Creates: true},
		{Op: 3, ID: free.String()},
	}, func([]uuid.UUID) (map[uuid.UUID]bool, error) {
		return map[uuid.UUID]bool{}, nil
	}, func(ids []uuid.UUID) (map[uuid.UUID]bool, error) {
		if !slices.Equal(ids, []uuid.UUID{taken, free}) {
			t.Fatalf("taken asked for %v", ids)
		}
		return map[uuid.UUID]bool{taken: true}, nil
	})
	if want := []syncrefs.Refusal{{Op: 0}, {Op: 1}}; err != nil || !slices.Equal(got, want) {
		t.Fatalf("Refused = %v, %v, want %v", got, err, want)
	}
}

func TestRefused_TakenLookupFails(t *testing.T) {
	failed := errors.New("no database")
	_, err := syncrefs.Refused([]syncrefs.Ref{{ID: uuid.NewString(), Creates: true}}, nil,
		func([]uuid.UUID) (map[uuid.UUID]bool, error) { return nil, failed })
	if !errors.Is(err, failed) {
		t.Fatalf("err = %v, want %v", err, failed)
	}
}

func noneTaken([]uuid.UUID) (map[uuid.UUID]bool, error) { return nil, nil }

func TestRefusalDescribe(t *testing.T) {
	code, message := syncrefs.Refusal{}.Describe("data.apiary_id", "an apiary")
	if code != "not_found" || message != "apiary_id does not refer to an apiary in this organization" {
		t.Fatalf("Describe = %q, %q", code, message)
	}
	code, message = syncrefs.Refusal{Deleted: true}.Describe("id", "a todo")
	if code != "deleted" || message != "id refers to a todo that was deleted" {
		t.Fatalf("Describe = %q, %q", code, message)
	}
}
