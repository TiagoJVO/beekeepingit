package api

import (
	"context"
	"errors"
	"fmt"

	"github.com/jackc/pgx/v5/pgtype"

	sqlcgen "github.com/TiagoJVO/beekeepingit/services/activities/store/sqlc/gen"
	"github.com/TiagoJVO/beekeepingit/services/servicetemplate/problem"
	"github.com/TiagoJVO/beekeepingit/services/shared/syncrefs"
)

// errMissingRecord fails an apply that edits, or hangs from, a record that is
// missing or deleted, or that lost a reference since validate: never "applied"
// and never an insert. The retry is then refused by validate (#990).
var errMissingRecord = errors.New("edit of a record the server does not have")

// refusedEdits refuses the patches of an activity that the organization has no live
// row for, and the puts of an id another organization uses. Another
// organization's row, deleted or not, answers as an unknown id.
func refusedEdits(ctx context.Context, q *sqlcgen.Queries, org pgtype.UUID, batch Batch) ([]problem.FieldError, error) {
	var refs []syncrefs.Ref
	for i, op := range batch.Ops {
		if op.EntityType == entityTypeActivity {
			refs = append(refs, syncrefs.Ref{Op: i, ID: op.ID, Creates: op.Op == "put", Deletes: op.Op == "delete"})
		}
	}
	refused, err := syncrefs.Refused(refs, syncrefs.Lookup(func(ids []pgtype.UUID) ([]sqlcgen.ListExistingActivityIDsRow, error) {
		return q.ListExistingActivityIDs(ctx, sqlcgen.ListExistingActivityIDsParams{OrganizationID: org, Ids: ids})
	}, func(row sqlcgen.ListExistingActivityIDsRow) (pgtype.UUID, bool) { return row.ID, row.Deleted }), syncrefs.Taken(func(ids []pgtype.UUID) ([]pgtype.UUID, error) {
		return q.ListTakenActivityIDs(ctx, sqlcgen.ListTakenActivityIDsParams{OrganizationID: org, Ids: ids})
	}))
	if err != nil {
		return nil, err
	}
	var errs []problem.FieldError
	for _, r := range refused {
		errs = append(errs, refusal(r, "id", "an activity"))
	}
	return errs, nil
}

func refusal(r syncrefs.Refusal, field, noun string) problem.FieldError {
	code, message := r.Describe(field, noun)
	return problem.FieldError{Field: fmt.Sprintf("ops[%d].%s", r.Op, field), Code: code, Message: message}
}
