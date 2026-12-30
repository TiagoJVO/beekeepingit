package api

import (
	"context"
	"errors"
	"fmt"
	"net/http"

	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgtype"

	sqlcgen "github.com/TiagoJVO/beekeepingit/services/organizations/store/sqlc/gen"
	"github.com/TiagoJVO/beekeepingit/services/servicetemplate/problem"
)

var (
	// errCallerGone -- the caller stopped being a member of the organization
	// while their request was in flight.
	errCallerGone = errors.New("caller is no longer a member of the organization")
	// errCallerNotAdmin -- the caller stopped being an admin meanwhile.
	errCallerNotAdmin = errors.New("caller is no longer an admin of the organization")
	// errOrganizationGone -- the organization was deleted while the request was
	// in flight (#506). It is a pgx.ErrNoRows, which every path already treats
	// as "nothing there".
	errOrganizationGone = fmt.Errorf("organization was deleted: %w", pgx.ErrNoRows)
)

// lockOrganization takes the per-organization lock every transaction on an
// organization starts with.
func lockOrganization(ctx context.Context, txq *sqlcgen.Queries, orgID pgtype.UUID) error {
	_, err := txq.LockOrganizationForUpdate(ctx, orgID)
	if errors.Is(err, pgx.ErrNoRows) {
		return errOrganizationGone
	}
	if err != nil {
		return fmt.Errorf("lock organization: %w", err)
	}
	return nil
}

// recheckAdmin reads the caller's membership again, inside a transaction that
// already holds the organization lock. The check at the top of a request is
// older than anything committed since, including the caller's own removal: an
// admin could start inviting their own address, be removed, then finish the
// request and come back as admin (#459). A platform operator has no membership
// to read and is exempt, on the routes that admit one.
func recheckAdmin(ctx context.Context, txq *sqlcgen.Queries, caller callerMembership) error {
	if caller.AuthorizedVia == authorizedViaPlatformOperator {
		return nil
	}
	current, err := txq.GetActiveMembership(ctx, sqlcgen.GetActiveMembershipParams{
		OrganizationID: caller.OrgID,
		UserID:         caller.UserID,
	})
	switch {
	case errors.Is(err, pgx.ErrNoRows):
		return errCallerGone
	case err != nil:
		return fmt.Errorf("recheck caller membership: %w", err)
	case current.Role != "admin":
		return errCallerNotAdmin
	}
	return nil
}

// writeCallerError answers recheckAdmin's refusals as requireOrgAdmin would
// have, and reports whether it wrote a response.
func writeCallerError(w http.ResponseWriter, r *http.Request, err error) bool {
	switch {
	case errors.Is(err, errCallerGone), errors.Is(err, errOrganizationGone):
		problem.Write(w, r, problem.NotFound("no organisation found for the caller"))
	case errors.Is(err, errCallerNotAdmin):
		problem.Write(w, r, problem.Forbidden("only an organisation admin may perform this action"))
	default:
		return false
	}
	return true
}
