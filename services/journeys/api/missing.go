package api

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"strings"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5/pgtype"

	sqlcgen "github.com/TiagoJVO/beekeepingit/services/journeys/store/sqlc/gen"
	"github.com/TiagoJVO/beekeepingit/services/servicetemplate/problem"
	"github.com/TiagoJVO/beekeepingit/services/shared/syncrefs"
)

// errMissingRecord fails an apply that got past validate with an edit of a
// record that has no row: never "applied", never an insert. The retry is then
// refused by validate (#990).
var errMissingRecord = errors.New("edit of a record the server does not have")

// refusedEdits refuses the patches of a journey, and the plan items of a journey, that the organization has no live row for. Another
// organization's row, deleted or not, answers as an unknown id.
func refusedEdits(ctx context.Context, q *sqlcgen.Queries, org pgtype.UUID, batch Batch) ([]problem.FieldError, error) {
	var refs []syncrefs.Ref
	for i, op := range batch.Ops {
		switch {
		case op.EntityType == entityTypeJourney:
			refs = append(refs, syncrefs.Ref{Op: i, ID: op.ID, Creates: op.Op == "put", Deletes: op.Op == "delete"})
		case op.EntityType == entityTypeJourneyPlanItem && op.Op == "put":
			var data journeyPlanItemData
			if json.Unmarshal(op.Data, &data) == nil && data.JourneyID != nil {
				refs = append(refs, syncrefs.Ref{Op: i, ID: *data.JourneyID})
			}
		}
	}
	refused, err := syncrefs.Refused(refs, lookup(func(ids []pgtype.UUID) ([]sqlcgen.ListExistingJourneyIDsRow, error) {
		return q.ListExistingJourneyIDs(ctx, sqlcgen.ListExistingJourneyIDsParams{OrganizationID: org, Ids: ids})
	}, func(row sqlcgen.ListExistingJourneyIDsRow) (pgtype.UUID, bool) { return row.ID, row.Deleted }))
	if err != nil {
		return nil, err
	}
	var errs []problem.FieldError
	for _, r := range refused {
		if batch.Ops[r.Op].EntityType == entityTypeJourneyPlanItem {
			errs = append(errs, refusal(r, "data.journey_id", "a journey"))
		} else {
			errs = append(errs, refusal(r, "id", "a journey"))
		}
	}
	return errs, nil
}

// refusal is the field error of one refused op; field names what refers to the
// record: "id", or "data.<parent>_id".
func refusal(r syncrefs.Refusal, field, noun string) problem.FieldError {
	name := strings.TrimPrefix(field, "data.")
	code, message := "not_found", fmt.Sprintf("%s does not refer to %s in this organization", name, noun)
	if r.Deleted {
		code, message = "deleted", fmt.Sprintf("%s refers to %s that was deleted", name, noun)
	}
	return problem.FieldError{Field: fmt.Sprintf("ops[%d].%s", r.Op, field), Code: code, Message: message}
}

// lookup adapts a "which of these ids exist" query to syncrefs.
func lookup[Row any](query func([]pgtype.UUID) ([]Row, error), read func(Row) (pgtype.UUID, bool)) func([]uuid.UUID) (map[uuid.UUID]bool, error) {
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
