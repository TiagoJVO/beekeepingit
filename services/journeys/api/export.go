package api

import (
	"context"
	"encoding/json"
	"fmt"
	"log/slog"
	"net/http"
	"time"

	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgtype"
	"github.com/jackc/pgx/v5/pgxpool"

	sqlcgen "github.com/TiagoJVO/beekeepingit/services/journeys/store/sqlc/gen"
	"github.com/TiagoJVO/beekeepingit/services/servicetemplate/logging"
	"github.com/TiagoJVO/beekeepingit/services/servicetemplate/problem"
)

// The export is a file a person keeps (#69, FR-IE-1): every field is always
// written, null included, and no organization or user id.
type exportDTO struct {
	FormatVersion int                  `json:"format_version"`
	Journeys      []exportedJourneyDTO `json:"journeys"`
}

type exportedJourneyDTO struct {
	ID                string          `json:"id"`
	Name              string          `json:"name"`
	MainActivityType  string          `json:"main_activity_type"`
	Status            string          `json:"status"`
	DefaultAttributes json.RawMessage `json:"default_attributes"`
	ApiaryIDs         []string        `json:"apiary_ids"`
	CreatedAt         time.Time       `json:"created_at"`
	UpdatedAt         time.Time       `json:"updated_at"`
	DeletedAt         *time.Time      `json:"deleted_at"`
}

func exportJourneys(pool *pgxpool.Pool) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Cache-Control", "no-store")
		org, _, ok := requireOrg(w, r)
		if !ok {
			return
		}
		// Encoded before anything is sent, so a failure is a Problem and never
		// a truncated file.
		out, err := readExport(r.Context(), pool, org)
		var body []byte
		if err == nil {
			body, err = json.Marshal(out)
		}
		if err != nil {
			logging.FromContext(r.Context()).ErrorContext(r.Context(), "export journeys failed", slog.Any("error", err))
			problem.Write(w, r, problem.Internal())
			return
		}
		w.Header().Set("Content-Type", "application/json")
		if _, err := w.Write(body); err != nil {
			logging.FromContext(r.Context()).WarnContext(r.Context(), "write export failed", slog.Any("error", err))
		}
	}
}

// readExport reads both tables at one point in time.
func readExport(ctx context.Context, pool *pgxpool.Pool, org pgtype.UUID) (exportDTO, error) {
	out := exportDTO{FormatVersion: 1, Journeys: []exportedJourneyDTO{}}
	tx, err := pool.BeginTx(ctx, pgx.TxOptions{IsoLevel: pgx.RepeatableRead, AccessMode: pgx.ReadOnly})
	if err != nil {
		return out, fmt.Errorf("begin tx: %w", err)
	}
	defer tx.Rollback(ctx) //nolint:errcheck // read-only, nothing to commit
	q := sqlcgen.New(tx)

	items, err := q.ExportJourneyPlanItems(ctx, org)
	if err != nil {
		return out, fmt.Errorf("plan items: %w", err)
	}
	planned := map[pgtype.UUID][]string{}
	for _, item := range items {
		planned[item.JourneyID] = append(planned[item.JourneyID], uuidString(item.ApiaryID))
	}

	journeys, err := q.ExportJourneys(ctx, org)
	if err != nil {
		return out, fmt.Errorf("journeys: %w", err)
	}
	for _, j := range journeys {
		dto := exportedJourneyDTO{
			ID:                uuidString(j.ID),
			Name:              j.Name,
			MainActivityType:  j.MainActivityType,
			Status:            j.Status,
			DefaultAttributes: j.DefaultAttributes,
			ApiaryIDs:         planned[j.ID],
			CreatedAt:         j.CreatedAt.Time.UTC(),
			UpdatedAt:         j.UpdatedAt.Time.UTC(),
		}
		if dto.ApiaryIDs == nil {
			dto.ApiaryIDs = []string{}
		}
		if j.DeletedAt.Valid {
			deleted := j.DeletedAt.Time.UTC()
			dto.DeletedAt = &deleted
		}
		out.Journeys = append(out.Journeys, dto)
	}
	return out, nil
}
