package api

import (
	"log/slog"
	"net/http"

	"github.com/jackc/pgx/v5/pgxpool"

	sqlcgen "github.com/TiagoJVO/beekeepingit/services/organizations/store/sqlc/gen"
	"github.com/TiagoJVO/beekeepingit/services/servicetemplate/logging"
	"github.com/TiagoJVO/beekeepingit/services/servicetemplate/problem"
)

// PurgeStatusPath is served without a token, outside the authenticated router.
const PurgeStatusPath = "/v1/organizations/purge-status"

// PurgeStatusResponse is the PurgeStatus schema: no identifier and no count.
type PurgeStatusResponse struct {
	Overdue bool `json:"overdue"`
}

// PurgeStatus answers the daily maintenance check (#506, NFR-OBS-1): whether a
// deleted organization has waited more than 36 hours for its data to be erased,
// or a nightly job has not finished for as long.
func PurgeStatus(pool *pgxpool.Pool) http.HandlerFunc {
	q := sqlcgen.New(pool)
	return func(w http.ResponseWriter, r *http.Request) {
		overdue, err := q.HasOverduePurge(r.Context())
		if err != nil {
			logging.FromContext(r.Context()).ErrorContext(r.Context(), "read purge status failed", slog.Any("error", err))
			problem.Write(w, r, problem.Internal())
			return
		}
		writeJSON(w, r, http.StatusOK, PurgeStatusResponse{Overdue: overdue})
	}
}
