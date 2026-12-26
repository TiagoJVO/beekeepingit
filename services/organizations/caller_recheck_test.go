package main

import (
	"context"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"time"
)

// callerFixture is an organization with its creator, a second admin who acts as
// the caller, and a plain member.
type callerFixture struct {
	*reinviteFixture

	callerBearer, callerUserID, callerEmail string
	plainUserID, pendingID                  string
	newcomerBearer, newcomerEmail           string
}

func newCallerFixture(t *testing.T) *callerFixture {
	t.Helper()
	adminSub := "a0001459-0001-4459-8459-000000000001"
	callerSub := "a0001459-0002-4459-8459-000000000002"
	plainSub := "a0001459-0003-4459-8459-000000000003"
	cf := &callerFixture{
		callerUserID: "a0000000-0000-7000-8000-000000145902",
		callerEmail:  "second-admin@example.com",
		plainUserID:  "a0000000-0000-7000-8000-000000145903",
	}
	plainEmail := "plain@example.com"
	newcomerSub := "a0001459-0004-4459-8459-000000000004"
	cf.newcomerEmail = "newcomer@example.com"
	f := newOrgFixtureWithEmailClaims(t,
		map[string]stubUser{
			adminSub:    {UserID: "a0000000-0000-7000-8000-000000145901"},
			callerSub:   {UserID: cf.callerUserID, Email: cf.callerEmail},
			plainSub:    {UserID: cf.plainUserID, Email: plainEmail},
			newcomerSub: {UserID: "a0000000-0000-7000-8000-000000145904", Email: cf.newcomerEmail},
		},
		map[string]tokenClaim{
			callerSub:   {Email: cf.callerEmail, EmailVerified: true},
			plainSub:    {Email: plainEmail, EmailVerified: true},
			newcomerSub: {Email: cf.newcomerEmail, EmailVerified: true},
		},
	)
	adminBearer := f.token(t, adminSub)
	cf.callerBearer = f.token(t, callerSub)
	cf.newcomerBearer = f.token(t, newcomerSub)
	cf.reinviteFixture = &reinviteFixture{f: f, orgID: "b0000000-0000-7000-8000-000000145901", adminBearer: adminBearer}
	if rec := f.do(t, http.MethodPost, "/v1/organizations", adminBearer, map[string]string{"id": cf.orgID, "name": "Recheck Co."}); rec.Code != http.StatusCreated {
		t.Fatalf("create org status = %d, body = %s", rec.Code, rec.Body.String())
	}
	addAcceptedMember(t, f, adminBearer, cf.callerBearer, cf.orgID, cf.callerEmail, "admin")
	addAcceptedMember(t, f, adminBearer, f.token(t, plainSub), cf.orgID, plainEmail, "user")

	cf.memberEmail = "pending@example.com"
	cf.pendingID = cf.invite(t, "user").ID
	backdateDelivery(t, f, cf.pendingID, 5*time.Minute)
	return cf
}

// inviteNewcomer invites someone with no membership yet and returns their token.
func (cf *callerFixture) inviteNewcomer(t *testing.T) string {
	t.Helper()
	cf.memberEmail = cf.newcomerEmail
	cf.invite(t, "user")
	return cf.newcomerBearer
}

// A request is authorized before its body is read and before it waits for the
// organization lock, so the caller can be removed or demoted in between. Each
// write checks again under the lock.
func TestAdminWrites_RecheckTheCallerUnderTheLock(t *testing.T) {
	const (
		removeCaller = `UPDATE organizations.memberships SET status = 'removed', updated_at = clock_timestamp()
			WHERE organization_id = $1 AND user_id = $2`
		demoteCaller = `UPDATE organizations.memberships SET role = 'user' WHERE organization_id = $1 AND user_id = $2`
	)
	org := func(cf *callerFixture) string { return "/v1/organizations/" + cf.orgID }
	cases := []struct {
		name, method string
		path         func(cf *callerFixture) string
		body         func(cf *callerFixture) string
		// unchanged counts what the request would have changed: 1 while untouched.
		unchanged string
	}{
		{
			name: "invite their own address", method: http.MethodPost,
			path: func(cf *callerFixture) string { return org(cf) + "/invitations" },
			body: func(cf *callerFixture) string { return `{"email":"` + cf.callerEmail + `","role":"admin"}` },
			// The only invitation ever made to the caller is the one they accepted.
			unchanged: `SELECT count(*) FROM organizations.invitations WHERE email = 'second-admin@example.com'`,
		},
		{
			name: "change a role", method: http.MethodPatch,
			path:      func(cf *callerFixture) string { return org(cf) + "/members/" + cf.plainUserID },
			body:      func(*callerFixture) string { return `{"role":"admin"}` },
			unchanged: `SELECT count(*) FROM organizations.memberships WHERE role = 'user' AND status = 'active' AND user_id = 'a0000000-0000-7000-8000-000000145903'`,
		},
		{
			name: "remove a member", method: http.MethodDelete,
			path:      func(cf *callerFixture) string { return org(cf) + "/members/" + cf.plainUserID },
			unchanged: `SELECT count(*) FROM organizations.memberships WHERE status = 'active' AND user_id = 'a0000000-0000-7000-8000-000000145903'`,
		},
		{
			name: "resend an invitation", method: http.MethodPost,
			path:      func(cf *callerFixture) string { return org(cf) + "/invitations/" + cf.pendingID + "/resend" },
			unchanged: `SELECT delivery_attempts::bigint FROM organizations.invitations WHERE email = 'pending@example.com'`,
		},
		{
			name: "revoke an invitation", method: http.MethodDelete,
			path:      func(cf *callerFixture) string { return org(cf) + "/invitations/" + cf.pendingID },
			unchanged: `SELECT count(*) FROM organizations.invitations WHERE email = 'pending@example.com' AND status = 'pending'`,
		},
		{
			name: "rename the organization", method: http.MethodPatch,
			path:      org,
			body:      func(*callerFixture) string { return `{"name":"Taken Over"}` },
			unchanged: `SELECT count(*) FROM organizations.organizations WHERE name = 'Recheck Co.'`,
		},
	}
	for _, change := range []struct {
		name, sql string
		want      int
	}{
		{"removed", removeCaller, http.StatusNotFound},
		{"demoted", demoteCaller, http.StatusForbidden},
	} {
		for _, tc := range cases {
			t.Run(change.name+"/"+tc.name, func(t *testing.T) {
				cf := newCallerFixture(t)
				ctx := context.Background()
				var body string
				if tc.body != nil {
					body = tc.body(cf)
				}

				before := len(cf.f.auditLogFor(t, "organization", cf.orgID))
				tx := cf.lockOrganization(t)
				done := make(chan *httptest.ResponseRecorder, 1)
				path := tc.path(cf)
				go func() {
					rec := httptest.NewRecorder()
					req := httptest.NewRequest(tc.method, path, strings.NewReader(body))
					req.Header.Set("Authorization", cf.callerBearer)
					req.Header.Set("If-Match", "*")
					cf.f.srv.Router().ServeHTTP(rec, req)
					done <- rec
				}()
				cf.waitForBlockedRequest(t)
				if _, err := tx.Exec(ctx, change.sql, cf.orgID, cf.callerUserID); err != nil {
					t.Fatalf("change the caller: %v", err)
				}
				if err := tx.Commit(ctx); err != nil {
					t.Fatalf("commit: %v", err)
				}

				if rec := <-done; rec.Code != change.want {
					t.Fatalf("status = %d, want %d, body = %s", rec.Code, change.want, rec.Body.String())
				}
				var n int64
				if err := cf.f.pool.QueryRow(ctx, tc.unchanged).Scan(&n); err != nil || n != 1 {
					t.Errorf("unchanged check = %d (err %v), want 1", n, err)
				}
				if after := len(cf.f.auditLogFor(t, "organization", cf.orgID)); after != before {
					t.Errorf("organization audit rows = %d, want %d", after, before)
				}
			})
		}
	}
}

// The mirror of TestRemoveMember_IsDatedAfterAnInvitationItWaitedFor: an
// invitation that waited behind a removal is newer than it, and works.
func TestInvitation_IsDatedAfterARemovalItWaitedFor(t *testing.T) {
	rf := newReinviteFixture(t)
	addAcceptedMember(t, rf.f, rf.adminBearer, rf.memberBearer, rf.orgID, rf.memberEmail, "user")
	ctx := context.Background()

	tx := rf.lockOrganization(t)
	done := make(chan int, 1)
	go func() {
		rec := httptest.NewRecorder()
		req := httptest.NewRequest(http.MethodPost, "/v1/organizations/"+rf.orgID+"/invitations",
			strings.NewReader(`{"email":"`+rf.memberEmail+`"}`))
		req.Header.Set("Authorization", rf.adminBearer)
		rf.f.srv.Router().ServeHTTP(rec, req)
		done <- rec.Code
	}()
	rf.waitForBlockedRequest(t)
	if _, err := tx.Exec(ctx,
		`UPDATE organizations.memberships SET status = 'removed', updated_at = clock_timestamp()
		 WHERE organization_id = $1 AND user_id = $2`, rf.orgID, rf.memberUserID); err != nil {
		t.Fatalf("remove member: %v", err)
	}
	if err := tx.Commit(ctx); err != nil {
		t.Fatalf("commit: %v", err)
	}
	if code := <-done; code != http.StatusCreated {
		t.Fatalf("invite status = %d, want 201", code)
	}

	if rec := rf.f.do(t, http.MethodGet, "/v1/organizations/me", rf.memberBearer, nil); rec.Code != http.StatusOK {
		t.Fatalf("GET /me status = %d, want 200, body = %s", rec.Code, rec.Body.String())
	}
}

// New pods take traffic before the migration Job has run (ADR-0023), so only
// the send path may depend on the column migration 00009 adds.
func TestSignInListAndRevoke_WorkBeforeTheAttemptTimesColumnExists(t *testing.T) {
	rf := newReinviteFixture(t)
	mine := rf.invite(t, "user")
	email := rf.memberEmail
	rf.memberEmail = "someone-else@example.com"
	other := rf.invite(t, "user")
	rf.memberEmail = email
	if _, err := rf.f.pool.Exec(context.Background(),
		`ALTER TABLE organizations.invitations DROP COLUMN delivery_attempt_times`); err != nil {
		t.Fatalf("drop the column: %v", err)
	}

	invitations := "/v1/organizations/" + rf.orgID + "/invitations"
	if rec := rf.f.do(t, http.MethodGet, invitations, rf.adminBearer, nil); rec.Code != http.StatusOK {
		t.Errorf("list status = %d, want 200, body = %s", rec.Code, rec.Body.String())
	}
	if rec := rf.f.do(t, http.MethodDelete, invitations+"/"+other.ID, rf.adminBearer, nil); rec.Code != http.StatusNoContent {
		t.Errorf("revoke status = %d, want 204, body = %s", rec.Code, rec.Body.String())
	}
	if rec := rf.f.do(t, http.MethodGet, "/v1/organizations/me", rf.memberBearer, nil); rec.Code != http.StatusOK {
		t.Errorf("accept-on-login status = %d, want 200, body = %s", rec.Code, rec.Body.String())
	}
	if got := rf.invitationStatus(t, mine.ID); got != "accepted" {
		t.Errorf("invitation status = %q, want accepted", got)
	}
}
