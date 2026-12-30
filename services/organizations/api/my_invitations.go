// Package api (this file) -- the invitations waiting for the caller's own
// address, and accepting one, which for somebody who belongs to an organization
// is a switch: the leave and the join are one transaction (#506, FR-ONB-3, D-3).
package api

import (
	"bytes"
	"encoding/json"
	"errors"
	"fmt"
	"log/slog"
	"net/http"
	"slices"
	"time"

	"github.com/go-chi/chi/v5"
	"github.com/google/uuid"
	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgtype"
	"github.com/jackc/pgx/v5/pgxpool"

	sqlcgen "github.com/TiagoJVO/beekeepingit/services/organizations/store/sqlc/gen"
	"github.com/TiagoJVO/beekeepingit/services/servicetemplate/logging"
	"github.com/TiagoJVO/beekeepingit/services/servicetemplate/problem"
)

// errNotThatOrganization -- the caller's organization is not the one the
// request says they are leaving.
var errNotThatOrganization = errors.New("api: caller is not in the organization they named")

// MyInvitationResponse is the MyInvitation schema: what the invited person may
// see of an organization they do not belong to yet.
type MyInvitationResponse struct {
	ID               string    `json:"id"`
	OrganizationName string    `json:"organization_name"`
	Role             string    `json:"role"`
	CreatedAt        time.Time `json:"created_at"`
}

type myInvitationList struct {
	Data []MyInvitationResponse `json:"data"`
	Page pageResponse           `json:"page"`
}

type invitationAcceptRequest struct {
	LeavingOrganizationID *string `json:"leaving_organization_id"`
	ExpectedOutcome       *string `json:"expected_outcome"`
}

func listMyInvitationsHandler(q *sqlcgen.Queries, resolver UserResolver) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		_, userID, ok := resolveCaller(w, r, resolver)
		if !ok {
			return
		}
		limit, cursor, ok := parsePage(w, r)
		if !ok {
			return
		}
		out := myInvitationList{Data: []MyInvitationResponse{}, Page: pageResponse{Limit: limit}}
		address := verifiedEmail(r)
		if address == "" {
			writeJSON(w, r, http.StatusOK, out)
			return
		}
		rows, err := q.ListInvitationsForAddress(r.Context(), sqlcgen.ListInvitationsForAddressParams{
			Email: address, UserID: userID, Cursor: cursor, Limit: int32(limit + 1), //nolint:gosec // clamped to [1,200]
		})
		if err != nil {
			logging.FromContext(r.Context()).ErrorContext(r.Context(), "list my invitations failed", slog.Any("error", err))
			problem.Write(w, r, problem.Internal())
			return
		}
		if len(rows) > limit {
			next := uuidString(rows[limit-1].ID)
			out.Page.NextCursor = &next
			rows = rows[:limit]
		}
		for _, row := range rows {
			out.Data = append(out.Data, MyInvitationResponse{
				ID: uuidString(row.ID), OrganizationName: row.OrganizationName, Role: row.Role, CreatedAt: row.CreatedAt.Time,
			})
		}
		writeJSON(w, r, http.StatusOK, out)
	}
}

// parseAccept reads the InvitationAccept body: leaving is invalid (zero) for a
// caller who says they have no organization.
func parseAccept(w http.ResponseWriter, r *http.Request) (leaving pgtype.UUID, expected string, ok bool) {
	r.Body = http.MaxBytesReader(w, r.Body, maxWriteBodyBytes)
	var body invitationAcceptRequest
	if err := json.NewDecoder(r.Body).Decode(&body); err != nil {
		problem.Write(w, r, problem.ValidationFailed("request body must be valid JSON"))
		return leaving, "", false
	}
	var fieldErrs []problem.FieldError
	if body.LeavingOrganizationID != nil {
		id, err := uuid.Parse(*body.LeavingOrganizationID)
		if err != nil {
			fieldErrs = append(fieldErrs, problem.FieldError{Field: "leaving_organization_id", Code: "invalid", Message: "must be a UUID"})
		}
		leaving = pgtype.UUID{Bytes: id, Valid: true}
	}
	if body.ExpectedOutcome != nil {
		expected = *body.ExpectedOutcome
	}
	valid := expected == outcomeLeave || expected == outcomeDeleteOrganization
	if (body.LeavingOrganizationID == nil && body.ExpectedOutcome != nil) || (body.LeavingOrganizationID != nil && !valid) {
		fieldErrs = append(fieldErrs, problem.FieldError{Field: "expected_outcome", Code: "invalid",
			Message: "must be leave or delete_organization with an organisation to leave, and null without one"})
	}
	if len(fieldErrs) > 0 {
		problem.Write(w, r, problem.ValidationFailed("one or more fields are invalid", fieldErrs...))
		return leaving, "", false
	}
	return leaving, expected, true
}

func acceptMyInvitationHandler(pool *pgxpool.Pool, q *sqlcgen.Queries, resolver UserResolver) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		_, userID, ok := resolveCaller(w, r, resolver)
		if !ok {
			return
		}
		leaving, expected, ok := parseAccept(w, r)
		if !ok {
			return
		}
		// One answer for every reason the invitation is not this caller's to
		// accept.
		unavailable := func() { problem.Write(w, r, problem.NotFound("invitation not found")) }
		id, err := uuid.Parse(chi.URLParam(r, "invitationId"))
		address := verifiedEmail(r)
		if err != nil || address == "" {
			unavailable()
			return
		}
		fail := func(err error) {
			logging.FromContext(r.Context()).ErrorContext(r.Context(), "accept invitation failed", slog.Any("error", err))
			problem.Write(w, r, problem.Internal())
		}
		lookup := sqlcgen.GetInvitationForAddressParams{ID: pgtype.UUID{Bytes: id, Valid: true}, Email: address, UserID: userID}
		found, err := q.GetInvitationForAddress(r.Context(), lookup)
		if errors.Is(err, pgx.ErrNoRows) {
			unavailable()
			return
		}
		if err != nil {
			fail(err)
			return
		}
		if current, err := activeMembershipFor(r.Context(), q, userID); err == nil && current.OrgID == found.OrganizationID {
			unavailable()
			return
		} else if err != nil && !errors.Is(err, pgx.ErrNoRows) {
			fail(err)
			return
		}

		var (
			membership callerMembership
			deleted    bool
		)
		txErr := withTx(r.Context(), pool, func(tx pgx.Tx) error {
			txq := q.WithTx(tx)

			// Both organizations, in id order: two opposite switches then
			// cannot deadlock.
			locks := []pgtype.UUID{found.OrganizationID}
			if leaving.Valid {
				locks = append(locks, leaving)
			}
			slices.SortFunc(locks, func(a, b pgtype.UUID) int { return bytes.Compare(a.Bytes[:], b.Bytes[:]) })
			for _, orgID := range locks {
				// A deleted organization shows below: its invitation is gone,
				// or the caller is no longer in it.
				if err := lockOrganization(r.Context(), txq, orgID); err != nil && !errors.Is(err, errOrganizationGone) {
					return err
				}
			}

			invitation, err := txq.GetInvitationForAddress(r.Context(), lookup)
			if err != nil {
				return fmt.Errorf("get invitation: %w", err) // pgx.ErrNoRows -> 404
			}
			current, err := activeMembershipFor(r.Context(), txq, userID)
			switch {
			case errors.Is(err, pgx.ErrNoRows):
				if leaving.Valid {
					return errNotThatOrganization
				}
			case err != nil:
				return fmt.Errorf("get caller membership: %w", err)
			case !leaving.Valid || current.OrgID != leaving:
				return errNotThatOrganization
			default:
				if deleted, err = departTx(r.Context(), txq, leaving, userID, expected, address); err != nil {
					return err
				}
			}
			membership, err = acceptInvitationTx(r.Context(), txq, invitationRow(invitation), userID)
			return err
		})
		switch {
		case errors.Is(txErr, errNotThatOrganization), isUniqueViolation(txErr):
			problem.Write(w, r, problem.Conflict("your organisation is not the one named; check again"))
			return
		case errors.Is(txErr, pgx.ErrNoRows):
			unavailable()
			return
		}
		if writeDepartureError(w, r, txErr) {
			return
		}
		if txErr != nil {
			fail(txErr)
			return
		}
		if deleted {
			logDeletion(r.Context(), leaving, userID)
		}

		org, err := q.GetOrganization(r.Context(), membership.OrgID)
		if err != nil {
			fail(err)
			return
		}
		w.Header().Set("ETag", etagFor(org.UpdatedAt))
		writeJSON(w, r, http.StatusOK, toOrganizationResponse(sqlcgen.OrganizationsOrganization(org), membership.Role))
	}
}
