// Package syncrefs finds the ops of a sync batch that edit, or hang from, a
// record the server does not have or has deleted (#990).
package syncrefs

import (
	"fmt"
	"strings"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5/pgtype"
)

// Ref is what one op of a batch says about a record. With neither flag set, the
// op needs the record to be live.
type Ref struct {
	Op      int // the op's index in the batch
	ID      string
	Creates bool // a put of the record itself
	Deletes bool // a delete of the record itself
}

// Refusal is an op to refuse: the record has no row, or (Deleted) a deleted one.
type Refusal struct {
	Op      int
	Deleted bool
}

// Refused returns the ops to refuse. refs are in batch order, all of one kind; a
// malformed id is left to structural validation. existing reports, for each id
// that has a row, whether the row is deleted.
//
// Two ops are let through: one after a put of the record in the same batch, and
// one on a deleted record that a later op of the batch deletes, which is a
// person's own edit and delete sent again.
func Refused(refs []Ref, existing func([]uuid.UUID) (map[uuid.UUID]bool, error)) ([]Refusal, error) {
	created := map[uuid.UUID]bool{}
	lastDelete := map[uuid.UUID]int{}
	var (
		ids []uuid.UUID
		ops []int
	)
	for _, ref := range refs {
		id, err := uuid.Parse(ref.ID)
		switch {
		case err != nil:
		case ref.Creates:
			created[id] = true
		case ref.Deletes:
			lastDelete[id] = ref.Op
		case !created[id]:
			ids = append(ids, id)
			ops = append(ops, ref.Op)
		}
	}
	if len(ids) == 0 {
		return nil, nil
	}
	deleted, err := existing(ids)
	if err != nil {
		return nil, err
	}
	var refused []Refusal
	for i, id := range ids {
		gone, found := deleted[id]
		switch {
		case !found:
			refused = append(refused, Refusal{Op: ops[i]})
		case gone && lastDelete[id] <= ops[i]:
			refused = append(refused, Refusal{Op: ops[i], Deleted: true})
		}
	}
	return refused, nil
}

// Describe is the field error code and message of a refusal, the same in every
// service. field names what refers to the record: "id", or "data.<parent>_id".
func (r Refusal) Describe(field, noun string) (code, message string) {
	name := strings.TrimPrefix(field, "data.")
	if r.Deleted {
		return "deleted", fmt.Sprintf("%s refers to %s that was deleted", name, noun)
	}
	return "not_found", fmt.Sprintf("%s does not refer to %s in this organization", name, noun)
}

// Lookup adapts a "which of these ids exist" query to Refused. read gives a
// row's id and whether it is deleted.
func Lookup[Row any](query func([]pgtype.UUID) ([]Row, error), read func(Row) (pgtype.UUID, bool)) func([]uuid.UUID) (map[uuid.UUID]bool, error) {
	return func(ids []uuid.UUID) (map[uuid.UUID]bool, error) {
		params := make([]pgtype.UUID, len(ids))
		for i, id := range ids {
			params[i] = pgtype.UUID{Bytes: id, Valid: true}
		}
		rows, err := query(params)
		if err != nil {
			return nil, err
		}
		deleted := make(map[uuid.UUID]bool, len(rows))
		for _, row := range rows {
			id, gone := read(row)
			deleted[id.Bytes] = gone
		}
		return deleted, nil
	}
}
