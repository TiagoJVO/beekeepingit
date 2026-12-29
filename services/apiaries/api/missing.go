package api

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"

	"github.com/jackc/pgx/v5/pgtype"

	sqlcgen "github.com/TiagoJVO/beekeepingit/services/apiaries/store/sqlc/gen"
	"github.com/TiagoJVO/beekeepingit/services/servicetemplate/problem"
	"github.com/TiagoJVO/beekeepingit/services/shared/syncrefs"
)

// errMissingRecord fails an apply that edits, or hangs from, a record that is
// missing or deleted, or that lost a reference since validate: never "applied"
// and never an insert. The retry is then refused by validate (#990).
var errMissingRecord = errors.New("edit of a record the server does not have")

// refusedEdits refuses the patches of a record, and the counters of an apiary,
// that the organization has no live row for, and the puts of an id another
// organization uses. Another organization's row, deleted or not, answers as an
// unknown id.
func refusedEdits(ctx context.Context, q *sqlcgen.Queries, org pgtype.UUID, batch Batch) ([]problem.FieldError, error) {
	var apiaries, declarations []syncrefs.Ref
	for i, op := range batch.Ops {
		ref := syncrefs.Ref{Op: i, ID: op.ID, Creates: op.Op == "put", Deletes: op.Op == "delete"}
		switch op.EntityType {
		case entityTypeApiary:
			apiaries = append(apiaries, ref)
		case entityTypeStockDeclaration:
			declarations = append(declarations, ref)
		case entityTypeApiaryCounter:
			var data counterData
			if json.Unmarshal(op.Data, &data) == nil && data.ApiaryID != nil {
				apiaries = append(apiaries, syncrefs.Ref{Op: i, ID: *data.ApiaryID})
			}
		}
	}

	refusedApiaries, err := syncrefs.Refused(apiaries, syncrefs.Lookup(func(ids []pgtype.UUID) ([]sqlcgen.ListExistingApiaryIDsRow, error) {
		return q.ListExistingApiaryIDs(ctx, sqlcgen.ListExistingApiaryIDsParams{OrganizationID: org, Ids: ids})
	}, func(row sqlcgen.ListExistingApiaryIDsRow) (pgtype.UUID, bool) { return row.ID, row.Deleted }), syncrefs.Taken(func(ids []pgtype.UUID) ([]pgtype.UUID, error) {
		return q.ListTakenApiaryIDs(ctx, sqlcgen.ListTakenApiaryIDsParams{OrganizationID: org, Ids: ids})
	}))
	if err != nil {
		return nil, err
	}
	refusedDeclarations, err := syncrefs.Refused(declarations, syncrefs.Lookup(func(ids []pgtype.UUID) ([]sqlcgen.ListExistingStockDeclarationIDsRow, error) {
		return q.ListExistingStockDeclarationIDs(ctx, sqlcgen.ListExistingStockDeclarationIDsParams{OrganizationID: org, Ids: ids})
	}, func(row sqlcgen.ListExistingStockDeclarationIDsRow) (pgtype.UUID, bool) { return row.ID, row.Deleted }), syncrefs.Taken(func(ids []pgtype.UUID) ([]pgtype.UUID, error) {
		return q.ListTakenStockDeclarationIDs(ctx, sqlcgen.ListTakenStockDeclarationIDsParams{OrganizationID: org, Ids: ids})
	}))
	if err != nil {
		return nil, err
	}

	var errs []problem.FieldError
	for _, r := range refusedApiaries {
		if batch.Ops[r.Op].EntityType == entityTypeApiaryCounter {
			errs = append(errs, refusal(r, "data.apiary_id", "an apiary"))
		} else {
			errs = append(errs, refusal(r, "id", "an apiary"))
		}
	}
	for _, r := range refusedDeclarations {
		errs = append(errs, refusal(r, "id", "a stock declaration"))
	}
	return errs, nil
}

func refusal(r syncrefs.Refusal, field, noun string) problem.FieldError {
	code, message := r.Describe(field, noun)
	return problem.FieldError{Field: fmt.Sprintf("ops[%d].%s", r.Op, field), Code: code, Message: message}
}
