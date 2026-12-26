package api

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"strings"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5/pgtype"

	sqlcgen "github.com/TiagoJVO/beekeepingit/services/apiaries/store/sqlc/gen"
	"github.com/TiagoJVO/beekeepingit/services/servicetemplate/problem"
	"github.com/TiagoJVO/beekeepingit/services/shared/syncrefs"
)

// errMissingRecord fails an apply that got past validate with an edit of a
// record that has no row: never "applied", never an insert. The retry is then
// refused by validate (#990).
var errMissingRecord = errors.New("edit of a record the server does not have")

// refusedEdits refuses the patches of a record, and the counters of an apiary, that the organization has no live row for. Another
// organization's row, deleted or not, answers as an unknown id.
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

	refusedApiaries, err := syncrefs.Refused(apiaries, lookup(func(ids []pgtype.UUID) ([]sqlcgen.ListExistingApiaryIDsRow, error) {
		return q.ListExistingApiaryIDs(ctx, sqlcgen.ListExistingApiaryIDsParams{OrganizationID: org, Ids: ids})
	}, func(row sqlcgen.ListExistingApiaryIDsRow) (pgtype.UUID, bool) { return row.ID, row.Deleted }))
	if err != nil {
		return nil, err
	}
	refusedDeclarations, err := syncrefs.Refused(declarations, lookup(func(ids []pgtype.UUID) ([]sqlcgen.ListExistingStockDeclarationIDsRow, error) {
		return q.ListExistingStockDeclarationIDs(ctx, sqlcgen.ListExistingStockDeclarationIDsParams{OrganizationID: org, Ids: ids})
	}, func(row sqlcgen.ListExistingStockDeclarationIDsRow) (pgtype.UUID, bool) { return row.ID, row.Deleted }))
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
