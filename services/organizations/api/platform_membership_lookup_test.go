package api

import (
	"net/http/httptest"
	"net/url"
	"strings"
	"testing"
)

// The email limit counts characters, not bytes (NFR-I18N-1, #1030).
func TestParseLookupKey_EmailLimitCountsCharacters(t *testing.T) {
	const domain = "@example.com"
	for _, tc := range []struct {
		name   string
		length int
		want   bool
	}{
		{name: "exactly the limit", length: maxEmailLength, want: true},
		{name: "one over", length: maxEmailLength + 1, want: false},
	} {
		t.Run(tc.name, func(t *testing.T) {
			email := strings.Repeat("ã", tc.length-len(domain)) + domain
			req := httptest.NewRequest("GET", "/?"+url.Values{"email": {email}}.Encode(), nil)

			if _, ok := parseLookupKey(httptest.NewRecorder(), req); ok != tc.want {
				t.Errorf("accepted = %v, want %v", ok, tc.want)
			}
		})
	}
}
