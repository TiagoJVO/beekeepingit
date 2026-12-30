package main

import (
	"context"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"slices"
	"strings"
	"testing"
	"time"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5"

	"github.com/TiagoJVO/beekeepingit/services/organizations/api"
	"github.com/TiagoJVO/beekeepingit/services/servicetemplate/contracttest"
)

// Leaving, switching and deleting an organization (#506, FR-ONB-3, FR-TEN-2,
// FR-HIS-1, D-3).

type person struct{ id, email, bearer string }

// departFixture: organization A with its admin (alice) and a member (carol),
// organization B with its admin (bob), and dave, who has none. Every address is
// verified unless a test says otherwise.
type departFixture struct {
	f                       *orgFixture
	orgA, orgB              string
	alice, bob, carol, dave person
	erin, unverified        person
}

func newDepartFixture(t *testing.T, opts ...api.RouterOption) *departFixture {
	t.Helper()
	users := map[string]stubUser{}
	claims := map[string]tokenClaim{}
	ids := map[string]person{}
	for i, name := range []string{"alice", "bob", "carol", "dave", "erin", "unverified"} {
		sub := "a0000506-0000-4506-8506-00000000000" + string(rune('1'+i))
		p := person{id: "a0000000-0000-7000-8000-00000050600" + string(rune('1'+i)), email: name + "@example.com"}
		users[sub] = stubUser{UserID: p.id, Email: p.email}
		claims[sub] = tokenClaim{Email: p.email, EmailVerified: name != "unverified"}
		ids[name] = p
	}
	f := newOrgFixtureWithMailer(t, users, claims, opts...)
	for sub, u := range users {
		name := strings.TrimSuffix(u.Email, "@example.com")
		p := ids[name]
		p.bearer = f.token(t, sub)
		ids[name] = p
	}
	d := &departFixture{
		f: f, orgA: "b0000000-0000-7000-8000-00000000506a", orgB: "b0000000-0000-7000-8000-00000000506b",
		alice: ids["alice"], bob: ids["bob"], carol: ids["carol"], dave: ids["dave"], erin: ids["erin"],
		unverified: ids["unverified"],
	}
	d.create(t, d.alice, d.orgA, "Org A", http.StatusCreated)
	d.create(t, d.bob, d.orgB, "Org B", http.StatusCreated)
	addAcceptedMember(t, f, d.alice.bearer, d.carol.bearer, d.orgA, d.carol.email, "user")
	return d
}

func (d *departFixture) create(t *testing.T, p person, orgID, name string, want int) {
	t.Helper()
	rec := d.f.do(t, http.MethodPost, "/v1/organizations", p.bearer, map[string]string{"id": orgID, "name": name})
	if rec.Code != want {
		t.Fatalf("create %s = %d, want %d, body = %s", name, rec.Code, want, rec.Body.String())
	}
}

func (d *departFixture) invite(t *testing.T, admin person, orgID, email string) string {
	t.Helper()
	return pendingInvitation(t, d.f, admin.bearer, orgID, email)
}

func leavePath(orgID string) string { return "/v1/organizations/" + orgID + "/leave" }
func checkPath(orgID string) string { return "/v1/organizations/" + orgID + "/leave-check" }
func acceptPath(id string) string   { return "/v1/organizations/me/invitations/" + id + "/accept" }
func expect(outcome string) any     { return map[string]string{"expected_outcome": outcome} }
func switching(org, outcome string) any {
	return map[string]string{"leaving_organization_id": org, "expected_outcome": outcome}
}

var joining = map[string]any{"leaving_organization_id": nil, "expected_outcome": nil}

func wantStatus(t *testing.T, what string, rec *httptest.ResponseRecorder, status int, code string) {
	t.Helper()
	var p struct{ Code string }
	_ = json.Unmarshal(rec.Body.Bytes(), &p)
	if rec.Code != status || (code != "" && p.Code != code) {
		t.Errorf("%s = %d %q, want %d %q, body = %s", what, rec.Code, p.Code, status, code, rec.Body.String())
	}
}

func (d *departFixture) count(t *testing.T, query string, args ...any) (n int) {
	t.Helper()
	if err := d.f.pool.QueryRow(context.Background(), query, args...).Scan(&n); err != nil {
		t.Fatalf("%s: %v", query, err)
	}
	return n
}

// state is an organization's rows as one line, to compare before and after.
func (d *departFixture) state(t *testing.T, orgID string) (s string) {
	t.Helper()
	if err := d.f.pool.QueryRow(context.Background(), `SELECT concat_ws(' | ',
		(SELECT string_agg(o::text, ',') FROM organizations.organizations o WHERE id = $1),
		(SELECT string_agg(m::text, ',' ORDER BY id) FROM organizations.memberships m WHERE organization_id = $1),
		(SELECT string_agg(i::text, ',' ORDER BY id) FROM organizations.invitations i WHERE organization_id = $1),
		(SELECT string_agg(a::text, ',' ORDER BY id) FROM organizations.audit_log a WHERE organization_id = $1))`,
		orgID).Scan(&s); err != nil {
		t.Fatalf("read organization: %v", err)
	}
	return s
}

func (d *departFixture) membershipStatus(t *testing.T, orgID string, p person) (status string) {
	t.Helper()
	err := d.f.pool.QueryRow(context.Background(),
		`SELECT status FROM organizations.memberships WHERE organization_id = $1 AND user_id = $2`, orgID, p.id).Scan(&status)
	if err != nil && err != pgx.ErrNoRows {
		t.Fatalf("read membership: %v", err)
	}
	return status
}

func (d *departFixture) myInvitations(t *testing.T, p person) []string {
	t.Helper()
	rec := d.f.do(t, http.MethodGet, "/v1/organizations/me/invitations", p.bearer, nil)
	if rec.Code != http.StatusOK {
		t.Fatalf("list my invitations = %d, body = %s", rec.Code, rec.Body.String())
	}
	var list struct {
		Data []api.MyInvitationResponse `json:"data"`
	}
	if err := json.Unmarshal(rec.Body.Bytes(), &list); err != nil {
		t.Fatalf("decode: %v", err)
	}
	ids := []string{}
	for _, inv := range list.Data {
		ids = append(ids, inv.ID)
	}
	return ids
}

func TestLeave_MemberLeaves(t *testing.T) {
	d := newDepartFixture(t)
	own := d.invite(t, d.alice, d.orgA, d.carol.email)
	elsewhere := d.invite(t, d.bob, d.orgB, d.carol.email)
	bobsOwn := d.invite(t, d.bob, d.orgB, d.dave.email)

	rec := d.f.do(t, http.MethodGet, checkPath(d.orgA), d.carol.bearer, nil)
	if rec.Code != http.StatusOK || !strings.Contains(rec.Body.String(), `"outcome":"leave","member_count":2`) {
		t.Fatalf("leave check = %d %s", rec.Code, rec.Body.String())
	}
	wantStatus(t, "leave", d.f.do(t, http.MethodPost, leavePath(d.orgA), d.carol.bearer, expect("leave")),
		http.StatusNoContent, "")

	if got := d.membershipStatus(t, d.orgA, d.carol); got != "removed" {
		t.Errorf("membership = %q, want removed", got)
	}
	rows := membershipAuditRowsFor(t, d.f, d.orgA, d.carol.id)
	last := rows[len(rows)-1]
	assertFieldChange(t, last, "status", "active", "removed")
	if last.ActorUserID != d.carol.id || last.ActorScope != "member" {
		t.Errorf("actor = %s %q, want the leaver", last.ActorUserID, last.ActorScope)
	}
	invRows := d.f.auditLogFor(t, "invitation", own)
	assertFieldChange(t, invRows[len(invRows)-1], "status", "pending", "revoked")

	// The invitation that was waiting elsewhere moves nobody by itself.
	wantStatus(t, "GET /me", d.f.do(t, http.MethodGet, "/v1/organizations/me", d.carol.bearer, nil), http.StatusNotFound, "")
	wantStatus(t, "leave again", d.f.do(t, http.MethodPost, leavePath(d.orgA), d.carol.bearer, expect("leave")),
		http.StatusNotFound, "")
	if got := d.myInvitations(t, d.carol); !slices.Equal(got, []string{elsewhere}) {
		t.Errorf("my invitations = %v, want only %s", got, elsewhere)
	}
	if n := d.count(t, `SELECT count(*) FROM organizations.invitations WHERE requires_acceptance AND id = $1`, bobsOwn); n != 0 {
		t.Error("another address's invitation was marked")
	}
	rec = d.f.do(t, http.MethodPost, acceptPath(elsewhere), d.carol.bearer, joining)
	wantStatus(t, "accept", rec, http.StatusOK, "")
	if d.membershipStatus(t, d.orgB, d.carol) != "active" || rec.Header().Get("ETag") == "" {
		t.Errorf("carol did not join B: %s", rec.Body.String())
	}

	// An invitation made later joins at sign-in, as before.
	wantStatus(t, "leave B", d.f.do(t, http.MethodPost, leavePath(d.orgB), d.carol.bearer, expect("leave")),
		http.StatusNoContent, "")
	d.invite(t, d.alice, d.orgA, d.carol.email)
	wantStatus(t, "GET /me after a new invitation",
		d.f.do(t, http.MethodGet, "/v1/organizations/me", d.carol.bearer, nil), http.StatusOK, "")
}

func TestLeave_RefusalsChangeNothing(t *testing.T) {
	d := newDepartFixture(t)
	before := d.state(t, d.orgA) + d.state(t, d.orgB)

	rec := d.f.do(t, http.MethodGet, checkPath(d.orgA), d.alice.bearer, nil)
	if !strings.Contains(rec.Body.String(), `"outcome":"hand_over_first"`) {
		t.Errorf("only admin with members: %s", rec.Body.String())
	}
	rec = d.f.do(t, http.MethodGet, checkPath(d.orgB), d.bob.bearer, nil)
	if !strings.Contains(rec.Body.String(), `"outcome":"delete_organization","member_count":1`) {
		t.Errorf("last member: %s", rec.Body.String())
	}

	for _, tc := range []struct {
		name   string
		who    person
		org    string
		body   any
		status int
		code   string
	}{
		{"only admin, leave", d.alice, d.orgA, expect("leave"), 409, "organization.last_admin"},
		{"only admin, delete", d.alice, d.orgA, expect("delete_organization"), 409, "organization.last_admin"},
		{"last member without the warning", d.bob, d.orgB, expect("leave"), 409, "organization.outcome_changed"},
		{"member who thinks they are last", d.carol, d.orgA, expect("delete_organization"), 409, "organization.outcome_changed"},
		{"no body", d.bob, d.orgB, nil, 422, "validation.failed"},
		{"no expectation", d.bob, d.orgB, map[string]string{}, 422, "validation.failed"},
		{"hand_over_first expected", d.bob, d.orgB, expect("hand_over_first"), 422, "validation.failed"},
		{"another organization", d.bob, d.orgA, expect("leave"), 404, ""},
		{"no organization", d.dave, d.orgA, expect("leave"), 404, ""},
	} {
		wantStatus(t, tc.name, d.f.do(t, http.MethodPost, leavePath(tc.org), tc.who.bearer, tc.body), tc.status, tc.code)
	}
	wantStatus(t, "check of another organization", d.f.do(t, http.MethodGet, checkPath(d.orgA), d.bob.bearer, nil), 404, "")
	// A platform operator has no membership to leave.
	operator := d.f.platformOperatorToken(t, "a0000506-0000-4506-8506-000000000004")
	wantStatus(t, "operator check", d.f.do(t, http.MethodGet, checkPath(d.orgA), operator, nil), 404, "")
	wantStatus(t, "operator leave", d.f.do(t, http.MethodPost, leavePath(d.orgA), operator, expect("leave")), 404, "")

	if after := d.state(t, d.orgA) + d.state(t, d.orgB); after != before {
		t.Errorf("a refusal changed something:\n%s\n%s", before, after)
	}
}

func TestLeave_LastMemberDeletesTheOrganization(t *testing.T) {
	d := newDepartFixture(t)
	toB := d.invite(t, d.alice, d.orgA, d.bob.email)
	waiting := d.invite(t, d.alice, d.orgA, d.dave.email)
	fromA := d.invite(t, d.bob, d.orgB, d.alice.email)
	wantStatus(t, "carol leaves", d.f.do(t, http.MethodPost, leavePath(d.orgA), d.carol.bearer, expect("leave")), 204, "")
	history := d.count(t, `SELECT count(*) FROM organizations.audit_log WHERE organization_id = $1`, d.orgA)
	other := d.state(t, d.orgB)

	wantStatus(t, "delete", d.f.do(t, http.MethodPost, leavePath(d.orgA), d.alice.bearer, expect("delete_organization")), 204, "")

	for table, column := range map[string]string{"organizations": "id", "memberships": "organization_id", "invitations": "organization_id"} {
		if n := d.count(t, `SELECT count(*) FROM organizations.`+table+` WHERE `+column+` = $1`, d.orgA); n != 0 {
			t.Errorf("%s still holds %d rows", table, n)
		}
	}
	if n := d.count(t, `SELECT count(*) FROM organizations.pending_purges WHERE organization_id = $1`, d.orgA); n != 1 {
		t.Errorf("purge orders = %d, want 1", n)
	}
	if n := d.count(t, `SELECT count(*) FROM organizations.audit_log WHERE organization_id = $1`, d.orgA); n != history {
		t.Errorf("history rows = %d, want %d: a deletion writes none", n, history)
	}
	// B changed only by the mark on the invitation that was waiting for alice.
	if n := d.count(t, `SELECT count(*) FROM organizations.invitations WHERE id = $1 AND requires_acceptance`, fromA); n != 1 {
		t.Error("the invitation waiting elsewhere does not require acceptance")
	}
	if _, err := d.f.pool.Exec(context.Background(),
		`UPDATE organizations.invitations SET requires_acceptance = false WHERE id = $1`, fromA); err != nil {
		t.Fatal(err)
	}
	if got := d.state(t, d.orgB); got != other {
		t.Errorf("another organization changed:\n%s\n%s", other, got)
	}
	logs := d.f.logs.String()
	if i := strings.Index(logs, `"msg":"organization deleted"`); i < 0 {
		t.Error("no log record of the deletion")
	} else if line, _, _ := strings.Cut(logs[i:], "\n"); !strings.Contains(line, d.orgA) || !strings.Contains(line, d.alice.id) ||
		strings.Contains(line, d.alice.email) {
		t.Errorf("deletion log = %s", line)
	}

	wantStatus(t, "GET", d.f.do(t, http.MethodGet, "/v1/organizations/"+d.orgA, d.alice.bearer, nil), 404, "")
	wantStatus(t, "delete again", d.f.do(t, http.MethodPost, leavePath(d.orgA), d.alice.bearer, expect("delete_organization")), 404, "")
	// The invitations went with the organization.
	wantStatus(t, "accept a deleted organization's invitation",
		d.f.do(t, http.MethodPost, acceptPath(waiting), d.dave.bearer, joining), 404, "")
	wantStatus(t, "and another", d.f.do(t, http.MethodPost, acceptPath(toB), d.bob.bearer, switching(d.orgB, "delete_organization")), 404, "")
}

// The id of a deleted organization cannot be claimed while its data waits.
func TestLeave_DeletedIDIsNotReusableUntilPurged(t *testing.T) {
	d := newDepartFixture(t)
	wantStatus(t, "delete", d.f.do(t, http.MethodPost, leavePath(d.orgB), d.bob.bearer, expect("delete_organization")), 204, "")
	d.create(t, d.dave, d.orgB, "Claimed", http.StatusConflict)
	if d.membershipStatus(t, d.orgB, d.dave) != "" || d.count(t, `SELECT count(*) FROM organizations.organizations WHERE id = $1`, d.orgB) != 0 {
		t.Error("the refused create left rows")
	}
	if _, err := d.f.pool.Exec(context.Background(), `DELETE FROM organizations.pending_purges`); err != nil {
		t.Fatal(err)
	}
	d.create(t, d.dave, d.orgB, "Purged, so free", http.StatusCreated)
}

// The same, when the create arrives while the deletion is committing.
func TestLeave_CreateRacingTheDeletionIsRefused(t *testing.T) {
	d := newDepartFixture(t)
	ctx := context.Background()
	tx, err := d.f.pool.Begin(ctx)
	if err != nil {
		t.Fatal(err)
	}
	defer tx.Rollback(ctx) //nolint:errcheck // test
	for _, q := range []string{
		`DELETE FROM organizations.memberships WHERE organization_id = $1`,
		`DELETE FROM organizations.organizations WHERE id = $1`,
		`INSERT INTO organizations.pending_purges (organization_id, deleted_by) VALUES ($1, gen_random_uuid())`,
	} {
		if _, err := tx.Exec(ctx, q, d.orgB); err != nil {
			t.Fatalf("%s: %v", q, err)
		}
	}
	done := d.serve(http.MethodPost, "/v1/organizations", d.dave, map[string]string{"id": d.orgB, "name": "Claimed"})
	d.waitBlocked(t, 1)
	if err := tx.Commit(ctx); err != nil {
		t.Fatal(err)
	}
	wantStatus(t, "racing create", <-done, http.StatusConflict, "")
}

// One account cannot fill the purge queue, or reset its mail limits without
// end, by creating and deleting.
func TestLeave_ThreeWaitingDeletionsBlockAFourthOrganization(t *testing.T) {
	d := newDepartFixture(t)
	id := func(i int) string { return "b0000000-0000-7000-8000-0000005060d" + string(rune('0'+i)) }
	for i := range 3 {
		d.create(t, d.dave, id(i), "Again", http.StatusCreated)
		wantStatus(t, "delete", d.f.do(t, http.MethodPost, leavePath(id(i)), d.dave.bearer, expect("delete_organization")), 204, "")
	}
	rec := d.f.do(t, http.MethodPost, "/v1/organizations", d.dave.bearer, map[string]string{"id": id(3), "name": "Fourth"})
	wantStatus(t, "fourth", rec, http.StatusTooManyRequests, "organization.too_many_deletions")
	if rec.Header().Get("Retry-After") == "" || d.membershipStatus(t, id(3), d.dave) != "" ||
		d.count(t, `SELECT count(*) FROM organizations.organizations WHERE id = $1`, id(3)) != 0 {
		t.Error("no Retry-After, or the refused create left rows")
	}
	if n := d.count(t, `SELECT count(*) FROM organizations.pending_purges WHERE deleted_by = $1`, d.dave.id); n != 3 {
		t.Errorf("orders by dave = %d, want 3", n)
	}
	d.create(t, d.erin, id(4), "Someone else", http.StatusCreated)
	// The purge closes an order.
	if _, err := d.f.pool.Exec(context.Background(),
		`DELETE FROM organizations.pending_purges WHERE organization_id = $1`, id(0)); err != nil {
		t.Fatal(err)
	}
	d.create(t, d.dave, id(3), "Fourth", http.StatusCreated)
}

func TestLeave_DeletingDoesNotFreeTheDailyMailCeiling(t *testing.T) {
	d := newDepartFixture(t, api.WithMailer(&fakeMailer{}, testAppBaseURL), api.WithDailyCeiling(3))
	d.invite(t, d.bob, d.orgB, "one@example.com") // the fixture sent one for carol already
	d.invite(t, d.bob, d.orgB, "two@example.com")
	if _, err := d.f.pool.Exec(context.Background(), `UPDATE organizations.invitations
		SET delivery_attempt_times = delivery_attempt_times || (now() - interval '25 hours')`); err != nil {
		t.Fatal(err)
	}
	wantStatus(t, "delete", d.f.do(t, http.MethodPost, leavePath(d.orgB), d.bob.bearer, expect("delete_organization")), 204, "")
	if n := d.count(t, `SELECT count(*) FROM organizations.deleted_delivery_times`); n != 2 {
		t.Errorf("times kept = %d, want the 2 of the last 24 hours", n)
	}
	d.create(t, d.bob, "b0000000-0000-7000-8000-00000000506c", "Again", http.StatusCreated)
	wantStatus(t, "invite over the ceiling", d.f.do(t, http.MethodPost,
		"/v1/organizations/b0000000-0000-7000-8000-00000000506c/invitations", d.bob.bearer,
		map[string]string{"email": "three@example.com"}), http.StatusTooManyRequests, "")
}

func TestMyInvitations(t *testing.T) {
	d := newDepartFixture(t)
	fromB := d.invite(t, d.bob, d.orgB, d.carol.email)
	d.invite(t, d.alice, d.orgA, d.carol.email)
	d.invite(t, d.bob, d.orgB, d.unverified.email)

	// Signing in never moves a person who has a membership.
	rec := d.f.do(t, http.MethodGet, "/v1/organizations/me", d.carol.bearer, nil)
	if !strings.Contains(rec.Body.String(), d.orgA) {
		t.Errorf("GET /me = %s", rec.Body.String())
	}
	if got := d.myInvitations(t, d.carol); !slices.Equal(got, []string{fromB}) {
		t.Errorf("invitations = %v, want only B's", got)
	}
	if got := d.myInvitations(t, d.unverified); len(got) != 0 {
		t.Errorf("unverified address sees %v", got)
	}
	wantStatus(t, "another address", d.f.do(t, http.MethodPost, acceptPath(fromB), d.dave.bearer, joining), 404, "")
	wantStatus(t, "unverified", d.f.do(t, http.MethodPost, acceptPath(fromB), d.unverified.bearer, joining), 404, "")
	wantStatus(t, "bad id", d.f.do(t, http.MethodPost, acceptPath("x"), d.carol.bearer, joining), 404, "")

	// Removed from B: an older invitation of B's is gone for them.
	wantStatus(t, "switch", d.f.do(t, http.MethodPost, acceptPath(fromB), d.carol.bearer, switching(d.orgA, "leave")), 200, "")
	stale := d.invite(t, d.bob, d.orgB, d.carol.email)
	wantStatus(t, "leave B", d.f.do(t, http.MethodPost, leavePath(d.orgB), d.carol.bearer, expect("leave")), 204, "")
	if got := d.myInvitations(t, d.carol); slices.Contains(got, stale) {
		t.Errorf("a withdrawn invitation is listed: %v", got)
	}
}

func TestSwitch_LeavesAndJoinsInOne(t *testing.T) {
	d := newDepartFixture(t)
	fromB := d.invite(t, d.bob, d.orgB, d.carol.email)
	before := d.state(t, d.orgA) + d.state(t, d.orgB)
	for _, tc := range []struct {
		name   string
		body   any
		status int
		code   string
	}{
		{"as if without organization", joining, 409, "resource.conflict"},
		{"naming another", switching(d.orgB, "leave"), 409, "resource.conflict"},
		{"expecting a deletion", switching(d.orgA, "delete_organization"), 409, "organization.outcome_changed"},
		{"an outcome without an organization", map[string]any{"leaving_organization_id": nil, "expected_outcome": "leave"}, 422, ""},
		{"an organization without an outcome", map[string]any{"leaving_organization_id": d.orgA, "expected_outcome": nil}, 422, ""},
		{"not an id", switching("A", "leave"), 422, ""},
	} {
		wantStatus(t, tc.name, d.f.do(t, http.MethodPost, acceptPath(fromB), d.carol.bearer, tc.body), tc.status, tc.code)
	}
	if after := d.state(t, d.orgA) + d.state(t, d.orgB); after != before {
		t.Errorf("a refusal changed something")
	}

	rec := d.f.do(t, http.MethodPost, acceptPath(fromB), d.carol.bearer, switching(d.orgA, "leave"))
	wantStatus(t, "switch", rec, 200, "")
	if d.membershipStatus(t, d.orgA, d.carol) != "removed" || d.membershipStatus(t, d.orgB, d.carol) != "active" {
		t.Errorf("memberships: A %q B %q", d.membershipStatus(t, d.orgA, d.carol), d.membershipStatus(t, d.orgB, d.carol))
	}
	left := membershipAuditRowsFor(t, d.f, d.orgA, d.carol.id)
	assertFieldChange(t, left[len(left)-1], "status", "active", "removed")
	if joined := membershipAuditRowsFor(t, d.f, d.orgB, d.carol.id); len(joined) != 1 || joined[0].ActorUserID != d.carol.id {
		t.Errorf("join history = %+v", joined)
	}
	wantStatus(t, "accept again", d.f.do(t, http.MethodPost, acceptPath(fromB), d.carol.bearer, switching(d.orgB, "leave")), 404, "")
}

func TestSwitch_ByTheLastMemberDeletes_AndTheOnlyAdminIsRefused(t *testing.T) {
	d := newDepartFixture(t)
	forAlice := d.invite(t, d.bob, d.orgB, d.alice.email)
	wantStatus(t, "only admin with members", d.f.do(t, http.MethodPost, acceptPath(forAlice), d.alice.bearer,
		switching(d.orgA, "leave")), 409, "organization.last_admin")

	d.create(t, d.erin, "b0000000-0000-7000-8000-00000000506e", "Org E", http.StatusCreated)
	forErin := d.invite(t, d.bob, d.orgB, d.erin.email)
	const orgE = "b0000000-0000-7000-8000-00000000506e"
	wantStatus(t, "without the warning", d.f.do(t, http.MethodPost, acceptPath(forErin), d.erin.bearer,
		switching(orgE, "leave")), 409, "organization.outcome_changed")
	wantStatus(t, "switch", d.f.do(t, http.MethodPost, acceptPath(forErin), d.erin.bearer,
		switching(orgE, "delete_organization")), 200, "")
	if d.count(t, `SELECT count(*) FROM organizations.organizations WHERE id = $1`, orgE) != 0 ||
		d.count(t, `SELECT count(*) FROM organizations.pending_purges WHERE organization_id = $1`, orgE) != 1 ||
		d.membershipStatus(t, d.orgB, d.erin) != "active" {
		t.Error("erin's organization was not deleted and ordered, or erin did not join B")
	}
}

// A failure after the first write undoes all of them.
func TestLeave_HalfWayFailureChangesNothing(t *testing.T) {
	d := newDepartFixture(t)
	fromB := d.invite(t, d.bob, d.orgB, d.carol.email)
	fromA := d.invite(t, d.alice, d.orgA, d.bob.email)
	if _, err := d.f.pool.Exec(context.Background(), `
		CREATE FUNCTION organizations.refuse() RETURNS trigger LANGUAGE plpgsql AS $$ BEGIN RAISE 'refused'; END $$;
		CREATE TRIGGER refuse BEFORE INSERT ON organizations.memberships FOR EACH ROW EXECUTE FUNCTION organizations.refuse();
		CREATE TRIGGER refuse BEFORE INSERT ON organizations.pending_purges FOR EACH ROW EXECUTE FUNCTION organizations.refuse()`); err != nil {
		t.Fatal(err)
	}
	before := d.state(t, d.orgA) + d.state(t, d.orgB)
	wantStatus(t, "switch, the join fails", d.f.do(t, http.MethodPost, acceptPath(fromB), d.carol.bearer,
		switching(d.orgA, "leave")), 500, "")
	wantStatus(t, "delete, the order fails", d.f.do(t, http.MethodPost, leavePath(d.orgB), d.bob.bearer,
		expect("delete_organization")), 500, "")
	wantStatus(t, "switch by deletion fails too", d.f.do(t, http.MethodPost, acceptPath(fromA), d.bob.bearer,
		switching(d.orgB, "delete_organization")), 500, "")
	if after := d.state(t, d.orgA) + d.state(t, d.orgB); after != before {
		t.Errorf("a failed request changed something:\n%s\n%s", before, after)
	}
}

// serve is orgFixture.do off the test goroutine.
func (d *departFixture) serve(method, path string, p person, body any) <-chan *httptest.ResponseRecorder {
	done := make(chan *httptest.ResponseRecorder, 1)
	var b []byte
	if body != nil {
		b, _ = json.Marshal(body)
	}
	go func() {
		rec := httptest.NewRecorder()
		req := httptest.NewRequest(method, path, strings.NewReader(string(b)))
		req.Header.Set("Authorization", p.bearer)
		d.f.srv.Router().ServeHTTP(rec, req)
		done <- rec
	}()
	return done
}

func (d *departFixture) lock(t *testing.T, orgID string) pgx.Tx {
	t.Helper()
	return (&reinviteFixture{f: d.f, orgID: orgID}).lockOrganization(t)
}

func (d *departFixture) waitBlocked(t *testing.T, n int) {
	t.Helper()
	(&reinviteFixture{f: d.f}).waitForBlockedRequests(t, n)
}

// race holds orgID's lock, queues first then second on it, and lets them go: the
// lock is granted in the order asked.
func (d *departFixture) race(t *testing.T, orgID string,
	first, second func() <-chan *httptest.ResponseRecorder,
) (*httptest.ResponseRecorder, *httptest.ResponseRecorder) {
	t.Helper()
	tx := d.lock(t, orgID)
	a := first()
	d.waitBlocked(t, 1)
	b := second()
	d.waitBlocked(t, 2)
	if err := tx.Commit(context.Background()); err != nil {
		t.Fatal(err)
	}
	return <-a, <-b
}

func TestLeave_AcceptRacingTheDeletion(t *testing.T) {
	setup := func(t *testing.T) (*departFixture, func() <-chan *httptest.ResponseRecorder, func() <-chan *httptest.ResponseRecorder) {
		d := newDepartFixture(t)
		id := d.invite(t, d.bob, d.orgB, d.dave.email)
		accept := func() <-chan *httptest.ResponseRecorder {
			return d.serve(http.MethodPost, acceptPath(id), d.dave, joining)
		}
		del := func() <-chan *httptest.ResponseRecorder {
			return d.serve(http.MethodPost, leavePath(d.orgB), d.bob, expect("delete_organization"))
		}
		return d, accept, del
	}
	t.Run("deletion first", func(t *testing.T) {
		d, accept, del := setup(t)
		deleted, accepted := d.race(t, d.orgB, del, accept)
		wantStatus(t, "delete", deleted, 204, "")
		wantStatus(t, "accept", accepted, 404, "")
		if d.membershipStatus(t, d.orgB, d.dave) != "" {
			t.Error("joined a deleted organization")
		}
	})
	t.Run("accept first", func(t *testing.T) {
		d, accept, del := setup(t)
		accepted, deleted := d.race(t, d.orgB, accept, del)
		wantStatus(t, "accept", accepted, 200, "")
		// bob is now the only admin of two members.
		wantStatus(t, "delete", deleted, 409, "organization.last_admin")
		if d.membershipStatus(t, d.orgB, d.dave) != "active" {
			t.Error("dave did not join")
		}
	})
}

func TestLeave_SignInRacingTheDeletion(t *testing.T) {
	d := newDepartFixture(t)
	d.invite(t, d.bob, d.orgB, d.dave.email)
	deleted, signedIn := d.race(t, d.orgB,
		func() <-chan *httptest.ResponseRecorder {
			return d.serve(http.MethodPost, leavePath(d.orgB), d.bob, expect("delete_organization"))
		},
		func() <-chan *httptest.ResponseRecorder {
			return d.serve(http.MethodGet, "/v1/organizations/me", d.dave, nil)
		})
	wantStatus(t, "delete", deleted, 204, "")
	wantStatus(t, "sign-in", signedIn, 404, "")
}

func TestLeave_TwoAdminsAtOnce(t *testing.T) {
	d := newDepartFixture(t)
	wantStatus(t, "promote", d.f.do(t, http.MethodPatch, "/v1/organizations/"+d.orgA+"/members/"+d.carol.id,
		d.alice.bearer, map[string]string{"role": "admin"}), 200, "")
	leave := func(p person) func() <-chan *httptest.ResponseRecorder {
		return func() <-chan *httptest.ResponseRecorder {
			return d.serve(http.MethodPost, leavePath(d.orgA), p, expect("leave"))
		}
	}
	first, second := d.race(t, d.orgA, leave(d.alice), leave(d.carol))
	wantStatus(t, "first", first, 204, "")
	wantStatus(t, "second, now the last member", second, 409, "organization.outcome_changed")
	if d.membershipStatus(t, d.orgA, d.carol) != "active" {
		t.Error("the second admin left too")
	}
}

func TestLeave_MemberAddedAfterTheCheck(t *testing.T) {
	d := newDepartFixture(t)
	id := d.invite(t, d.bob, d.orgB, d.dave.email)
	rec := d.f.do(t, http.MethodGet, checkPath(d.orgB), d.bob.bearer, nil)
	if !strings.Contains(rec.Body.String(), "delete_organization") {
		t.Fatalf("check = %s", rec.Body.String())
	}
	wantStatus(t, "accept", d.f.do(t, http.MethodPost, acceptPath(id), d.dave.bearer, joining), 200, "")
	wantStatus(t, "delete", d.f.do(t, http.MethodPost, leavePath(d.orgB), d.bob.bearer, expect("delete_organization")),
		409, "organization.last_admin")
	wantStatus(t, "promote", d.f.do(t, http.MethodPatch, "/v1/organizations/"+d.orgB+"/members/"+d.dave.id,
		d.bob.bearer, map[string]string{"role": "admin"}), 200, "")
	wantStatus(t, "delete again", d.f.do(t, http.MethodPost, leavePath(d.orgB), d.bob.bearer, expect("delete_organization")),
		409, "organization.outcome_changed")
}

// Both lock the same two organizations in the same order, so neither deadlocks.
func TestSwitch_TwoOppositeAtOnce(t *testing.T) {
	d := newDepartFixture(t)
	for _, step := range []struct {
		admin    person
		org, who string
	}{{d.alice, d.orgA, d.carol.id}} {
		wantStatus(t, "promote", d.f.do(t, http.MethodPatch, "/v1/organizations/"+step.org+"/members/"+step.who,
			step.admin.bearer, map[string]string{"role": "admin"}), 200, "")
	}
	addAcceptedMember(t, d.f, d.bob.bearer, d.erin.bearer, d.orgB, d.erin.email, "admin")
	toB := d.invite(t, d.bob, d.orgB, d.alice.email)
	toA := d.invite(t, d.alice, d.orgA, d.bob.email)
	accept := func(p person, id, from string) func() <-chan *httptest.ResponseRecorder {
		return func() <-chan *httptest.ResponseRecorder {
			return d.serve(http.MethodPost, acceptPath(id), p, switching(from, "leave"))
		}
	}
	// orgA sorts first, so both wait on it.
	first, second := d.race(t, d.orgA, accept(d.alice, toB, d.orgA), accept(d.bob, toA, d.orgB))
	wantStatus(t, "A to B", first, 200, "")
	wantStatus(t, "B to A", second, 200, "")
}

// Whoever is waiting for the lock of an organization that is deleted gets a 404.
func TestLeave_RequestsWaitingOnADeletedOrganization_Get404(t *testing.T) {
	for _, tc := range []struct {
		name, method, path string
		body               any
	}{
		{"invite", http.MethodPost, "/invitations", map[string]string{"email": "late@example.com"}},
		{"resend", http.MethodPost, "/invitations/{inv}/resend", nil},
		{"revoke", http.MethodDelete, "/invitations/{inv}", nil},
		{"remove", http.MethodDelete, "/members/{carol}", nil},
		{"role", http.MethodPatch, "/members/{carol}", map[string]string{"role": "admin"}},
		{"update", http.MethodPatch, "", map[string]string{"name": "Late"}},
		{"leave", http.MethodPost, "/leave", expect("leave")},
	} {
		t.Run(tc.name, func(t *testing.T) {
			d := newDepartFixture(t)
			inv := d.invite(t, d.alice, d.orgA, d.dave.email)
			path := strings.NewReplacer("{inv}", inv, "{carol}", d.carol.id).Replace("/v1/organizations/" + d.orgA + tc.path)
			ctx := context.Background()
			tx := d.lock(t, d.orgA)
			done := d.serve(tc.method, path, d.alice, tc.body)
			d.waitBlocked(t, 1)
			for _, table := range []string{"invitations", "memberships"} {
				if _, err := tx.Exec(ctx, `DELETE FROM organizations.`+table+` WHERE organization_id = $1`, d.orgA); err != nil {
					t.Fatal(err)
				}
			}
			if _, err := tx.Exec(ctx, `DELETE FROM organizations.organizations WHERE id = $1`, d.orgA); err != nil {
				t.Fatal(err)
			}
			if err := tx.Commit(ctx); err != nil {
				t.Fatal(err)
			}
			select {
			case rec := <-done:
				wantStatus(t, tc.name, rec, 404, "")
			case <-time.After(20 * time.Second):
				t.Fatal("no answer")
			}
		})
	}
}

func TestPurgeStatus_IsPublicAndSaysOnlyWhetherOneIsLate(t *testing.T) {
	d := newDepartFixture(t)
	status := func(want string) {
		t.Helper()
		rec := d.f.do(t, http.MethodGet, "/v1/organizations/purge-status", "", nil)
		if rec.Code != 200 || strings.TrimSpace(rec.Body.String()) != want {
			t.Errorf("purge status = %d %s, want %s", rec.Code, rec.Body.String(), want)
		}
	}
	status(`{"overdue":false}`)
	if _, err := d.f.pool.Exec(context.Background(), `INSERT INTO organizations.pending_purges (organization_id, deleted_by, deleted_at)
		VALUES ($1, gen_random_uuid(), now() - interval '35 hours')`,
		uuid.New()); err != nil {
		t.Fatal(err)
	}
	status(`{"overdue":false}`)
	if _, err := d.f.pool.Exec(context.Background(), `UPDATE organizations.pending_purges SET deleted_at = now() - interval '37 hours'`); err != nil {
		t.Fatal(err)
	}
	status(`{"overdue":true}`)

	// Or a nightly job that stopped, with nothing waiting.
	for _, job := range []string{"organization-purge", "powersync-compact"} {
		if _, err := d.f.pool.Exec(context.Background(), `DELETE FROM organizations.pending_purges`); err != nil {
			t.Fatal(err)
		}
		status(`{"overdue":false}`)
		if _, err := d.f.pool.Exec(context.Background(),
			`UPDATE organizations.nightly_runs SET finished_at = now() - interval '37 hours' WHERE job = $1`, job); err != nil {
			t.Fatal(err)
		}
		status(`{"overdue":true}`)
		if _, err := d.f.pool.Exec(context.Background(), `UPDATE organizations.nightly_runs SET finished_at = now()`); err != nil {
			t.Fatal(err)
		}
	}
}

func TestDeparture_ResponsesConformToOpenAPIContract(t *testing.T) {
	doc, err := contracttest.Load("../../contracts/openapi/organizations.openapi.yaml")
	if err != nil {
		t.Fatalf("load contract: %v", err)
	}
	d := newDepartFixture(t)
	id := d.invite(t, d.bob, d.orgB, d.carol.email)
	check := func(method, path string, p person, body any, status int) {
		t.Helper()
		rec := d.f.do(t, method, path, p.bearer, body)
		if rec.Code != status {
			t.Fatalf("%s %s = %d, want %d, body = %s", method, path, rec.Code, status, rec.Body.String())
		}
		if rec.Body.Len() > 0 {
			doc.ValidateResponseBody(t, method, path, status, rec.Body.Bytes())
		}
	}
	check(http.MethodGet, "/v1/organizations/me/invitations", d.carol, nil, 200)
	check(http.MethodGet, checkPath(d.orgA), d.carol, nil, 200)
	check(http.MethodPost, leavePath(d.orgA), d.alice, expect("leave"), 409)
	check(http.MethodPost, acceptPath(id), d.carol, switching(d.orgA, "leave"), 200)
	check(http.MethodPost, leavePath(d.orgA), d.alice, expect("delete_organization"), 204)
	check(http.MethodGet, "/v1/organizations/purge-status", d.alice, nil, 200)
}
