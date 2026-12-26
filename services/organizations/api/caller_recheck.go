package api

import (
	"context"
	"errors"
	"fmt"
	"net/http"

	"github.com/jackc/pgx/v5"

	sqlcgen "github.com/TiagoJVO/beekeepingit/services/organizations/store/sqlc/gen"
	"github.com/TiagoJVO/beekeepingit/services/servicetemplate/problem"
)

var (
	// errCallerGone -- the caller stopped being a member of the organization
	// while their request was in flight.
	errCallerGone = errors.New("caller is no longer a member of the organization")
	// errCallerNotAdmin -- the caller stopped being an admin meanwhile.
	errCallerNotAdmin = errors.New("caller is no longer an admin of the organization")
)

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
	case errors.Is(err, errCallerGone):
		problem.Write(w, r, problem.NotFound("no organization found for the caller"))
	case errors.Is(err, errCallerNotAdmin):
		problem.Write(w, r, problem.Forbidden("only an organization admin may perform this action"))
	default:
		return false
	}
	return true
}
