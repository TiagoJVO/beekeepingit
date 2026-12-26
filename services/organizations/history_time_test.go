package main

import (
	"context"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"time"
)

// A write that waited for the organization lock is dated when it happened, not
// when its request started, so history never shows it before the change it
// waited for (FR-HIS-1). The app shows and orders history by recorded_at.
func TestHistory_IsDatedAfterTheLockWasTaken(t *testing.T) {
	org := func(cf *callerFixture) string { return "/v1/organizations/" + cf.orgID }
	cases := []struct {
		name, method, body string
		path               func(cf *callerFixture) string
		// invitee makes the request as a newly invited person instead of the admin.
		invitee bool
		rows    int
	}{
		{name: "invite", method: http.MethodPost, body: `{"email":"new@example.com"}`, rows: 1,
			path: func(cf *callerFixture) string { return org(cf) + "/invitations" }},
		{name: "revoke", method: http.MethodDelete, rows: 1,
			path: func(cf *callerFixture) string { return org(cf) + "/invitations/" + cf.pendingID }},
		{name: "change role", method: http.MethodPatch, body: `{"role":"admin"}`, rows: 1,
			path: func(cf *callerFixture) string { return org(cf) + "/members/" + cf.plainUserID }},
		{name: "remove", method: http.MethodDelete, rows: 1,
			path: func(cf *callerFixture) string { return org(cf) + "/members/" + cf.plainUserID }},
		{name: "update organization", method: http.MethodPatch, body: `{"name":"Renamed Co."}`, rows: 1, path: org},
		// The accepted invitation and the new membership.
		{name: "accept", method: http.MethodGet, invitee: true, rows: 2,
			path: func(*callerFixture) string { return "/v1/organizations/me" }},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			cf := newCallerFixture(t)
			ctx := context.Background()
			bearer := cf.callerBearer
			if tc.invitee {
				bearer = cf.inviteNewcomer(t)
			}
			path := tc.path(cf)

			var before []string
			if err := cf.f.pool.QueryRow(ctx,
				`SELECT coalesce(array_agg(id::text), '{}') FROM organizations.audit_log`).Scan(&before); err != nil {
				t.Fatalf("read audit ids: %v", err)
			}
			tx := cf.lockOrganization(t)
			done := make(chan int, 1)
			go func() {
				rec := httptest.NewRecorder()
				req := httptest.NewRequest(tc.method, path, strings.NewReader(tc.body))
				req.Header.Set("Authorization", bearer)
				req.Header.Set("If-Match", "*")
				cf.f.srv.Router().ServeHTTP(rec, req)
				done <- rec.Code
			}()
			cf.waitForBlockedRequest(t)

			// The request is waiting: anything it stamps from here on is later.
			appMark := time.Now().Truncate(time.Microsecond)
			var dbMark time.Time
			if err := cf.f.pool.QueryRow(ctx, `SELECT clock_timestamp()`).Scan(&dbMark); err != nil {
				t.Fatalf("read database time: %v", err)
			}
			if err := tx.Commit(ctx); err != nil {
				t.Fatalf("commit: %v", err)
			}
			if code := <-done; code >= http.StatusMultipleChoices {
				t.Fatalf("status = %d, want success", code)
			}

			var rows, early int
			if err := cf.f.pool.QueryRow(ctx,
				`SELECT count(*), count(*) FILTER (WHERE occurred_at < $2 OR recorded_at < $3)
				 FROM organizations.audit_log WHERE NOT (id::text = ANY($1))`,
				before, appMark, dbMark).Scan(&rows, &early); err != nil {
				t.Fatalf("read new audit rows: %v", err)
			}
			if rows != tc.rows || early != 0 {
				t.Errorf("new audit rows = %d (want %d), dated before the lock was free = %d", rows, tc.rows, early)
			}
		})
	}
}
