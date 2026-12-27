package authn_test

import (
	"context"
	"crypto/rand"
	"crypto/rsa"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"sync"
	"testing"
	"time"

	jose "github.com/go-jose/go-jose/v4"
	"github.com/go-jose/go-jose/v4/jwt"

	"github.com/TiagoJVO/beekeepingit/services/servicetemplate/authn"
)

const testAudience = "beekeepingit-example"

// testIDP is a minimal stand-in for an OIDC provider's discovery + JWKS
// endpoints, serving a JWKS that tests can mutate at runtime to exercise
// key-rotation ("unknown kid") handling — no real IdP container needed.
type testIDP struct {
	mu   sync.Mutex
	keys []jose.JSONWebKey
	// algs, when non-empty, is advertised in the discovery document's
	// id_token_signing_alg_values_supported — set before the middleware's
	// startup discovery fetch (i.e. before newMiddleware/newTestIDP's caller
	// hands the issuer URL to authn.NewMiddleware) to simulate a
	// misconfigured or compromised issuer narrowing/widening the accepted
	// signing algorithm set.
	algs []string
	srv  *httptest.Server
}

func newTestIDP(t *testing.T) *testIDP {
	idp := &testIDP{}
	mux := http.NewServeMux()
	mux.HandleFunc("/.well-known/openid-configuration", func(w http.ResponseWriter, _ *http.Request) {
		doc := map[string]any{
			"issuer":   idp.srv.URL,
			"jwks_uri": idp.srv.URL + "/jwks",
		}
		if len(idp.algs) > 0 {
			doc["id_token_signing_alg_values_supported"] = idp.algs
		}
		_ = json.NewEncoder(w).Encode(doc)
	})
	mux.HandleFunc("/jwks", func(w http.ResponseWriter, _ *http.Request) {
		idp.mu.Lock()
		defer idp.mu.Unlock()
		_ = json.NewEncoder(w).Encode(jose.JSONWebKeySet{Keys: append([]jose.JSONWebKey{}, idp.keys...)})
	})
	idp.srv = httptest.NewServer(mux)
	t.Cleanup(idp.srv.Close)
	return idp
}

func (idp *testIDP) addKey(pub jose.JSONWebKey) {
	idp.mu.Lock()
	defer idp.mu.Unlock()
	idp.keys = append(idp.keys, pub)
}

func generateKey(t *testing.T, kid string) (*rsa.PrivateKey, jose.JSONWebKey) {
	t.Helper()
	priv, err := rsa.GenerateKey(rand.Reader, 2048)
	if err != nil {
		t.Fatalf("generate RSA key: %v", err)
	}
	pub := jose.JSONWebKey{Key: &priv.PublicKey, KeyID: kid, Algorithm: "RS256", Use: "sig"}
	return priv, pub
}

func mintToken(t *testing.T, priv *rsa.PrivateKey, kid, issuer string, expiry time.Time, extra map[string]any) string {
	t.Helper()
	return mintTokenWithAlg(t, jose.RS256, priv, kid, issuer, expiry, extra)
}

func mintTokenWithAlg(t *testing.T, alg jose.SignatureAlgorithm, priv *rsa.PrivateKey, kid, issuer string, expiry time.Time, extra map[string]any) string {
	t.Helper()
	signer, err := jose.NewSigner(
		jose.SigningKey{Algorithm: alg, Key: priv},
		(&jose.SignerOptions{}).WithType("JWT").WithHeader("kid", kid),
	)
	if err != nil {
		t.Fatalf("new signer: %v", err)
	}

	claims := jwt.Claims{
		Issuer:   issuer,
		Subject:  "user-123",
		Audience: jwt.Audience{testAudience},
		Expiry:   jwt.NewNumericDate(expiry),
		IssuedAt: jwt.NewNumericDate(time.Now()),
	}
	raw, err := jwt.Signed(signer).Claims(claims).Claims(extra).Serialize()
	if err != nil {
		t.Fatalf("serialize token: %v", err)
	}
	return raw
}

func newMiddleware(t *testing.T, issuer string) func(http.Handler) http.Handler {
	t.Helper()
	mw, err := authn.NewMiddleware(context.Background(), authn.Config{IssuerURL: issuer, Audience: testAudience})
	if err != nil {
		t.Fatalf("NewMiddleware: %v", err)
	}
	return mw
}

func protectedHandler(captured *authn.Claims) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if c, ok := authn.FromContext(r.Context()); ok {
			*captured = c
		}
		w.WriteHeader(http.StatusOK)
	})
}

func doRequest(mw func(http.Handler) http.Handler, next http.Handler, authHeader string) *httptest.ResponseRecorder {
	rec := httptest.NewRecorder()
	req := httptest.NewRequest(http.MethodGet, "/v1/example-items", nil)
	if authHeader != "" {
		req.Header.Set("Authorization", authHeader)
	}
	mw(next).ServeHTTP(rec, req)
	return rec
}

func TestMiddleware_ValidToken_PopulatesClaims(t *testing.T) {
	idp := newTestIDP(t)
	priv, pub := generateKey(t, "key-1")
	idp.addKey(pub)
	mw := newMiddleware(t, idp.srv.URL)

	token := mintToken(t, priv, "key-1", idp.srv.URL, time.Now().Add(time.Hour), map[string]any{
		"email": "beekeeper@example.com", "email_verified": true, "name": "Ana Silva",
	})

	var claims authn.Claims
	rec := doRequest(mw, protectedHandler(&claims), "Bearer "+token)

	if rec.Code != http.StatusOK {
		t.Fatalf("status = %d, want %d, body = %s", rec.Code, http.StatusOK, rec.Body.String())
	}
	if claims.Sub != "user-123" {
		t.Errorf("Sub = %q, want %q", claims.Sub, "user-123")
	}
	if claims.Email != "beekeeper@example.com" || !claims.EmailVerified {
		t.Errorf("Email/EmailVerified = %q/%v, want beekeeper@example.com/true", claims.Email, claims.EmailVerified)
	}
	if claims.Name != "Ana Silva" {
		t.Errorf("Name = %q, want %q", claims.Name, "Ana Silva")
	}
}

// TestMiddleware_NameClaim_FailsSoft is the mirror image of the
// email_verified test below, and the difference is the point. `name` is
// DISPLAY data: the identity provider lets a user edit it freely, no claim
// vouches for it, and nothing authorizes on it — so a malformed one must fail
// SOFT (empty string, harmless) where email_verified fails CLOSED.
//
// The load-bearing assertion is the status code, not the field. A stricter
// middleware that REJECTED a wrong-typed `name` would lock every user of a
// mis-mapped IdP scope out of the product entirely, to protect a value used
// only to prefill a text box (#365 follow-up, FR-ONB-1).
func TestMiddleware_NameClaim_FailsSoft(t *testing.T) {
	cases := []struct {
		name  string
		extra map[string]any
	}{
		{name: "claim missing", extra: map[string]any{"email": "beekeeper@example.com"}},
		{name: "numeric", extra: map[string]any{"name": 42}},
		{name: "null", extra: map[string]any{"name": nil}},
		{name: "array", extra: map[string]any{"name": []any{"Ana"}}},
		{name: "object", extra: map[string]any{"name": map[string]any{"given": "Ana"}}},
		{name: "empty string", extra: map[string]any{"name": ""}},
	}

	idp := newTestIDP(t)
	priv, pub := generateKey(t, "key-1")
	idp.addKey(pub)
	mw := newMiddleware(t, idp.srv.URL)

	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			token := mintToken(t, priv, "key-1", idp.srv.URL, time.Now().Add(time.Hour), tc.extra)

			var claims authn.Claims
			rec := doRequest(mw, protectedHandler(&claims), "Bearer "+token)

			if rec.Code != http.StatusOK {
				t.Fatalf("status = %d, want %d (an odd name shape must never reject the token), body = %s",
					rec.Code, http.StatusOK, rec.Body.String())
			}
			if claims.Name != "" {
				t.Errorf("Name = %q, want empty (fail soft) for %s", claims.Name, tc.name)
			}
		})
	}
}

// TestMiddleware_EmailVerifiedClaim_FailsClosed pins the #361 contract on the
// consumer side: EmailVerified must be false unless the token carries a
// literal boolean true `email_verified` claim. The invitation accept-on-login
// gate (organizations, #170) trusts this field, so a token with the claim
// missing, or present as a non-boolean ("true", 1, null — shapes a
// misconfigured IdP mapping could emit), must parse as UNVERIFIED rather than
// accidentally truthy.
func TestMiddleware_EmailVerifiedClaim_FailsClosed(t *testing.T) {
	cases := []struct {
		name  string
		extra map[string]any
	}{
		{name: "claim missing", extra: map[string]any{"email": "beekeeper@example.com"}},
		{name: "string true", extra: map[string]any{"email": "beekeeper@example.com", "email_verified": "true"}},
		{name: "numeric 1", extra: map[string]any{"email": "beekeeper@example.com", "email_verified": 1}},
		{name: "null", extra: map[string]any{"email": "beekeeper@example.com", "email_verified": nil}},
		{name: "boolean false", extra: map[string]any{"email": "beekeeper@example.com", "email_verified": false}},
	}

	idp := newTestIDP(t)
	priv, pub := generateKey(t, "key-1")
	idp.addKey(pub)
	mw := newMiddleware(t, idp.srv.URL)

	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			token := mintToken(t, priv, "key-1", idp.srv.URL, time.Now().Add(time.Hour), tc.extra)

			var claims authn.Claims
			rec := doRequest(mw, protectedHandler(&claims), "Bearer "+token)

			if rec.Code != http.StatusOK {
				t.Fatalf("status = %d, want %d (an odd email_verified shape must not reject the token, only fail the flag closed), body = %s",
					rec.Code, http.StatusOK, rec.Body.String())
			}
			if claims.EmailVerified {
				t.Errorf("EmailVerified = true, want false (fail closed) for %s", tc.name)
			}
			if claims.Email != "beekeeper@example.com" {
				t.Errorf("Email = %q, want beekeeper@example.com (email itself still parses)", claims.Email)
			}
		})
	}
}

func TestMiddleware_ExpiredToken_Rejected(t *testing.T) {
	idp := newTestIDP(t)
	priv, pub := generateKey(t, "key-1")
	idp.addKey(pub)
	mw := newMiddleware(t, idp.srv.URL)

	token := mintToken(t, priv, "key-1", idp.srv.URL, time.Now().Add(-time.Hour), nil)

	rec := doRequest(mw, protectedHandler(new(authn.Claims)), "Bearer "+token)
	if rec.Code != http.StatusUnauthorized {
		t.Errorf("status = %d, want %d", rec.Code, http.StatusUnauthorized)
	}
	if ct := rec.Header().Get("Content-Type"); ct != "application/problem+json" {
		t.Errorf("Content-Type = %q, want application/problem+json", ct)
	}
}

func TestMiddleware_WrongAudience_Rejected(t *testing.T) {
	idp := newTestIDP(t)
	priv, pub := generateKey(t, "key-1")
	idp.addKey(pub)
	mw, err := authn.NewMiddleware(context.Background(), authn.Config{IssuerURL: idp.srv.URL, Audience: "some-other-client"})
	if err != nil {
		t.Fatalf("NewMiddleware: %v", err)
	}

	token := mintToken(t, priv, "key-1", idp.srv.URL, time.Now().Add(time.Hour), nil)

	rec := doRequest(mw, protectedHandler(new(authn.Claims)), "Bearer "+token)
	if rec.Code != http.StatusUnauthorized {
		t.Errorf("status = %d, want %d", rec.Code, http.StatusUnauthorized)
	}
}

func TestMiddleware_MissingHeader_Rejected(t *testing.T) {
	idp := newTestIDP(t)
	mw := newMiddleware(t, idp.srv.URL)

	rec := doRequest(mw, protectedHandler(new(authn.Claims)), "")
	if rec.Code != http.StatusUnauthorized {
		t.Errorf("status = %d, want %d", rec.Code, http.StatusUnauthorized)
	}
}

// TestMiddleware_PinsRS256_IgnoringDiscoveryAlgorithms is a regression test:
// NewMiddleware must only ever accept RS256-signed tokens, independent of
// whatever algorithm(s) the issuer's discovery document happens to
// advertise. Without pinning SupportedSigningAlgs explicitly,
// coreos/go-oidc defaults to *whatever the discovery document claims to
// support* (falling back to RS256 only when discovery declares nothing) —
// so a misconfigured or compromised discovery document silently controls
// the accepted signing algorithm. Here the (attacker-controlled-in-spirit)
// discovery document advertises only ES256, and a normally RS256-signed,
// otherwise fully valid token must still verify.
func TestMiddleware_PinsRS256_IgnoringDiscoveryAlgorithms(t *testing.T) {
	idp := newTestIDP(t)
	priv, pub := generateKey(t, "key-1")
	idp.addKey(pub)
	idp.algs = []string{"ES256"} // narrows discovery away from RS256
	mw := newMiddleware(t, idp.srv.URL)

	token := mintToken(t, priv, "key-1", idp.srv.URL, time.Now().Add(time.Hour), nil)

	rec := doRequest(mw, protectedHandler(new(authn.Claims)), "Bearer "+token)
	if rec.Code != http.StatusOK {
		t.Fatalf("status = %d, want %d (RS256 token must verify regardless of what discovery advertises), body = %s",
			rec.Code, http.StatusOK, rec.Body.String())
	}
}

// The genuine key and a valid token, only signed with another algorithm: it is
// rejected even when the discovery document advertises that algorithm.
func TestMiddleware_OtherAlgorithmThanRS256_Rejected(t *testing.T) {
	idp := newTestIDP(t)
	priv, pub := generateKey(t, "key-1")
	pub.Algorithm = "" // so the key itself does not rule the algorithm out
	idp.addKey(pub)
	idp.algs = []string{"RS256", "RS384"}
	mw := newMiddleware(t, idp.srv.URL)

	token := mintTokenWithAlg(t, jose.RS384, priv, "key-1", idp.srv.URL, time.Now().Add(time.Hour), nil)

	rec := doRequest(mw, protectedHandler(new(authn.Claims)), "Bearer "+token)
	if rec.Code != http.StatusUnauthorized {
		t.Errorf("status = %d, want %d", rec.Code, http.StatusUnauthorized)
	}
}

// TestMiddleware_PlatformOperatorClaim_PopulatesClaims pins the extraction
// side of the #465/#466 claim contract: a literal JSON boolean
// `platform_operator: true` on a genuinely signature-verified token
// populates Claims.PlatformOperator, exactly like email/email_verified.
func TestMiddleware_PlatformOperatorClaim_PopulatesClaims(t *testing.T) {
	idp := newTestIDP(t)
	priv, pub := generateKey(t, "key-1")
	idp.addKey(pub)
	mw := newMiddleware(t, idp.srv.URL)

	token := mintToken(t, priv, "key-1", idp.srv.URL, time.Now().Add(time.Hour), map[string]any{
		"platform_operator": true,
	})

	var claims authn.Claims
	rec := doRequest(mw, protectedHandler(&claims), "Bearer "+token)

	if rec.Code != http.StatusOK {
		t.Fatalf("status = %d, want %d, body = %s", rec.Code, http.StatusOK, rec.Body.String())
	}
	if !claims.PlatformOperator {
		t.Errorf("PlatformOperator = false, want true")
	}
}

// TestMiddleware_PlatformOperatorClaim_AbsentOrWrongShape_FailsClosed mirrors
// TestMiddleware_EmailVerifiedClaim_FailsClosed for platform_operator
// (oidc-integration.md §3.2: "Absent ⇒ treat as false" is the fail-closed
// outcome for a mapping error or a non-admin-client token; any shape other
// than a literal JSON boolean — the contract explicitly rules out a string
// or array — must also fail closed, not silently coerce to true).
func TestMiddleware_PlatformOperatorClaim_AbsentOrWrongShape_FailsClosed(t *testing.T) {
	cases := []struct {
		name  string
		extra map[string]any
	}{
		{name: "claim missing (ordinary pwa/non-operator token)", extra: nil},
		{name: "string true", extra: map[string]any{"platform_operator": "true"}},
		{name: "numeric 1", extra: map[string]any{"platform_operator": 1}},
		{name: "array", extra: map[string]any{"platform_operator": []string{"platform-operator"}}},
		{name: "null", extra: map[string]any{"platform_operator": nil}},
		{name: "boolean false", extra: map[string]any{"platform_operator": false}},
	}

	idp := newTestIDP(t)
	priv, pub := generateKey(t, "key-1")
	idp.addKey(pub)
	mw := newMiddleware(t, idp.srv.URL)

	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			token := mintToken(t, priv, "key-1", idp.srv.URL, time.Now().Add(time.Hour), tc.extra)

			var claims authn.Claims
			rec := doRequest(mw, protectedHandler(&claims), "Bearer "+token)

			if rec.Code != http.StatusOK {
				t.Fatalf("status = %d, want %d (an odd platform_operator shape must not reject the token, only fail the flag closed), body = %s",
					rec.Code, http.StatusOK, rec.Body.String())
			}
			if claims.PlatformOperator {
				t.Errorf("PlatformOperator = true, want false (fail closed) for %s", tc.name)
			}
		})
	}
}

// TestMiddleware_ForgedPlatformOperatorClaim_Rejected is the #466 AC4 proof
// that a forged claim is caught by JWT signature verification, not by any
// downstream authorization code: a token claiming platform_operator: true,
// "signed" with a key this IDP never published to its JWKS (an attacker who
// doesn't hold the real signing key), must be rejected outright at
// NewMiddleware — 401, and the claim is never even extracted, let alone
// trusted. Uses the SAME kid as the real key ("key-1") so the verifier looks
// the kid up, finds the genuine public key, and the signature check itself is
// what fails — not merely an "unknown kid" short-circuit.
func TestMiddleware_ForgedPlatformOperatorClaim_Rejected(t *testing.T) {
	idp := newTestIDP(t)
	_, genuinePub := generateKey(t, "key-1")
	idp.addKey(genuinePub) // only the genuine public key is ever published
	mw := newMiddleware(t, idp.srv.URL)

	// attackerPriv is never registered with the IDP -- simulates a caller who
	// does not hold the real signing key crafting a token that CLAIMS
	// platform_operator: true.
	attackerPriv, _ := generateKey(t, "key-1")
	forged := mintToken(t, attackerPriv, "key-1", idp.srv.URL, time.Now().Add(time.Hour), map[string]any{
		"platform_operator": true,
	})

	var claims authn.Claims
	rec := doRequest(mw, protectedHandler(&claims), "Bearer "+forged)

	if rec.Code != http.StatusUnauthorized {
		t.Fatalf("status = %d, want %d (a token signed by a key not in the IDP's JWKS must be rejected)", rec.Code, http.StatusUnauthorized)
	}
	if claims.PlatformOperator {
		t.Errorf("PlatformOperator = true on a REJECTED token -- the forged claim must never reach an authorization decision")
	}
	if claims.Sub != "" {
		t.Errorf("Sub = %q, want empty -- no Claims should be populated/forwarded for a rejected token", claims.Sub)
	}
}

func TestMiddleware_MalformedScheme_Rejected(t *testing.T) {
	idp := newTestIDP(t)
	mw := newMiddleware(t, idp.srv.URL)

	rec := doRequest(mw, protectedHandler(new(authn.Claims)), "Token abc.def.ghi")
	if rec.Code != http.StatusUnauthorized {
		t.Errorf("status = %d, want %d", rec.Code, http.StatusUnauthorized)
	}
}

// TestMiddleware_UnknownKID_TriggersJWKSRefetch proves key rotation works:
// a token signed with a key the JWKS didn't have at startup still verifies,
// because go-oidc's RemoteKeySet refetches the JWKS on an unrecognized kid.
func TestMiddleware_UnknownKID_TriggersJWKSRefetch(t *testing.T) {
	idp := newTestIDP(t)
	_, pubA := generateKey(t, "key-a")
	idp.addKey(pubA)
	mw := newMiddleware(t, idp.srv.URL) // caches a JWKS containing only key-a

	// Simulate rotation: the IdP now also serves key-b, signed *after* the
	// middleware's initial JWKS fetch.
	privB, pubB := generateKey(t, "key-b")
	idp.addKey(pubB)

	token := mintToken(t, privB, "key-b", idp.srv.URL, time.Now().Add(time.Hour), nil)

	var claims authn.Claims
	rec := doRequest(mw, protectedHandler(&claims), "Bearer "+token)

	if rec.Code != http.StatusOK {
		t.Fatalf("status = %d, want %d (JWKS refetch on unknown kid should have succeeded), body = %s",
			rec.Code, http.StatusOK, rec.Body.String())
	}
	if claims.Sub != "user-123" {
		t.Errorf("Sub = %q, want %q", claims.Sub, "user-123")
	}
}
