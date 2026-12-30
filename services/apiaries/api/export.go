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

	sqlcgen "github.com/TiagoJVO/beekeepingit/services/apiaries/store/sqlc/gen"
	"github.com/TiagoJVO/beekeepingit/services/servicetemplate/logging"
	"github.com/TiagoJVO/beekeepingit/services/servicetemplate/problem"
)

// The export is a file a person keeps (#69, FR-IE-1): every field is always
// written, null included, and no organization or user id.
type exportDTO struct {
	FormatVersion     int                      `json:"format_version"`
	Apiaries          []exportedApiaryDTO      `json:"apiaries"`
	StockDeclarations []exportedDeclarationDTO `json:"stock_declarations"`
}

type exportedApiaryDTO struct {
	ID                 string           `json:"id"`
	Name               string           `json:"name"`
	Location           *geoPointDTO     `json:"location"`
	PlaceLabel         *string          `json:"place_label"`
	Notes              *string          `json:"notes"`
	RegistrationNumber *string          `json:"registration_number"`
	Counters           map[string]int32 `json:"counters"`
	CreatedAt          time.Time        `json:"created_at"`
	UpdatedAt          time.Time        `json:"updated_at"`
	DeletedAt          *time.Time       `json:"deleted_at"`
}

type exportedDeclarationDTO struct {
	ID                 string          `json:"id"`
	RegistrationNumber string          `json:"registration_number"`
	DeclaredOn         string          `json:"declared_on"`
	TotalHiveCount     int32           `json:"total_hive_count"`
	Breakdown          json.RawMessage `json:"breakdown"`
	Notes              *string         `json:"notes"`
	CreatedAt          time.Time       `json:"created_at"`
	UpdatedAt          time.Time       `json:"updated_at"`
}

func exportApiaries(pool *pgxpool.Pool) http.HandlerFunc {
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
			logging.FromContext(r.Context()).ErrorContext(r.Context(), "export apiaries failed", slog.Any("error", err))
			problem.Write(w, r, problem.Internal())
			return
		}
		w.Header().Set("Content-Type", "application/json")
		if _, err := w.Write(body); err != nil {
			logging.FromContext(r.Context()).WarnContext(r.Context(), "write export failed", slog.Any("error", err))
		}
	}
}

// readExport reads every table at one point in time.
func readExport(ctx context.Context, pool *pgxpool.Pool, org pgtype.UUID) (exportDTO, error) {
	out := exportDTO{FormatVersion: 1, Apiaries: []exportedApiaryDTO{}, StockDeclarations: []exportedDeclarationDTO{}}
	tx, err := pool.BeginTx(ctx, pgx.TxOptions{IsoLevel: pgx.RepeatableRead, AccessMode: pgx.ReadOnly})
	if err != nil {
		return out, fmt.Errorf("begin tx: %w", err)
	}
	defer tx.Rollback(ctx) //nolint:errcheck // read-only, nothing to commit
	q := sqlcgen.New(tx)

	counterRows, err := q.ExportApiaryCounters(ctx, org)
	if err != nil {
		return out, fmt.Errorf("counters: %w", err)
	}
	counters := map[pgtype.UUID]map[string]int32{}
	for _, c := range counterRows {
		if counters[c.ApiaryID] == nil {
			counters[c.ApiaryID] = map[string]int32{}
		}
		counters[c.ApiaryID][c.CounterType] = c.Value
	}

	apiaries, err := q.ExportApiaries(ctx, org)
	if err != nil {
		return out, fmt.Errorf("apiaries: %w", err)
	}
	for _, a := range apiaries {
		dto := exportedApiaryDTO{
			ID:                 uuidString(a.ID),
			Name:               a.Name,
			Location:           parseGeoJSONPoint(a.LocationGeojson),
			PlaceLabel:         textPtr(a.PlaceLabel),
			Notes:              textPtr(a.Notes),
			RegistrationNumber: textPtr(a.RegistrationNumber),
			Counters:           counters[a.ID],
			CreatedAt:          a.CreatedAt.Time.UTC(),
			UpdatedAt:          a.UpdatedAt.Time.UTC(),
		}
		if dto.Counters == nil {
			dto.Counters = map[string]int32{}
		}
		if a.DeletedAt.Valid {
			deleted := a.DeletedAt.Time.UTC()
			dto.DeletedAt, dto.Notes = &deleted, nil
		}
		out.Apiaries = append(out.Apiaries, dto)
	}

	declarations, err := q.ExportStockDeclarations(ctx, org)
	if err != nil {
		return out, fmt.Errorf("stock declarations: %w", err)
	}
	for _, d := range declarations {
		out.StockDeclarations = append(out.StockDeclarations, exportedDeclarationDTO{
			ID:                 uuidString(d.ID),
			RegistrationNumber: d.RegistrationNumber,
			DeclaredOn:         formatDeclaredOn(d.DeclaredOn),
			TotalHiveCount:     d.TotalHiveCount,
			Breakdown:          json.RawMessage(d.Breakdown),
			Notes:              textPtr(d.Notes),
			CreatedAt:          d.CreatedAt.Time.UTC(),
			UpdatedAt:          d.UpdatedAt.Time.UTC(),
		})
	}
	return out, nil
}
