// Package api (this file) -- leaving an organization and, for its last member,
// deleting it (#506, FR-ONB-3, FR-TEN-2, FR-HIS-1, D-3). Every decision is
// taken under the organization lock, so a member who joins or leaves after the
// person was warned changes the answer to a 409 instead of the effect.
//
// A deletion removes the organization, its memberships and invitations at once
// and leaves a row in pending_purges; the nightly purge job erases the rest of
// its data, history included, as each schema's owner (history.md §7.1).
package api

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"log/slog"
	"net/http"
	"time"

	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgtype"
	"github.com/jackc/pgx/v5/pgxpool"

	sqlcgen "github.com/TiagoJVO/beekeepingit/services/organizations/store/sqlc/gen"
	"github.com/TiagoJVO/beekeepingit/services/servicetemplate/authn"
	"github.com/TiagoJVO/beekeepingit/services/servicetemplate/logging"
	"github.com/TiagoJVO/beekeepingit/services/servicetemplate/problem"
	"github.com/TiagoJVO/beekeepingit/services/shared/history"
)

// The LeaveOutcome values of the contract.
const (
	outcomeLeave              = "leave"
	outcomeHandOverFirst      = "hand_over_first"
	outcomeDeleteOrganization = "delete_organization"
)

var errOutcomeChanged = errors.New("api: leaving no longer does what the caller saw")

// LeaveCheckResponse is the LeaveCheck schema.
type LeaveCheckResponse struct {
	Outcome     string `json:"outcome"`
	MemberCount int64  `json:"member_count"`
}

type leaveRequest struct {
	ExpectedOutcome string `json:"expected_outcome"`
}

// verifiedEmail is the token's address, or "" when the token does not vouch for
// it. Never identity's stored copy (see ResolvedUser).
func verifiedEmail(r *http.Request) string {
	claims, ok := authn.FromContext(r.Context())
	if !ok || !claims.EmailVerified {
		return ""
	}
	return claims.Email
}

// leaveOutcome says what leaving would do to the caller's membership now.
func leaveOutcome(ctx context.Context, q *sqlcgen.Queries, orgID, userID pgtype.UUID) (string, int64, sqlcgen.OrganizationsMembership, error) {
	var none sqlcgen.OrganizationsMembership
	current, err := q.GetActiveMembership(ctx, sqlcgen.GetActiveMembershipParams{OrganizationID: orgID, UserID: userID})
	if errors.Is(err, pgx.ErrNoRows) {
		return "", 0, none, errCallerGone
	}
	if err != nil {
		return "", 0, none, fmt.Errorf("get caller membership: %w", err)
	}
	members, err := q.CountActiveMembers(ctx, orgID)
	if err != nil {
		return "", 0, none, fmt.Errorf("count members: %w", err)
	}
	if members == 1 {
		return outcomeDeleteOrganization, members, current, nil
	}
	switch err := guardLastAdmin(ctx, q, orgID, current.Role); {
	case errors.Is(err, errLastAdmin):
		return outcomeHandOverFirst, members, current, nil
	case err != nil:
		return "", 0, none, err
	}
	return outcomeLeave, members, current, nil
}

// departTx ends caller's membership as they expected it to, or refuses. It
// reports whether the organization was deleted. Must run in a transaction that
// holds the organization lock.
func departTx(ctx context.Context, txq *sqlcgen.Queries, orgID, userID pgtype.UUID, expected, address string) (bool, error) {
	outcome, _, current, err := leaveOutcome(ctx, txq, orgID, userID)
	if err != nil {
		return false, err
	}
	if outcome == outcomeHandOverFirst {
		return false, errLastAdmin
	}
	if outcome != expected {
		return false, errOutcomeChanged
	}
	deleted := outcome == outcomeDeleteOrganization
	if deleted {
		err = deleteOrganizationTx(ctx, txq, orgID, userID)
	} else {
		err = leaveTx(ctx, txq, current, address)
	}
	if err != nil || address == "" {
		return deleted, err
	}
	// Nobody is moved by surprise: what was already waiting elsewhere now needs
	// an explicit accept. After the deletion's daily-ceiling lock: a resend
	// holds that one while it writes an invitation.
	if err := txq.RequireAcceptanceElsewhere(ctx, sqlcgen.RequireAcceptanceElsewhereParams{
		OrganizationID: orgID, Email: address,
	}); err != nil {
		return false, fmt.Errorf("require acceptance elsewhere: %w", err)
	}
	return deleted, nil
}

// leaveTx removes the caller's membership while others stay, and withdraws the
// organization's pending invitation to their address, as a removal does.
func leaveTx(ctx context.Context, txq *sqlcgen.Queries, current sqlcgen.OrganizationsMembership, address string) error {
	orgID, userID := current.OrganizationID, current.UserID
	now := pgtype.Timestamptz{Time: time.Now().UTC(), Valid: true}
	removed, err := txq.RemoveMembership(ctx, sqlcgen.RemoveMembershipParams{OrganizationID: orgID, UserID: userID})
	if err != nil {
		return fmt.Errorf("remove membership: %w", err)
	}
	if err := writeAuditLog(ctx, txq, orgID, entityTypeMembership, removed.ID, userID, actorScopeMember, now,
		history.ChangeUpdate, membershipFields(current), membershipFields(removed)); err != nil {
		return fmt.Errorf("write membership audit log: %w", err)
	}
	if address == "" {
		return nil
	}
	return withdrawInvitations(ctx, txq, callerMembership{OrgID: orgID, UserID: userID}, address, now)
}

// deleteOrganizationTx removes the organization and orders the purge of the
// rest. No history row: nothing of the organization is kept.
func deleteOrganizationTx(ctx context.Context, txq *sqlcgen.Queries, orgID, userID pgtype.UUID) error {
	// Its emails still count against the daily ceiling (#417); the lock order
	// is the send path's.
	if err := txq.LockInvitationDailyCeiling(ctx); err != nil {
		return fmt.Errorf("lock the daily invitation ceiling: %w", err)
	}
	now, err := txq.DatabaseNow(ctx)
	if err != nil {
		return fmt.Errorf("read database time: %w", err)
	}
	since := pgtype.Timestamptz{Time: now.Time.Add(-dailyCeilingWindow), Valid: true}
	if err := txq.KeepDeliveryTimes(ctx, sqlcgen.KeepDeliveryTimesParams{OrganizationID: orgID, Since: since}); err != nil {
		return fmt.Errorf("keep delivery times: %w", err)
	}
	if err := txq.DeleteOrganizationInvitations(ctx, orgID); err != nil {
		return fmt.Errorf("delete invitations: %w", err)
	}
	if err := txq.DeleteOrganizationMemberships(ctx, orgID); err != nil {
		return fmt.Errorf("delete memberships: %w", err)
	}
	if err := txq.DeleteOrganization(ctx, orgID); err != nil {
		return fmt.Errorf("delete organization: %w", err)
	}
	if err := txq.InsertPendingPurge(ctx, sqlcgen.InsertPendingPurgeParams{OrganizationID: orgID, DeletedBy: userID}); err != nil {
		return fmt.Errorf("order the purge: %w", err)
	}
	return nil
}

// logDeletion is the audit record of a full deletion (history.md §7.4).
func logDeletion(ctx context.Context, orgID, userID pgtype.UUID) {
	logging.FromContext(ctx).InfoContext(ctx, "organization deleted",
		slog.String("organization_id", uuidString(orgID)),
		slog.String("user_id", uuidString(userID)))
}

// writeDepartureError answers departTx's refusals, and reports whether it wrote
// a response.
func writeDepartureError(w http.ResponseWriter, r *http.Request, err error) bool {
	conflict := func(code, detail string) {
		problem.Write(w, r, problem.Problem{Title: "Conflict", Status: http.StatusConflict, Code: code, Detail: detail})
	}
	switch {
	case errors.Is(err, errLastAdmin):
		conflict("organization.last_admin", "make another member an admin before you leave")
	case errors.Is(err, errOutcomeChanged):
		conflict("organization.outcome_changed", "the organisation changed; check again what leaving does")
	default:
		return writeCallerError(w, r, err)
	}
	return true
}

func leaveCheckHandler(q *sqlcgen.Queries, resolver UserResolver) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		member, ok := requireOrgMember(w, r, q, resolver)
		if !ok {
			return
		}
		outcome, members, _, err := leaveOutcome(r.Context(), q, member.OrgID, member.UserID)
		if writeCallerError(w, r, err) {
			return
		}
		if err != nil {
			logging.FromContext(r.Context()).ErrorContext(r.Context(), "leave check failed", slog.Any("error", err))
			problem.Write(w, r, problem.Internal())
			return
		}
		writeJSON(w, r, http.StatusOK, LeaveCheckResponse{Outcome: outcome, MemberCount: members})
	}
}

func leaveHandler(pool *pgxpool.Pool, q *sqlcgen.Queries, resolver UserResolver) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		member, ok := requireOrgMember(w, r, q, resolver)
		if !ok {
			return
		}
		r.Body = http.MaxBytesReader(w, r.Body, maxWriteBodyBytes)
		var body leaveRequest
		if err := json.NewDecoder(r.Body).Decode(&body); err != nil {
			problem.Write(w, r, problem.ValidationFailed("request body must be valid JSON"))
			return
		}
		if body.ExpectedOutcome != outcomeLeave && body.ExpectedOutcome != outcomeDeleteOrganization {
			problem.Write(w, r, problem.ValidationFailed("one or more fields are invalid", problem.FieldError{
				Field: "expected_outcome", Code: "invalid", Message: "expected_outcome must be leave or delete_organization",
			}))
			return
		}

		var deleted bool
		txErr := withTx(r.Context(), pool, func(tx pgx.Tx) error {
			txq := q.WithTx(tx)
			if err := lockOrganization(r.Context(), txq, member.OrgID); err != nil {
				return err
			}
			var err error
			deleted, err = departTx(r.Context(), txq, member.OrgID, member.UserID, body.ExpectedOutcome, verifiedEmail(r))
			return err
		})
		if writeDepartureError(w, r, txErr) {
			return
		}
		if txErr != nil {
			logging.FromContext(r.Context()).ErrorContext(r.Context(), "leave organization failed", slog.Any("error", txErr))
			problem.Write(w, r, problem.Internal())
			return
		}
		if deleted {
			logDeletion(r.Context(), member.OrgID, member.UserID)
		}
		w.WriteHeader(http.StatusNoContent)
	}
}
