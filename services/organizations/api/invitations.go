// Package api (this file) -- member listing + email invitations (FR-ONB-3,
// FR-TEN-2, NFR-ROL-1, D-3, #27). The member-names roster is for any active
// member; every other route here is admin-only within the caller's own org
// (auth.md section 5.3: "member/invitation endpoints are admin-only, 403 for a
// user"). Each asserts {orgId} matches the caller's own resolved org before
// doing anything else (ADR-0002 -- the path never widens scope; a caller from a
// *different* org gets 404, matching organizations.go's getOrganization, since
// there's nothing to reveal about another org's existence to a non-member).
// A verified platform operator may also act on any org on the member routes and
// on creating an invitation, but not on listing, resending or withdrawing
// invitations (platform_authz.go, ADR-0021).
//
// acceptPendingInvitationByEmail (called from organizations.go's
// getMyOrganization) is the other half of the invitation lifecycle: it is
// not itself an HTTP handler, just the accept-on-login step "an invited user
// who logs in is joined to the inviting organization" (FR-ONB-3 AC). The
// email it matches against must already be the caller's JWT-verified,
// email_verified-gated address -- never identity.users.email -- see its own
// doc comment and organizations.go's getMyOrganization/ResolvedUser comments
// for the security reasoning (a #170-review-found vulnerability, now fixed).
//
// History recording (FR-HIS-1, #165): invite/revoke/accept each write an
// organizations.audit_log row (entity_type "invitation", plus a "membership"
// create row on accept) in the same local transaction as their domain write
// -- see audit.go's shared writeAuditLog helper and organizations.go's
// package doc for the parallel organization-create wiring.
package api

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"log/slog"
	"net/http"
	"regexp"
	"strconv"
	"strings"
	"time"
	"unicode/utf8"

	"github.com/go-chi/chi/v5"
	"github.com/google/uuid"
	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgtype"
	"github.com/jackc/pgx/v5/pgxpool"

	sqlcgen "github.com/TiagoJVO/beekeepingit/services/organizations/store/sqlc/gen"
	"github.com/TiagoJVO/beekeepingit/services/servicetemplate/logging"
	"github.com/TiagoJVO/beekeepingit/services/servicetemplate/problem"
	"github.com/TiagoJVO/beekeepingit/services/shared/history"
)

const (
	defaultPageLimit = 50
	maxPageLimit     = 200
	// maxEmailLength matches services/identity/api/profile.go's own constant
	// (RFC 5321 upper bound) -- duplicated, not imported: identity and
	// organizations are separate Go modules/services (service-decomposition.md
	// rule 2), so there is no shared package to pull this from.
	maxEmailLength = 320
)

// emailPattern matches services/identity/api/profile.go's own validation --
// duplicated for the same cross-service reason as maxEmailLength above.
var emailPattern = regexp.MustCompile(`^[^\s@]+@[^\s@]+\.[^\s@]+$`)

// MemberResponse is the client-facing member shape
// (contracts/openapi/organizations.openapi.yaml's Member schema).
type MemberResponse struct {
	UserID string `json:"user_id"`
	Role   string `json:"role"`
	Status string `json:"status"`
}

type memberListResponse struct {
	Data []MemberResponse `json:"data"`
	Page pageResponse     `json:"page"`
}

// MemberNameResponse is the least-privilege member-name shape
// (contracts/openapi/organizations.openapi.yaml's MemberName schema, #44
// follow-up): user_id -> display name ONLY, no role/status/email. Any active
// member may read it (unlike the admin-only MemberResponse), so per-user
// attribution (FR-TEN-2) can show a real name instead of a short id fragment.
type MemberNameResponse struct {
	UserID string `json:"user_id"`
	Name   string `json:"name"`
}

type memberNameListResponse struct {
	Data []MemberNameResponse `json:"data"`
	Page pageResponse         `json:"page"`
}

// InvitationResponse is the client-facing invitation shape
// (contracts/openapi/organizations.openapi.yaml's Invitation schema).
type InvitationResponse struct {
	ID     string `json:"id"`
	Email  string `json:"email"`
	Role   string `json:"role"`
	Status string `json:"status"`
	// DeliveryStatus / DeliveryError / LastDeliveryAt are the OUTBOUND-EMAIL
	// axis (#641, migration 00008), deliberately separate from Status above.
	// Status is the invitation's lifecycle, which only the invitee can move;
	// this is what the system's own send did. The admin screen needs both to
	// tell the truth: before #641 it showed "pending" forever for an email
	// that had never been sent at all.
	//
	// DeliveryError is a short, stable CODE ("not_configured", "rejected",
	// "relay_unavailable"), never a message -- the client localizes it
	// (EN/PT) and a code cannot leak relay or recipient detail into a screen.
	DeliveryStatus string     `json:"delivery_status"`
	DeliveryError  string     `json:"delivery_error,omitempty"`
	LastDeliveryAt *time.Time `json:"last_delivery_at"`
	CreatedAt      time.Time  `json:"created_at"`
	UpdatedAt      time.Time  `json:"updated_at"`
}

type invitationListResponse struct {
	Data []InvitationResponse `json:"data"`
	Page pageResponse         `json:"page"`
}

type pageResponse struct {
	NextCursor *string `json:"next_cursor"`
	Limit      int     `json:"limit"`
}

// invitationCreateRequest is the POST /organizations/{orgId}/invitations
// request body (InvitationCreate schema). Role defaults to "user" when
// omitted, matching the memberships table's own DEFAULT.
type invitationCreateRequest struct {
	Email string `json:"email"`
	Role  string `json:"role"`
}

// invitationRow is an invitation as every query returns it. It is not the
// sqlc model, which also has delivery_attempt_times: no query names that column
// in its column list (queries/invitations.sql, CreateInvitation). The queries'
// row types are identical to each other, so each converts to this one.
type invitationRow = sqlcgen.GetInvitationRow

// registerMemberAndInvitationRoutes mounts the admin-only member/invitation
// sub-resources under the same /v1 router organizations.go's PublicRouter
// returns -- kept in this file rather than duplicating PublicRouter, since
// these routes share its request-resolution helpers (resolveActiveMembership).
// Invite/revoke now open their own local transaction (pool, not just q) so
// their #165 audit_log row commits atomically with the domain write
// (history.md section 4) -- see createInvitationHandler/revokeInvitationHandler.
func registerMemberAndInvitationRoutes(r chi.Router, pool *pgxpool.Pool, q *sqlcgen.Queries, resolver UserResolver, sender invitationSender) {
	r.Get("/organizations/{orgId}/members", listMembersHandler(q, resolver))
	r.Get("/organizations/{orgId}/members/names", listMemberNamesHandler(q, resolver))
	// Member lifecycle (#290) -- admin-only remove + change-role, implemented in
	// member_lifecycle.go. Kept off the /members/names path so the member-name
	// roster stays the one member-readable exception (auth.md §5.3).
	r.Patch("/organizations/{orgId}/members/{userId}", changeMemberRoleHandler(pool, q, resolver))
	r.Delete("/organizations/{orgId}/members/{userId}", removeMemberHandler(pool, q, resolver))
	r.Get("/organizations/{orgId}/invitations", listInvitationsHandler(q, resolver))
	r.Post("/organizations/{orgId}/invitations", createInvitationHandler(pool, q, resolver, sender))
	// #641: the retry half of "a failed send is visible to the admin and
	// retryable". A POST on a sub-resource rather than a PATCH on the
	// invitation, because it is an ACTION (attempt a send now) and not an
	// edit of the invitation's own state -- nothing in the Invitation schema
	// is settable by the caller here.
	// Resend opens its own transaction too (#854): the attempt slot it spends
	// is claimed under the same per-org lock the create budget takes.
	r.Post("/organizations/{orgId}/invitations/{invitationId}/resend", resendInvitationHandler(pool, q, resolver, sender))
	r.Delete("/organizations/{orgId}/invitations/{invitationId}", revokeInvitationHandler(pool, q, resolver))
	// Leaving, switching and deleting (#506): leave.go, my_invitations.go.
	r.Get("/organizations/{orgId}/leave-check", leaveCheckHandler(q, resolver))
	r.Post("/organizations/{orgId}/leave", leaveHandler(pool, q, resolver))
	r.Get("/organizations/me/invitations", listMyInvitationsHandler(q, resolver))
	r.Post("/organizations/me/invitations/{invitationId}/accept", acceptMyInvitationHandler(pool, q, resolver))
}

// requireOrgMember resolves the caller's active membership and asserts {orgId}
// matches it (404 otherwise, ADR-0002 -- the path never widens scope; a
// caller from a different org gets 404, not 403, since there's nothing to
// reveal about another org). It applies NO role check -- it's the guard for
// member-readable routes any active member may call (e.g. the member-names
// roster, #44). requireOrgAdmin layers the admin check on top.
func requireOrgMember(w http.ResponseWriter, r *http.Request, q *sqlcgen.Queries, resolver UserResolver) (callerMembership, bool) {
	member, ok := resolveActiveMembership(w, r, q, resolver)
	if !ok {
		return callerMembership{}, false
	}
	requested, err := uuid.Parse(chi.URLParam(r, "orgId"))
	if err != nil || requested != uuid.UUID(member.OrgID.Bytes) {
		problem.Write(w, r, problem.NotFound("organisation not found"))
		return callerMembership{}, false
	}
	return member, true
}

// requireOrgAdmin is requireOrgMember plus an admin-role assertion (403
// otherwise, auth.md section 5.3). Every write-side member/invitation route
// needs exactly this sequence, so it's centralized rather than repeated per
// handler.
func requireOrgAdmin(w http.ResponseWriter, r *http.Request, q *sqlcgen.Queries, resolver UserResolver) (callerMembership, bool) {
	member, ok := requireOrgMember(w, r, q, resolver)
	if !ok {
		return callerMembership{}, false
	}
	if member.Role != "admin" {
		problem.Write(w, r, problem.Forbidden("only an organisation admin may perform this action"))
		return callerMembership{}, false
	}
	return member, true
}

// listMembersHandler is admin-only and org-scoped (requireOrgAdmin). #466: a
// verified platform operator may also reach this route for an org it is not
// a member of (requirePlatformOperatorOrOrgAdmin, ADR-0021); every other
// caller is unaffected.
func listMembersHandler(q *sqlcgen.Queries, resolver UserResolver) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		member, ok := requirePlatformOperatorOrOrgAdmin(w, r, q, resolver)
		if !ok {
			return
		}

		limit, cursor, ok := parsePage(w, r)
		if !ok {
			return
		}
		rows, err := q.ListMembers(r.Context(), sqlcgen.ListMembersParams{
			OrganizationID: member.OrgID,
			Limit:          int32(limit + 1), //nolint:gosec // limit is clamped to [1,maxPageLimit=200]
			Cursor:         cursor,
		})
		if err != nil {
			logging.FromContext(r.Context()).ErrorContext(r.Context(), "list members failed", slog.Any("error", err))
			problem.Write(w, r, problem.Internal())
			return
		}

		page := pageResponse{Limit: limit}
		if len(rows) > limit {
			next := uuidString(rows[limit-1].ID)
			page.NextCursor = &next
			rows = rows[:limit]
		}
		data := make([]MemberResponse, 0, len(rows))
		for _, row := range rows {
			data = append(data, MemberResponse{
				UserID: uuidString(row.UserID),
				Role:   row.Role,
				Status: row.Status,
			})
		}
		writeJSON(w, r, http.StatusOK, memberListResponse{Data: data, Page: page})
	}
}

// listMemberNamesHandler returns one page of {user_id, name} for the caller's
// org -- readable by ANY active member (not only admins) and, since #922, by a
// verified platform operator (ADR-0021): the non-admin-safe roster the client needs to resolve activity attribution
// to a real name (#44 follow-up, FR-TEN-2: org data is shared across all
// members). It returns names only -- never role/status/email -- so broadening
// read access beyond admins exposes the minimum: a display name of someone
// the caller already knows shares their org. The roster's user_ids come from
// organizations' own memberships; the names come from identity via the
// injected resolver (service-decomposition.md §4 rule 3 -- cross-context
// composition by id, no cross-schema join). An id identity has no name for
// (or an incomplete profile) yields an empty name, which the client renders
// as a short id fragment. Paginated identically to listMembersHandler.
func listMemberNamesHandler(q *sqlcgen.Queries, resolver UserResolver) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		member, ok := requirePlatformOperatorOrOrgMember(w, r, q, resolver)
		if !ok {
			return
		}

		limit, cursor, ok := parsePage(w, r)
		if !ok {
			return
		}
		rows, err := q.ListMembers(r.Context(), sqlcgen.ListMembersParams{
			OrganizationID: member.OrgID,
			Limit:          int32(limit + 1), //nolint:gosec // limit is clamped to [1,maxPageLimit=200]
			Cursor:         cursor,
		})
		if err != nil {
			logging.FromContext(r.Context()).ErrorContext(r.Context(), "list member names failed", slog.Any("error", err))
			problem.Write(w, r, problem.Internal())
			return
		}

		page := pageResponse{Limit: limit}
		if len(rows) > limit {
			next := uuidString(rows[limit-1].ID)
			page.NextCursor = &next
			rows = rows[:limit]
		}

		userIDs := make([]string, 0, len(rows))
		for _, row := range rows {
			userIDs = append(userIDs, uuidString(row.UserID))
		}
		names, err := resolver.ResolveNames(r.Context(), r.Header.Get("Authorization"), userIDs)
		if err != nil {
			// A resolver transport/5xx failure is an upstream fault (identity
			// unreachable), not a client error -- surfaced as 502 and logged,
			// mirroring resolveCaller's own identityUnavailable branch, rather
			// than silently returning every member with an empty name.
			logging.FromContext(r.Context()).ErrorContext(r.Context(), "resolve member names failed", slog.Any("error", err))
			problem.Write(w, r, identityUnavailable("identity service is unavailable"))
			return
		}

		data := make([]MemberNameResponse, 0, len(rows))
		for _, row := range rows {
			id := uuidString(row.UserID)
			data = append(data, MemberNameResponse{UserID: id, Name: names[id]})
		}
		writeJSON(w, r, http.StatusOK, memberNameListResponse{Data: data, Page: page})
	}
}

func listInvitationsHandler(q *sqlcgen.Queries, resolver UserResolver) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		member, ok := requireOrgAdmin(w, r, q, resolver)
		if !ok {
			return
		}

		limit, cursor, ok := parsePage(w, r)
		if !ok {
			return
		}
		rows, err := q.ListInvitations(r.Context(), sqlcgen.ListInvitationsParams{
			OrganizationID: member.OrgID,
			Limit:          int32(limit + 1), //nolint:gosec // limit is clamped to [1,maxPageLimit=200]
			Cursor:         cursor,
		})
		if err != nil {
			logging.FromContext(r.Context()).ErrorContext(r.Context(), "list invitations failed", slog.Any("error", err))
			problem.Write(w, r, problem.Internal())
			return
		}

		page := pageResponse{Limit: limit}
		if len(rows) > limit {
			next := uuidString(rows[limit-1].ID)
			page.NextCursor = &next
			rows = rows[:limit]
		}
		data := make([]InvitationResponse, 0, len(rows))
		for _, row := range rows {
			data = append(data, toInvitationResponse(invitationRow(row)))
		}
		writeJSON(w, r, http.StatusOK, invitationListResponse{Data: data, Page: page})
	}
}

// createInvitationHandler is admin-only and org-scoped; a verified platform
// operator may also create one for any organization (#1115, ADR-0021). The
// sending limits below hold for both.
func createInvitationHandler(pool *pgxpool.Pool, q *sqlcgen.Queries, resolver UserResolver, sender invitationSender) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		member, ok := requirePlatformOperatorOrOrgAdmin(w, r, q, resolver)
		if !ok {
			return
		}

		r.Body = http.MaxBytesReader(w, r.Body, maxWriteBodyBytes)
		var body invitationCreateRequest
		if err := json.NewDecoder(r.Body).Decode(&body); err != nil {
			problem.Write(w, r, problem.ValidationFailed("request body must be valid JSON"))
			return
		}

		var fieldErrs []problem.FieldError
		email := strings.TrimSpace(body.Email)
		switch {
		case email == "":
			fieldErrs = append(fieldErrs, problem.FieldError{Field: "email", Code: "required", Message: "email must not be empty"})
		case utf8.RuneCountInString(email) > maxEmailLength || !emailPattern.MatchString(email):
			fieldErrs = append(fieldErrs, problem.FieldError{Field: "email", Code: "invalid", Message: "email must be a valid email address"})
		}
		role := body.Role
		if role == "" {
			role = "user"
		}
		if !isValidMembershipRole(role) {
			fieldErrs = append(fieldErrs, problem.FieldError{Field: "role", Code: "invalid", Message: "role must be admin or user"})
		}
		if len(fieldErrs) > 0 {
			problem.Write(w, r, problem.ValidationFailed("one or more fields are invalid", fieldErrs...))
			return
		}

		// History (FR-HIS-1, #165): the invitation's create row commits in
		// the same local transaction as the domain insert (history.md section 4).
		var invitation invitationRow
		// wait is the budget 429's Retry-After.
		var wait time.Duration
		txErr := withTx(r.Context(), pool, func(tx pgx.Tx) error {
			txq := q.WithTx(tx)

			// Rate limit BEFORE the insert and INSIDE the transaction (#641
			// security review). This endpoint now causes mail to be sent to
			// an address the caller chose, so it is a spam/abuse amplifier if
			// left unbounded -- see invitation_delivery.go's
			// maxInvitationsPerWindow for the sizing rationale. Counted per
			// organization, not per admin: the budget belongs to the tenant,
			// so adding a second admin account must not double it -- and
			// shared with the resend path (#854), so the ceiling is on mail
			// leaving for this tenant rather than on one endpoint.
			//
			// The org row is locked FOR UPDATE first, exactly as the
			// last-admin guard does (#290, memberships.sql's
			// LockOrganizationForUpdate). Without it the count and the insert
			// are a TOCTOU pair: N concurrent requests with N distinct
			// addresses all read the same pre-limit count and all insert, and
			// the one control that stops a compromised admin session becoming
			// an open relay does not hold under the only attack that matters.
			// Locking serializes this org's invitation creations, so the
			// count is stable until this transaction commits.
			if err := lockOrganization(r.Context(), txq, member.OrgID); err != nil {
				return err
			}
			if err := recheckAdmin(r.Context(), txq, member); err != nil {
				return err
			}
			now := pgtype.Timestamptz{Time: time.Now().UTC(), Valid: true}
			sendAt, err := sender.txNow(r.Context(), txq)
			if err != nil {
				return err
			}
			if wait, err = checkDeliveryBudget(r.Context(), txq, member.OrgID, sendAt, sender.dailyCeiling); err != nil {
				return err
			}

			created, err := txq.CreateInvitation(r.Context(), sqlcgen.CreateInvitationParams{
				ID:             pgtype.UUID{Bytes: uuid.New(), Valid: true},
				OrganizationID: member.OrgID,
				Email:          email,
				Role:           role,
				InvitedBy:      member.UserID,
			})
			if err != nil {
				return fmt.Errorf("create invitation: %w", err)
			}

			// Charge this create's own send BEFORE the row is visible to
			// anything else and long before the SMTP conversation (#854).
			// On a fresh row the claim always matches -- pending, zero
			// attempts, no previous delivery -- so ErrNoRows here would mean
			// the row vanished under us, which is a fault, not a refusal.
			invitation, err = claimDeliverySlot(r.Context(), txq, created.ID, member.OrgID, sendAt)
			if err != nil {
				return fmt.Errorf("claim invitation delivery slot: %w", err)
			}

			// actor_scope (#470) follows the path the request was authorized
			// through, so an operator's invitation is recorded as theirs.
			if err := writeAuditLog(r.Context(), txq, member.OrgID, entityTypeInvitation, invitation.ID, member.UserID, actorScopeFor(member.AuthorizedVia), now,
				history.ChangeCreate, nil, invitationFields(invitation)); err != nil {
				return fmt.Errorf("write invitation audit log: %w", err)
			}
			return nil
		})
		if txErr != nil {
			if writeCallerError(w, r, txErr) {
				return
			}
			if errors.Is(txErr, errInvitationBudget) {
				writeInvitationBudgetExceeded(w, r, wait)
				return
			}
			if errors.Is(txErr, errInvitationDailyCeiling) {
				writeInvitationDailyCeilingReached(w, r, wait)
				return
			}
			if isUniqueViolation(txErr) {
				problem.Write(w, r, problem.Conflict("this email already has a pending invitation to this organisation"))
				return
			}
			logging.FromContext(r.Context()).ErrorContext(r.Context(), "create invitation failed", slog.Any("error", txErr))
			problem.Write(w, r, problem.Internal())
			return
		}

		// The row is committed; NOW attempt the email (#641). A failed send
		// is recorded on the row and reported in this 201 response, never
		// turned into an error -- see invitation_delivery.go's package
		// comment for why creating and delivering are separate outcomes.
		delivered, err := sender.deliver(r.Context(), r.Header.Get("Authorization"), invitation)
		if err != nil {
			// The send outcome could not be PERSISTED -- unlike a failed
			// send, that is a real fault. The invitation still exists, so
			// this is still a 201; the row keeps delivery_status "pending"
			// and the admin's resend action is the way out.
			logging.FromContext(r.Context()).ErrorContext(r.Context(), "record invitation delivery failed", slog.Any("error", err))
		} else {
			invitation = delivered
		}

		w.Header().Set("Location", "/v1/organizations/"+uuidString(member.OrgID)+"/invitations/"+uuidString(invitation.ID))
		writeJSON(w, r, http.StatusCreated, toInvitationResponse(invitation))
	}
}

// Sentinels that abort an invitation transaction with a DECISION the handler
// then maps onto a status code. They exist so every limit is checked inside
// the same transaction that spends it: a check made before the transaction is
// exactly the read-then-act pair #641's security review and its #854
// follow-up are about.
var (
	// errInvitationBudget -- the organization has spent its hourly
	// outbound-mail allowance (#641 security review; shared with the resend
	// path by #854).
	errInvitationBudget = errors.New("organization invitation budget exhausted")
	// errInvitationDailyCeiling -- the environment has sent all the invitation
	// email it may send in a day (#417).
	errInvitationDailyCeiling = errors.New("daily invitation ceiling reached")
	// errInvitationGone -- no such invitation in this organization.
	errInvitationGone = errors.New("invitation not found")
	// errInvitationResolved -- it exists but is no longer pending. A revoked
	// or expired invitation must never be re-advertised to the address it was
	// withdrawn from, and an accepted one has already done its job.
	errInvitationResolved = errors.New("invitation is no longer pending")
	// errInvitationAttemptsSpent -- the lifetime attempt cap is used up; the
	// admin has to revoke and re-invite.
	errInvitationAttemptsSpent = errors.New("invitation delivery attempts exhausted")
	// errInvitationCooling -- still inside its per-invitation cooldown.
	errInvitationCooling = errors.New("invitation is still within its resend cooldown")
	// errInvitationSlotRefused -- the atomic claim matched zero rows although
	// the checks above had passed. Every writer takes the organization lock, so
	// this is not expected; the claim, not those checks, is what authorizes a
	// send, and a claim that matches nothing sends no mail.
	errInvitationSlotRefused = errors.New("invitation delivery slot refused")
)

// writeInvitationBudgetExceeded answers the hourly outbound-mail budget's 429,
// identically on the create and resend paths -- they spend one budget, so they
// owe the caller one answer.
//
// The detail states the LIMIT and nothing else: not how many the organization
// has used, not when the window opened. A rate-limit response that narrates the
// tenant's own recent activity is a side channel for anyone who has gained an
// admin session, and it buys the honest admin nothing the Retry-After header
// (rounded to five minutes) does not already give them.
func writeInvitationBudgetExceeded(w http.ResponseWriter, r *http.Request, retryAfter time.Duration) {
	problem.Write(w, r, problem.TooManyRequests(
		fmt.Sprintf("an organisation may send at most %d invitation emails per hour", maxInvitationsPerWindow),
		int(retryAfter.Seconds())))
}

// writeInvitationDailyCeilingReached answers the environment ceiling's 429 (#417).
func writeInvitationDailyCeilingReached(w http.ResponseWriter, r *http.Request, retryAfter time.Duration) {
	// The default logger, not the request's: that one carries the path, which names the
	// organization.
	slog.WarnContext(r.Context(), "daily invitation ceiling reached")
	problem.Write(w, r, problem.TooManyRequests(
		"no more invitation emails can be sent today; try again later",
		int(retryAfter.Seconds())))
}

// resendInvitationHandler retries the outbound email for one still-pending
// invitation (#641 AC 5: "a failed send is visible to the admin and
// retryable"). Admin-only and org-scoped like every other write here.
//
// Deliberately usable for an already-SENT invitation too, not only a failed
// one: "I sent it, they say it never arrived" is the commonest real support
// case, and refusing would leave the admin's only workaround as revoke-and-
// re-invite, which throws away the invitation's history. The limits below are
// what keep that from becoming a mailbomb button -- and, since #854, they are
// spent by the same transaction that checks them:
//
//   - the org row is locked FOR UPDATE first, exactly as the create path and
//     the last-admin guard do (#290, #641), so this organization's sends
//     serialize;
//   - claimDeliverySlot's conditional UPDATE charges the attempt and restarts
//     the cooldown in one statement, so nothing can slip between the check and
//     the send even if that lock were removed;
//   - the hourly budget is counted here too, over the same window as creation:
//     resend can target any still-pending invitation of any age, so a budget
//     counted only over creations did not bound it at all;
//   - and all of that COMMITS BEFORE the SMTP conversation starts, so the
//     bookkeeping fails closed. The worst case is now an attempt charged for
//     mail that may not have left -- the safe direction for a rate limit --
//     rather than mail that has left with no attempt charged.
//
// No audit_log row is written for a resend. history.md section 3 records
// changes to an ENTITY's own fields, and a delivery attempt changes none of
// them -- invitationFields (audit.go) projects email/role/status/invited_by,
// all untouched here, so an audit row would carry an empty diff. The attempt
// is recorded where it belongs instead: on the invitation's own
// delivery_attempts / last_delivery_at columns, which the admin can see, plus
// a structured log line.
func resendInvitationHandler(pool *pgxpool.Pool, q *sqlcgen.Queries, resolver UserResolver, sender invitationSender) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		member, ok := requireOrgAdmin(w, r, q, resolver)
		if !ok {
			return
		}

		invitationID, err := uuid.Parse(chi.URLParam(r, "invitationId"))
		if err != nil {
			problem.Write(w, r, problem.NotFound("invitation not found"))
			return
		}

		var (
			claimed invitationRow
			// wait is how long the caller must still hold off, captured for
			// the 429's Retry-After while the reason is still known.
			wait time.Duration
		)
		txErr := withTx(r.Context(), pool, func(tx pgx.Tx) error {
			txq := q.WithTx(tx)
			if err := lockOrganization(r.Context(), txq, member.OrgID); err != nil {
				return err
			}
			if err := recheckAdmin(r.Context(), txq, member); err != nil {
				return err
			}

			// Read under the lock, so what is read is what is acted on.
			current, err := txq.GetInvitation(r.Context(), sqlcgen.GetInvitationParams{
				ID:             pgtype.UUID{Bytes: invitationID, Valid: true},
				OrganizationID: member.OrgID,
			})
			if errors.Is(err, pgx.ErrNoRows) {
				return errInvitationGone
			}
			if err != nil {
				return fmt.Errorf("get invitation before resend: %w", err)
			}

			now, err := sender.txNow(r.Context(), txq)
			if err != nil {
				return err
			}

			// These three only choose which REFUSAL the admin is shown; the
			// claim below is what enforces them.
			switch {
			case current.Status != "pending":
				return errInvitationResolved
			case current.DeliveryAttempts >= maxDeliveryAttempts:
				return errInvitationAttemptsSpent
			case current.LastDeliveryAt.Valid && now.Sub(current.LastDeliveryAt.Time) < resendCooldown:
				wait = resendCooldown - now.Sub(current.LastDeliveryAt.Time)
				return errInvitationCooling
			}

			if wait, err = checkDeliveryBudget(r.Context(), txq, member.OrgID, now, sender.dailyCeiling); err != nil {
				return err
			}

			claimed, err = claimDeliverySlot(r.Context(), txq, current.ID, member.OrgID, now)
			if errors.Is(err, pgx.ErrNoRows) {
				return errInvitationSlotRefused
			}
			if err != nil {
				return fmt.Errorf("claim invitation delivery slot: %w", err)
			}
			return nil
		})
		if txErr != nil {
			if writeCallerError(w, r, txErr) {
				return
			}
			switch {
			case errors.Is(txErr, errInvitationGone):
				problem.Write(w, r, problem.NotFound("invitation not found"))
			case errors.Is(txErr, errInvitationResolved):
				problem.Write(w, r, problem.Conflict("invitation is no longer pending"))
			case errors.Is(txErr, errInvitationSlotRefused):
				problem.Write(w, r, problem.Conflict("this invitation cannot be sent again right now; reload it and try again"))
			case errors.Is(txErr, errInvitationAttemptsSpent):
				problem.Write(w, r, problem.Conflict(
					fmt.Sprintf("this invitation has already been attempted %d times; withdraw it and invite the address again", maxDeliveryAttempts)))
			case errors.Is(txErr, errInvitationCooling):
				problem.Write(w, r, problem.TooManyRequests(
					"this invitation was sent very recently; wait before sending it again",
					int(wait.Seconds())+1))
			case errors.Is(txErr, errInvitationBudget):
				writeInvitationBudgetExceeded(w, r, wait)
			case errors.Is(txErr, errInvitationDailyCeiling):
				writeInvitationDailyCeilingReached(w, r, wait)
			default:
				logging.FromContext(r.Context()).ErrorContext(r.Context(), "claim invitation resend failed", slog.Any("error", txErr))
				problem.Write(w, r, problem.Internal())
			}
			return
		}

		// The attempt is committed. NOW the mail leaves.
		delivered, err := sender.deliver(r.Context(), r.Header.Get("Authorization"), claimed)
		if err != nil {
			// The send happened; its OUTCOME could not be persisted. The
			// attempt and the cooldown are already charged -- that is the
			// point of claiming first -- so nothing here is a free retry. But
			// this response cannot say what the send did, and inventing an
			// outcome is the exact class of lie #641 exists to remove, so it
			// reports the honest "this request did not complete" instead. The
			// admin's next resend is available in a minute.
			logging.FromContext(r.Context()).ErrorContext(r.Context(), "record invitation delivery failed", slog.Any("error", err))
			problem.Write(w, r, problem.Internal())
			return
		}

		// 200, not 202: by the time this returns the attempt has finished and
		// its outcome is in the body, so an admin who retried a failing
		// invitation sees immediately whether it worked this time.
		writeJSON(w, r, http.StatusOK, toInvitationResponse(delivered))
	}
}

func revokeInvitationHandler(pool *pgxpool.Pool, q *sqlcgen.Queries, resolver UserResolver) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		member, ok := requireOrgAdmin(w, r, q, resolver)
		if !ok {
			return
		}

		invitationID, err := uuid.Parse(chi.URLParam(r, "invitationId"))
		if err != nil {
			problem.Write(w, r, problem.NotFound("invitation not found"))
			return
		}

		// Distinguish "doesn't exist in this org" (404) from "exists but
		// isn't pending anymore" (also 404 -- a resolved invitation isn't a
		// resource this endpoint can still act on, and re-checking here
		// keeps the response honest about *why* without leaking whether a
		// non-pending row exists for a non-admin -- moot here since the
		// caller is already asserted admin of this exact org, but keeps the
		// two branches simple rather than a single ambiguous message).
		before, err := q.GetInvitation(r.Context(), sqlcgen.GetInvitationParams{
			ID:             pgtype.UUID{Bytes: invitationID, Valid: true},
			OrganizationID: member.OrgID,
		})
		if errors.Is(err, pgx.ErrNoRows) {
			problem.Write(w, r, problem.NotFound("invitation not found"))
			return
		}
		if err != nil {
			logging.FromContext(r.Context()).ErrorContext(r.Context(), "get invitation before revoke failed", slog.Any("error", err))
			problem.Write(w, r, problem.Internal())
			return
		}

		// History (FR-HIS-1, #165): the revoke's update row commits in the
		// same local transaction as the domain update (history.md section 4).
		var revoked invitationRow
		txErr := withTx(r.Context(), pool, func(tx pgx.Tx) error {
			txq := q.WithTx(tx)
			if err := lockOrganization(r.Context(), txq, member.OrgID); err != nil {
				return err
			}
			if err := recheckAdmin(r.Context(), txq, member); err != nil {
				return err
			}
			now := pgtype.Timestamptz{Time: time.Now().UTC(), Valid: true}
			row, err := txq.RevokeInvitation(r.Context(), sqlcgen.RevokeInvitationParams{
				ID:             pgtype.UUID{Bytes: invitationID, Valid: true},
				OrganizationID: member.OrgID,
			})
			if err != nil {
				// includes pgx.ErrNoRows: invitation is no longer pending --
				// returned as-is (not wrapped) so the errors.Is check below
				// still matches.
				return err
			}
			revoked = invitationRow(row)

			// actor_scope (#470): revokeInvitationHandler is gated by plain
			// requireOrgAdmin, so this is always "member"; actorScopeFor keeps
			// it tied to the actual authorization outcome.
			if err := writeAuditLog(r.Context(), txq, member.OrgID, entityTypeInvitation, revoked.ID, member.UserID, actorScopeFor(member.AuthorizedVia), now,
				history.ChangeUpdate, invitationFields(before), invitationFields(revoked)); err != nil {
				return fmt.Errorf("write invitation audit log: %w", err)
			}
			return nil
		})
		if writeCallerError(w, r, txErr) {
			return
		}
		if errors.Is(txErr, pgx.ErrNoRows) {
			problem.Write(w, r, problem.NotFound("invitation is no longer pending"))
			return
		}
		if txErr != nil {
			logging.FromContext(r.Context()).ErrorContext(r.Context(), "revoke invitation failed", slog.Any("error", txErr))
			problem.Write(w, r, problem.Internal())
			return
		}

		w.WriteHeader(http.StatusNoContent)
	}
}

// acceptPendingInvitationByEmail implements the accept-on-login step
// (FR-ONB-3 AC: "an invited user who logs in is joined to the inviting
// organization rather than prompted to create a new one"). Looks up a
// pending invitation for email; if found, marks it accepted and creates (or,
// for a removed member, reactivates, #459) the membership at the invitation's
// role, in one DB transaction -- the same
// atomicity pattern as organizations.go's CreateOrganization+CreateMembership
// (D-3), so an invitation is never left pending after its membership exists,
// or vice versa. Returns pgx.ErrNoRows when there is no pending invitation
// for email (the ordinary "not invited" case, not a server fault). email
// must already be the caller's verified email (getMyOrganization passes ""
// when claims.EmailVerified is false, deliberately routing an unverified
// caller through this same "nothing pending" path rather than a distinct
// one) -- see getMyOrganization's security-critical doc comment.
//
// Takes ctx directly (not *http.Request): it does no request-specific work
// beyond the context, and organizations.go's getMyOrganization is its only
// caller.
func acceptPendingInvitationByEmail(ctx context.Context, pool *pgxpool.Pool, q *sqlcgen.Queries, userID pgtype.UUID, email string) (callerMembership, error) {
	if email == "" {
		return callerMembership{}, pgx.ErrNoRows
	}
	invitation, err := q.GetPendingInvitationByEmail(ctx, sqlcgen.GetPendingInvitationByEmailParams{
		Email:  email,
		UserID: userID,
	})
	if err != nil {
		// includes pgx.ErrNoRows: no pending invitation -- wrapping with %w
		// preserves errors.Is(err, pgx.ErrNoRows) for getMyOrganization.
		return callerMembership{}, fmt.Errorf("get pending invitation by email: %w", err)
	}

	var membership callerMembership
	txErr := withTx(ctx, pool, func(tx pgx.Tx) error {
		txq := q.WithTx(tx)

		// Take the per-org lock FIRST, like every other org-touching
		// transaction here (#854 security review). Not for serialization --
		// AcceptInvitation's own WHERE status = 'pending' already makes the
		// accept atomic -- but for LOCK ORDER. Without it this transaction
		// takes the invitation row and then, via memberships'
		// organization_id foreign key, a FOR KEY SHARE lock on the
		// organization row; a concurrent resend or create holds that
		// organization row FOR UPDATE and is waiting on the invitation. That
		// is a deadlock cycle, and the side that loses it is a 500 out of
		// GET /v1/organizations/me at the invitee's very first login. Every
		// transaction here now takes the organization row first.
		if err := lockOrganization(ctx, txq, invitation.OrganizationID); err != nil {
			return err
		}
		membership, err = acceptInvitationTx(ctx, txq, invitationRow(invitation), userID)
		return err
	})
	if txErr != nil {
		return callerMembership{}, txErr
	}
	return membership, nil
}

// acceptInvitationTx marks invitation accepted and gives userID the membership
// it offers, with their history rows. The caller's transaction holds the
// organization lock. pgx.ErrNoRows means the invitation cannot be accepted.
func acceptInvitationTx(ctx context.Context, txq *sqlcgen.Queries, invitation invitationRow, userID pgtype.UUID) (callerMembership, error) {
	var none callerMembership
	now := pgtype.Timestamptz{Time: time.Now().UTC(), Valid: true}

	var membership sqlcgen.OrganizationsMembership
	existing, err := txq.GetMembership(ctx, sqlcgen.GetMembershipParams{
		OrganizationID: invitation.OrganizationID,
		UserID:         userID,
	})
	hasRow := err == nil
	if err != nil && !errors.Is(err, pgx.ErrNoRows) {
		return none, fmt.Errorf("get existing membership: %w", err)
	}
	// The invitation was found outside the lock, so a removal may have
	// committed since: check again that this invitation is newer (#459).
	if hasRow && existing.Status == "removed" && !existing.UpdatedAt.Time.Before(invitation.CreatedAt.Time) {
		return none, fmt.Errorf("invitation predates the member's removal: %w", pgx.ErrNoRows)
	}

	accepted, err := txq.AcceptInvitation(ctx, invitation.ID)
	if err != nil {
		// Lost the race with another accept/revoke of the same
		// invitation between the read above and this update. Wrapped
		// with %w (not returned bare) -- errors.Is unwraps through it,
		// so getMyOrganization's errors.Is(err, pgx.ErrNoRows) still
		// matches; the caller still has no org.
		return none, fmt.Errorf("accept invitation: %w", err)
	}

	// History (FR-HIS-1, #165): the accept is an update on the
	// invitation (pending -> accepted) -- the accepting user IS the
	// actor here (there is no admin action on this path), in the same
	// transaction as the domain update (history.md section 4).
	// actor_scope (#470) is always actorScopeMember: this is the
	// invitee's own self-service accept-on-login, never reachable via
	// the platform-operator carve-out (there is no callerMembership with
	// an AuthorizedVia to derive from at this call site).
	if err := writeAuditLog(ctx, txq, accepted.OrganizationID, entityTypeInvitation, accepted.ID, userID, actorScopeMember, now,
		history.ChangeUpdate, invitationFields(invitation), invitationFields(invitationRow(accepted))); err != nil {
		return none, fmt.Errorf("write invitation audit log: %w", err)
	}

	// UNIQUE(organization_id, user_id) keeps one row per person, so
	// someone who was removed comes back on their old row (#459).
	changeType := history.ChangeCreate
	var before map[string]any
	switch {
	case !hasRow:
		membership, err = txq.CreateMembershipWithRole(ctx, sqlcgen.CreateMembershipWithRoleParams{
			ID:             pgtype.UUID{Bytes: uuid.New(), Valid: true},
			OrganizationID: accepted.OrganizationID,
			UserID:         userID,
			Role:           accepted.Role,
		})
		if err != nil {
			return none, fmt.Errorf("create membership: %w", err)
		}
	case existing.Status == "removed":
		membership, err = txq.ReactivateMembership(ctx, sqlcgen.ReactivateMembershipParams{
			OrganizationID: accepted.OrganizationID,
			UserID:         userID,
			Role:           accepted.Role,
		})
		if err != nil {
			return none, fmt.Errorf("reactivate membership: %w", err)
		}
		changeType, before = history.ChangeUpdate, membershipFields(existing)
	case existing.Status == "active":
		return callerMembership{OrgID: existing.OrganizationID, UserID: userID, Role: existing.Role}, nil
	default:
		return none, fmt.Errorf("unexpected membership status %q", existing.Status)
	}

	// The membership's own history row, same transaction (mirrors
	// organizations.go's createOrganization writing both the org's and its
	// creator membership's rows together). Same actor_scope reasoning as
	// the invitation's own accept row above.
	if err := writeAuditLog(ctx, txq, membership.OrganizationID, entityTypeMembership, membership.ID, userID, actorScopeMember, now,
		changeType, before, membershipFields(membership)); err != nil {
		return none, fmt.Errorf("write membership audit log: %w", err)
	}
	return callerMembership{OrgID: membership.OrganizationID, UserID: userID, Role: membership.Role}, nil
}

func toInvitationResponse(inv invitationRow) InvitationResponse {
	out := InvitationResponse{
		ID:             uuidString(inv.ID),
		Email:          inv.Email,
		Role:           inv.Role,
		Status:         inv.Status,
		DeliveryStatus: inv.DeliveryStatus,
		DeliveryError:  inv.DeliveryError,
		CreatedAt:      inv.CreatedAt.Time,
		UpdatedAt:      inv.UpdatedAt.Time,
	}
	// A NULL last_delivery_at ("never attempted") stays a JSON null rather
	// than becoming the zero time, which a client would render as 1 January
	// year 1 -- the same class of screen-lies-to-you defect as #641 itself.
	if inv.LastDeliveryAt.Valid {
		t := inv.LastDeliveryAt.Time
		out.LastDeliveryAt = &t
	}
	return out
}

// parsePage parses the shared limit/cursor query params (matches apiaries'
// ReadRouter convention). Writes a 422 and returns ok=false on a malformed
// limit or cursor -- limit used to silently fall back to defaultPageLimit on
// a non-numeric or non-positive value while cursor 422'd on a malformed
// value; both are now validated the same way (MEDIUM review finding).
func parsePage(w http.ResponseWriter, r *http.Request) (limit int, cursor pgtype.UUID, ok bool) {
	limit = defaultPageLimit
	if raw := r.URL.Query().Get("limit"); raw != "" {
		n, err := strconv.Atoi(raw)
		if err != nil || n < 1 {
			problem.Write(w, r, problem.ValidationFailed("limit must be a positive integer",
				problem.FieldError{Field: "limit", Code: "invalid", Message: "must be a positive integer"}))
			return 0, pgtype.UUID{}, false
		}
		limit = n
		if limit > maxPageLimit {
			limit = maxPageLimit
		}
	}
	if raw := r.URL.Query().Get("cursor"); raw != "" {
		c, err := uuid.Parse(raw)
		if err != nil {
			problem.Write(w, r, problem.ValidationFailed("cursor must be a UUID",
				problem.FieldError{Field: "cursor", Code: "invalid", Message: "must be a UUID"}))
			return 0, pgtype.UUID{}, false
		}
		cursor = pgtype.UUID{Bytes: c, Valid: true}
	}
	return limit, cursor, true
}
