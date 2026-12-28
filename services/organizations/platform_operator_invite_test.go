package main

// Integration tests for #1115 (FR-ONB-3, NFR-ROL-1, D-32, ADR-0021): a verified
// platform operator may create an invitation for any organization. Listing,
// resending and withdrawing invitations stay with the organization's admins.

import (
	"context"
	"encoding/json"
	"fmt"
	"net/http"
	"testing"

	"github.com/TiagoJVO/beekeepingit/services/organizations/api"
)

func invitationsPath(orgID string) string { return "/v1/organizations/" + orgID + "/invitations" }

func invitationRows(t *testing.T, f *orgFixture, orgID string) int {
	t.Helper()
	var n int
	if err := f.pool.QueryRow(context.Background(),
		`SELECT count(*) FROM organizations.invitations WHERE organization_id = $1`, orgID).Scan(&n); err != nil {
		t.Fatalf("count invitations: %v", err)
	}
	return n
}

func TestPlatformOperator_CreatesInvitation(t *testing.T) {
	mailer := &fakeMailer{}
	pf := newPlatformOrgFixture(t, api.WithMailer(mailer, testAppBaseURL))
	f := pf.f
	operatorTok := f.platformOperatorToken(t, pf.operatorSub)

	for _, tc := range []struct{ email, role, wantRole string }{
		{email: "invited-user@example.com", role: "", wantRole: "user"},
		{email: "invited-admin@example.com", role: "admin", wantRole: "admin"},
	} {
		body := map[string]string{"email": tc.email}
		if tc.role != "" {
			body["role"] = tc.role
		}
		rec := f.do(t, http.MethodPost, invitationsPath(pf.orgA), operatorTok, body)
		if rec.Code != http.StatusCreated {
			t.Fatalf("operator invite status = %d, want 201, body = %s", rec.Code, rec.Body.String())
		}
		var created api.InvitationResponse
		if err := json.Unmarshal(rec.Body.Bytes(), &created); err != nil {
			t.Fatalf("decode: %v", err)
		}
		if created.Role != tc.wantRole {
			t.Errorf("role = %q, want %q", created.Role, tc.wantRole)
		}

		var orgID, invitedBy string
		if err := f.pool.QueryRow(context.Background(),
			`SELECT organization_id::text, invited_by::text FROM organizations.invitations WHERE id = $1`,
			created.ID).Scan(&orgID, &invitedBy); err != nil {
			t.Fatalf("read invitation: %v", err)
		}
		if orgID != pf.orgA || invitedBy != pf.operatorID {
			t.Errorf("row organization_id = %q, invited_by = %q, want %q, %q", orgID, invitedBy, pf.orgA, pf.operatorID)
		}

		rows := f.auditLogFor(t, "invitation", created.ID)
		if len(rows) != 1 {
			t.Fatalf("audit rows = %d, want 1", len(rows))
		}
		if rows[0].ActorUserID != pf.operatorID || rows[0].ActorScope != "platform_operator" {
			t.Errorf("audit actor = %q/%q, want %q/platform_operator", rows[0].ActorUserID, rows[0].ActorScope, pf.operatorID)
		}
	}
}

// The hourly budget belongs to the organization: what its admin has spent, the
// operator cannot spend again.
func TestPlatformOperator_Invite_SharesTheHourlyBudget(t *testing.T) {
	mailer := &fakeMailer{}
	pf := newPlatformOrgFixture(t, api.WithMailer(mailer, testAppBaseURL))
	f := pf.f
	operatorTok := f.platformOperatorToken(t, pf.operatorSub)

	// The budget is 20 per hour; the fixture's own invitation is one of them.
	for i := range 19 {
		rec := f.do(t, http.MethodPost, invitationsPath(pf.orgA), pf.orgAAdminTok,
			map[string]string{"email": fmt.Sprintf("invitee%d@example.com", i)})
		if rec.Code != http.StatusCreated {
			t.Fatalf("admin invitation %d status = %d, body = %s", i, rec.Code, rec.Body.String())
		}
	}

	sent, rows := len(mailer.messages()), invitationRows(t, f, pf.orgA)
	rec := f.do(t, http.MethodPost, invitationsPath(pf.orgA), operatorTok,
		map[string]string{"email": "one-too-many@example.com"})
	if rec.Code != http.StatusTooManyRequests {
		t.Fatalf("operator over-budget status = %d, want 429, body = %s", rec.Code, rec.Body.String())
	}
	if len(mailer.messages()) != sent || invitationRows(t, f, pf.orgA) != rows {
		t.Errorf("the refused invitation was mailed or stored")
	}
}

// The daily ceiling covers the whole environment, the operator included.
func TestPlatformOperator_Invite_HeldByTheDailyCeiling(t *testing.T) {
	mailer := &fakeMailer{}
	pf := newPlatformOrgFixture(t, api.WithMailer(mailer, testAppBaseURL), api.WithDailyCeiling(3))
	f := pf.f
	operatorTok := f.platformOperatorToken(t, pf.operatorSub)

	// One was sent by the fixture; another organization spends the rest.
	for i := range 2 {
		rec := f.do(t, http.MethodPost, invitationsPath(pf.orgB), pf.orgBAdminTok,
			map[string]string{"email": fmt.Sprintf("invitee%d@example.com", i)})
		if rec.Code != http.StatusCreated {
			t.Fatalf("invitation %d status = %d, body = %s", i, rec.Code, rec.Body.String())
		}
	}

	sent, rows := len(mailer.messages()), invitationRows(t, f, pf.orgA)
	rec := f.do(t, http.MethodPost, invitationsPath(pf.orgA), operatorTok,
		map[string]string{"email": "one-too-many@example.com"})
	if rec.Code != http.StatusTooManyRequests {
		t.Fatalf("operator over-ceiling status = %d, want 429, body = %s", rec.Code, rec.Body.String())
	}
	if len(mailer.messages()) != sent || invitationRows(t, f, pf.orgA) != rows {
		t.Errorf("the refused invitation was mailed or stored")
	}
}

func TestInvite_OthersAreStillRefused(t *testing.T) {
	pf := newPlatformOrgFixture(t)
	f := pf.f
	operatorTok := f.platformOperatorToken(t, pf.operatorSub)

	for _, tc := range []struct {
		name, orgID, bearer string
		want                int
	}{
		{"operator, no such organization", "d0000000-0000-7000-8000-0000000000ee", operatorTok, http.StatusNotFound},
		{"groups claim only", pf.orgA, f.groupsOnlyToken(t, pf.operatorSub), http.StatusNotFound},
		{"admin of another organization", pf.orgA, pf.orgBAdminTok, http.StatusNotFound},
		{"plain member", pf.orgA, pf.orgAMemberTok, http.StatusForbidden},
	} {
		rec := f.do(t, http.MethodPost, invitationsPath(tc.orgID), tc.bearer,
			map[string]string{"email": "someone@example.com"})
		if rec.Code != tc.want {
			t.Errorf("%s: status = %d, want %d, body = %s", tc.name, rec.Code, tc.want, rec.Body.String())
		}
	}
}

func TestPlatformOperator_CannotListResendOrWithdrawInvitations(t *testing.T) {
	pf := newPlatformOrgFixture(t)
	f := pf.f
	operatorTok := f.platformOperatorToken(t, pf.operatorSub)

	rec := f.do(t, http.MethodPost, invitationsPath(pf.orgA), pf.orgAAdminTok,
		map[string]string{"email": "pending@example.com"})
	if rec.Code != http.StatusCreated {
		t.Fatalf("admin invite status = %d, body = %s", rec.Code, rec.Body.String())
	}
	var created api.InvitationResponse
	if err := json.Unmarshal(rec.Body.Bytes(), &created); err != nil {
		t.Fatalf("decode: %v", err)
	}
	one := invitationsPath(pf.orgA) + "/" + created.ID

	for _, tc := range []struct{ method, path string }{
		{http.MethodGet, invitationsPath(pf.orgA)},
		{http.MethodPost, one + "/resend"},
		{http.MethodDelete, one},
	} {
		if rec := f.do(t, tc.method, tc.path, operatorTok, nil); rec.Code != http.StatusNotFound {
			t.Errorf("operator %s %s status = %d, want 404, body = %s", tc.method, tc.path, rec.Code, rec.Body.String())
		}
	}
}
