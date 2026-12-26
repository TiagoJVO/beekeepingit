package api

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"

	"github.com/jackc/pgx/v5/pgtype"

	sqlcgen "github.com/TiagoJVO/beekeepingit/services/journeys/store/sqlc/gen"
	"github.com/TiagoJVO/beekeepingit/services/servicetemplate/problem"
	"github.com/TiagoJVO/beekeepingit/services/shared/syncrefs"
)

// errMissingRecord fails an apply that edits, or hangs from, a record that is
// missing or deleted, or that lost a reference since validate: never "applied"
// and never an insert. The retry is then refused by validate (#990).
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
	refused, err := syncrefs.Refused(refs, syncrefs.Lookup(func(ids []pgtype.UUID) ([]sqlcgen.ListExistingJourneyIDsRow, error) {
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

func refusal(r syncrefs.Refusal, field, noun string) problem.FieldError {
	code, message := r.Describe(field, noun)
	return problem.FieldError{Field: fmt.Sprintf("ops[%d].%s", r.Op, field), Code: code, Message: message}
}
