package api

import (
	"context"
	"errors"
	"net/http"
	"net/http/httptest"
	"testing"
)

// The removal treats "no address" and "no answer" differently (#970).
func TestHTTPUserResolver_ResolveEmailByID(t *testing.T) {
	for _, tc := range []struct {
		name        string
		status      int
		body        string
		want        string
		wantUnknown bool
		wantErr     bool
	}{
		{name: "address", status: http.StatusOK, body: `{"email":"a@example.com"}`, want: "a@example.com"},
		{name: "empty", status: http.StatusOK, body: `{"email":""}`},
		{name: "unknown user", status: http.StatusNotFound, body: `{"code":"resource.not_found"}`, wantUnknown: true, wantErr: true},
		{name: "identity without the route", status: http.StatusNotFound, body: "404 page not found\n", wantErr: true},
		{name: "server error", status: http.StatusInternalServerError, wantErr: true},
		{name: "not JSON", status: http.StatusOK, body: "<html>", wantErr: true},
		{name: "no email field", status: http.StatusOK, body: `{}`, wantErr: true},
		{name: "null", status: http.StatusOK, body: "null", wantErr: true},
	} {
		t.Run(tc.name, func(t *testing.T) {
			srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
				if r.URL.Path != "/internal/users/by-id/u1/email" || r.Header.Get("Authorization") != "Bearer t" {
					t.Errorf("request = %s with authorization %q", r.URL.Path, r.Header.Get("Authorization"))
				}
				w.WriteHeader(tc.status)
				_, _ = w.Write([]byte(tc.body))
			}))
			defer srv.Close()

			got, err := NewHTTPUserResolver(srv.URL, nil).ResolveEmailByID(context.Background(), "Bearer t", "u1")
			if got != tc.want || (err != nil) != tc.wantErr || errors.Is(err, ErrUnknownUser) != tc.wantUnknown {
				t.Errorf("ResolveEmailByID = %q, %v", got, err)
			}
		})
	}
}

// Only identity's own 404 says the caller is unknown: the app now asks often enough to meet a
// rollout's 404 (#506).
func TestHTTPUserResolver_Resolve_NotFound(t *testing.T) {
	for _, tc := range []struct {
		name        string
		body        string
		wantUnknown bool
	}{
		{name: "unknown user", body: `{"code":"resource.not_found"}`, wantUnknown: true},
		{name: "identity without the route", body: "404 page not found\n"},
	} {
		t.Run(tc.name, func(t *testing.T) {
			srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
				w.WriteHeader(http.StatusNotFound)
				_, _ = w.Write([]byte(tc.body))
			}))
			defer srv.Close()

			_, err := NewHTTPUserResolver(srv.URL, nil).Resolve(context.Background(), "Bearer t", "s1")
			if err == nil || errors.Is(err, ErrUnknownUser) != tc.wantUnknown {
				t.Errorf("Resolve = %v", err)
			}
		})
	}
}
