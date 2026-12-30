package api

import (
	"encoding/json"
	"log/slog"
	"net/http"
	"time"

	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgxpool"

	sqlcgen "github.com/TiagoJVO/beekeepingit/services/activities/store/sqlc/gen"
	"github.com/TiagoJVO/beekeepingit/services/servicetemplate/logging"
	"github.com/TiagoJVO/beekeepingit/services/servicetemplate/problem"
)

// The export is a file a person keeps (#69, FR-IE-1): every field is always
// written, null included, and no organization or user id.
type exportDTO struct {
	FormatVersion int                   `json:"format_version"`
	Activities    []exportedActivityDTO `json:"activities"`
}

type exportedActivityDTO struct {
	ID         string          `json:"id"`
	ApiaryID   string          `json:"apiary_id"`
	JourneyID  *string         `json:"journey_id"`
	Type       string          `json:"type"`
	OccurredAt string          `json:"occurred_at"`
	Attributes json.RawMessage `json:"attributes"`
	CreatedAt  time.Time       `json:"created_at"`
	UpdatedAt  time.Time       `json:"updated_at"`
}

func exportActivities(pool *pgxpool.Pool) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Cache-Control", "no-store")
		org, _, ok := requireOrg(w, r)
		if !ok {
			return
		}
		fail := func(err error) {
			logging.FromContext(r.Context()).ErrorContext(r.Context(), "export activities failed", slog.Any("error", err))
			problem.Write(w, r, problem.Internal())
		}
		tx, err := pool.BeginTx(r.Context(), pgx.TxOptions{IsoLevel: pgx.RepeatableRead, AccessMode: pgx.ReadOnly})
		if err != nil {
			fail(err)
			return
		}
		defer tx.Rollback(r.Context()) //nolint:errcheck // read-only, nothing to commit
		rows, err := sqlcgen.New(tx).ExportActivities(r.Context(), org)
		if err != nil {
			fail(err)
			return
		}
		out := exportDTO{FormatVersion: 1, Activities: make([]exportedActivityDTO, 0, len(rows))}
		for _, row := range rows {
			var journeyID *string
			if row.JourneyID.Valid {
				id := uuidString(row.JourneyID)
				journeyID = &id
			}
			out.Activities = append(out.Activities, exportedActivityDTO{
				ID:         uuidString(row.ID),
				ApiaryID:   uuidString(row.ApiaryID),
				JourneyID:  journeyID,
				Type:       row.Type,
				OccurredAt: row.OccurredAt.Time.Format(dateLayout),
				Attributes: row.Attributes,
				CreatedAt:  row.CreatedAt.Time.UTC(),
				UpdatedAt:  row.UpdatedAt.Time.UTC(),
			})
		}
		// Encoded before anything is sent: never a truncated file.
		body, err := json.Marshal(out)
		if err != nil {
			fail(err)
			return
		}
		w.Header().Set("Content-Type", "application/json")
		if _, err := w.Write(body); err != nil {
			logging.FromContext(r.Context()).WarnContext(r.Context(), "write export failed", slog.Any("error", err))
		}
	}
}
