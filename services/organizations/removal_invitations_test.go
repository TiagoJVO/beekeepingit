package main

import (
	"context"
	"encoding/json"
	"net/http"
	"strings"
	"testing"

	"github.com/TiagoJVO/beekeepingit/services/organizations/api"
)

// Removing a member also withdraws this organization's pending invitation to
// their address (#970, FR-TEN-2, FR-ONB-3, NFR-SEC-1).

func (rf *reinviteFixture) invitationsPath() string {
	return "/v1/organizations/" + rf.orgID + "/invitations"
}

// assertNoOrganization fails if bearer's sign-in puts them in an organization.
func (rf *reinviteFixture) assertNoOrganization(t *testing.T, bearer string) {
	t.Helper()
	if rec := rf.f.do(t, http.MethodGet, "/v1/organizations/me", bearer, nil); rec.Code != http.StatusNotFound {
		t.Errorf("GET /me status = %d, want 404, body = %s", rec.Code, rec.Body.String())
	}
}

func (rf *reinviteFixture) twinMemberships(t *testing.T) int {
	t.Helper()
	var n int
	if err := rf.f.pool.QueryRow(context.Background(),
		`SELECT count(*) FROM organizations.memberships WHERE user_id = $1`, rf.twinUserID).Scan(&n); err != nil {
		t.Fatalf("count memberships: %v", err)
	}
	return n
}

func TestRemoveMember_WithdrawsTheirPendingInvitation(t *testing.T) {
	rf := newReinviteFixture(t)
	addAcceptedMember(t, rf.f, rf.adminBearer, rf.memberBearer, rf.orgID, rf.memberEmail, "user")
	// identity's copy of the address differs only in letter case.
	for sub, u := range rf.f.identity.users {
		if u.UserID == rf.memberUserID {
			u.Email = "Returning@Example.COM"
			rf.f.identity.users[sub] = u
		}
	}
	rec := rf.f.do(t, http.MethodPost, rf.invitationsPath(), rf.adminBearer,
		map[string]string{"email": "RETURNING@example.com", "role": "admin"})
	if rec.Code != http.StatusCreated {
		t.Fatalf("invite status = %d, want 201, body = %s", rec.Code, rec.Body.String())
	}
	var inv api.InvitationResponse
	if err := json.Unmarshal(rec.Body.Bytes(), &inv); err != nil {
		t.Fatalf("decode invitation: %v", err)
	}

	rf.remove(t)

	if got := rf.invitationStatus(t, inv.ID); got != "revoked" {
		t.Errorf("invitation status after the removal = %q, want revoked", got)
	}
	invRows := rf.f.auditLogFor(t, "invitation", inv.ID)
	memberRows := membershipAuditRowsFor(t, rf.f, rf.orgID, rf.memberUserID)
	if len(invRows) != 2 {
		t.Errorf("invitation audit rows = %d, want 2 (create, revoked): %+v", len(invRows), invRows)
	} else {
		last, removal := invRows[1], memberRows[len(memberRows)-1]
		assertFieldChange(t, last, "status", "pending", "revoked")
		if last.ActorUserID != rf.adminUserID || last.ActorScope != "member" {
			t.Errorf("revocation actor = %s scope %q, want %s member", last.ActorUserID, last.ActorScope, rf.adminUserID)
		}
		if !last.OccurredAt.Equal(removal.OccurredAt) {
			t.Errorf("revocation occurred_at = %s, want the removal's %s", last.OccurredAt, removal.OccurredAt)
		}
	}

	// The address can be invited again at once, and that invitation works.
	rf.invite(t, "user")
	if rec := rf.f.do(t, http.MethodGet, "/v1/organizations/me", rf.memberBearer, nil); rec.Code != http.StatusOK {
		t.Fatalf("re-invited member GET /me status = %d, want 200, body = %s", rec.Code, rec.Body.String())
	}
}

// The date check of #459 covers the same account only.
func TestRemoveMember_OldInvitationDoesNotAdmitANewAccount(t *testing.T) {
	rf := newReinviteFixture(t)
	addAcceptedMember(t, rf.f, rf.adminBearer, rf.memberBearer, rf.orgID, rf.memberEmail, "user")
	rf.invite(t, "admin")
	rf.remove(t)

	rf.assertNoOrganization(t, rf.twinBearer)
	if n := rf.twinMemberships(t); n != 0 {
		t.Errorf("new account memberships = %d, want 0", n)
	}
}

// identity answers, but has no address: the removal goes on without it.
func TestRemoveMember_AddressNotKnown(t *testing.T) {
	for _, mode := range []string{"404", "empty"} {
		t.Run(mode, func(t *testing.T) {
			rf := newReinviteFixture(t)
			addAcceptedMember(t, rf.f, rf.adminBearer, rf.memberBearer, rf.orgID, rf.memberEmail, "user")
			inv := rf.invite(t, "admin")
			rf.f.identity.emailLookup = mode

			rf.remove(t)

			if got := rf.invitationStatus(t, inv.ID); got != "pending" {
				t.Errorf("invitation status = %q, want pending", got)
			}
			rf.assertNoOrganization(t, rf.memberBearer)
			assertWarnedAboutUnknownAddress(t, rf)
		})
	}
}

func assertWarnedAboutUnknownAddress(t *testing.T, rf *reinviteFixture) {
	t.Helper()
	logs := rf.f.logs.String()
	warned := false
	for _, line := range strings.Split(logs, "\n") {
		if strings.Contains(line, `"level":"WARN"`) && strings.Contains(line, rf.memberUserID) && strings.Contains(line, rf.orgID) {
			warned = true
		}
	}
	if !warned {
		t.Errorf("no warning naming the organization and the user in: %s", logs)
	}
	if strings.Contains(strings.ToLower(logs), rf.memberEmail) {
		t.Errorf("the log carries the address: %s", logs)
	}
}

// identity does not answer: nothing is written, so the removal can be retried.
func TestRemoveMember_IdentityUnavailable(t *testing.T) {
	for _, mode := range []string{"500", "timeout", "malformed", "no route"} {
		t.Run(mode, func(t *testing.T) {
			rf := newReinviteFixture(t)
			addAcceptedMember(t, rf.f, rf.adminBearer, rf.memberBearer, rf.orgID, rf.memberEmail, "user")
			inv := rf.invite(t, "admin")
			rf.f.identity.emailLookup = mode

			rec := rf.f.do(t, http.MethodDelete, rf.memberPath(), rf.adminBearer, nil)
			if rec.Code != http.StatusBadGateway || !strings.Contains(rec.Body.String(), "organizations.identity_unavailable") {
				t.Fatalf("remove status = %d, want 502 identity_unavailable, body = %s", rec.Code, rec.Body.String())
			}

			id, _, status := rf.membership(t)
			if status != "active" {
				t.Errorf("membership status = %q, want active", status)
			}
			if got := rf.invitationStatus(t, inv.ID); got != "pending" {
				t.Errorf("invitation status = %q, want pending", got)
			}
			if n := len(rf.f.auditLogFor(t, "membership", id)); n != 1 {
				t.Errorf("membership audit rows = %d, want 1 (create)", n)
			}
			if n := len(rf.f.auditLogFor(t, "invitation", inv.ID)); n != 1 {
				t.Errorf("invitation audit rows = %d, want 1 (create)", n)
			}
			if strings.Contains(strings.ToLower(rf.f.logs.String()), rf.memberEmail) {
				t.Errorf("the log carries the address: %s", rf.f.logs.String())
			}

			rf.f.identity.emailLookup = ""
			rf.remove(t)
			if got := rf.invitationStatus(t, inv.ID); got != "revoked" {
				t.Errorf("invitation status after the retry = %q, want revoked", got)
			}
		})
	}
}

func TestRemoveMember_LeavesOtherInvitationsAlone(t *testing.T) {
	rf := newReinviteFixture(t)
	addAcceptedMember(t, rf.f, rf.adminBearer, rf.memberBearer, rf.orgID, rf.memberEmail, "user")
	otherAddress := pendingInvitation(t, rf.f, rf.adminBearer, rf.orgID, "someone-else@example.com")

	otherOrg := "b0000000-0000-7000-8000-000000097002"
	if rec := rf.f.do(t, http.MethodPost, "/v1/organizations", rf.otherBearer, map[string]string{"id": otherOrg, "name": "Elsewhere Co."}); rec.Code != http.StatusCreated {
		t.Fatalf("create other org status = %d, body = %s", rec.Code, rec.Body.String())
	}
	elsewhere := pendingInvitation(t, rf.f, rf.otherBearer, otherOrg, rf.memberEmail)

	rf.remove(t)

	for name, id := range map[string]string{"another address": otherAddress, "another organization": elsewhere} {
		if got := rf.invitationStatus(t, id); got != "pending" {
			t.Errorf("invitation for %s = %q, want pending", name, got)
		}
		if n := len(rf.f.auditLogFor(t, "invitation", id)); n != 1 {
			t.Errorf("audit rows for %s = %d, want 1 (create)", name, n)
		}
	}
	rec := rf.f.do(t, http.MethodGet, "/v1/organizations/me", rf.memberBearer, nil)
	var me api.OrganizationResponse
	if err := json.Unmarshal(rec.Body.Bytes(), &me); err != nil {
		t.Fatalf("decode: %v", err)
	}
	if me.ID != otherOrg {
		t.Errorf("organization = %q (status %d), want the other one %s", me.ID, rec.Code, otherOrg)
	}
}

func TestRemoveMember_ByPlatformOperator_WithdrawsTheInvitation(t *testing.T) {
	pf := newPlatformOrgFixture(t)
	f := pf.f
	inv := pendingInvitation(t, f, pf.orgAAdminTok, pf.orgA, pf.memberEmail)

	rec := f.do(t, http.MethodDelete, "/v1/organizations/"+pf.orgA+"/members/"+pf.orgAMemberID,
		f.platformOperatorToken(t, pf.operatorSub), nil)
	if rec.Code != http.StatusNoContent {
		t.Fatalf("operator remove status = %d, want 204, body = %s", rec.Code, rec.Body.String())
	}

	invRows := f.auditLogFor(t, "invitation", inv)
	if len(invRows) != 2 {
		t.Fatalf("invitation audit rows = %d, want 2 (create, revoked): %+v", len(invRows), invRows)
	}
	memberRows := membershipAuditRowsFor(t, f, pf.orgA, pf.orgAMemberID)
	for name, row := range map[string]auditRow{"invitation": invRows[1], "membership": memberRows[len(memberRows)-1]} {
		if row.ActorUserID != pf.operatorID || row.ActorScope != "platform_operator" {
			t.Errorf("%s row actor = %s scope %q, want the operator", name, row.ActorUserID, row.ActorScope)
		}
	}
}

// An invitation committed while the removal waited for the lock is withdrawn
// too, and is not dated before it was made.
func TestRemoveMember_WithdrawsAnInvitationItWaitedFor(t *testing.T) {
	rf := newReinviteFixture(t)
	addAcceptedMember(t, rf.f, rf.adminBearer, rf.memberBearer, rf.orgID, rf.memberEmail, "user")
	ctx := context.Background()

	tx := rf.lockOrganization(t)
	done := rf.serve(http.MethodDelete, rf.memberPath(), rf.adminBearer)
	rf.waitForBlockedRequest(t)
	var id string
	if err := tx.QueryRow(ctx,
		`INSERT INTO organizations.invitations (id, organization_id, email, role, invited_by, created_at, updated_at)
		 VALUES (gen_random_uuid(), $1, $2, 'admin', $3, clock_timestamp(), clock_timestamp())
		 RETURNING id::text`,
		rf.orgID, rf.memberEmail, rf.adminUserID).Scan(&id); err != nil {
		t.Fatalf("insert invitation: %v", err)
	}
	if err := tx.Commit(ctx); err != nil {
		t.Fatalf("commit: %v", err)
	}
	if code := <-done; code != http.StatusNoContent {
		t.Fatalf("remove status = %d, want 204", code)
	}

	var status string
	var ordered bool
	if err := rf.f.pool.QueryRow(ctx,
		`SELECT status, updated_at >= created_at FROM organizations.invitations WHERE id = $1`, id).Scan(&status, &ordered); err != nil {
		t.Fatalf("read invitation: %v", err)
	}
	if status != "revoked" || !ordered {
		t.Errorf("invitation = (%s, updated_at >= created_at: %t), want (revoked, true)", status, ordered)
	}
}

// Another account's accept has already read the pending invitation when the
// removal takes the lock first: the accept finds it revoked.
func TestRemoveMember_BeatsAnAcceptThatAlreadyReadTheInvitation(t *testing.T) {
	rf := newReinviteFixture(t)
	addAcceptedMember(t, rf.f, rf.adminBearer, rf.memberBearer, rf.orgID, rf.memberEmail, "user")
	inv := rf.invite(t, "admin")
	ctx := context.Background()

	tx := rf.lockOrganization(t)
	// Row lock waiters are served in order: the removal first.
	removed := rf.serve(http.MethodDelete, rf.memberPath(), rf.adminBearer)
	rf.waitForBlockedRequests(t, 1)
	accepted := rf.serve(http.MethodGet, "/v1/organizations/me", rf.twinBearer)
	rf.waitForBlockedRequests(t, 2)
	if err := tx.Commit(ctx); err != nil {
		t.Fatalf("commit: %v", err)
	}

	if code := <-removed; code != http.StatusNoContent {
		t.Errorf("remove status = %d, want 204", code)
	}
	if code := <-accepted; code != http.StatusNotFound {
		t.Errorf("accept status = %d, want 404", code)
	}
	if n := rf.twinMemberships(t); n != 0 {
		t.Errorf("new account memberships = %d, want 0", n)
	}
	if got := rf.invitationStatus(t, inv.ID); got != "revoked" {
		t.Errorf("invitation status = %q, want revoked", got)
	}
}
