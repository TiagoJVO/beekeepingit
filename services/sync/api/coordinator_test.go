package api

import (
	"bytes"
	"context"
	"encoding/json"
	"io"
	"log/slog"
	"net/http"
	"net/http/httptest"
	"slices"
	"strings"
	"sync"
	"sync/atomic"
	"testing"

	"github.com/TiagoJVO/beekeepingit/services/servicetemplate/authn"
	"github.com/TiagoJVO/beekeepingit/services/servicetemplate/problem"
)

type stubApiaries struct {
	server         *httptest.Server
	validateStatus int
	applyStatus    int
	applyBody      string
	validateHits   int32
	applyHits      int32
	sawBearer      int32 // 1 if a bearer was forwarded on any call
}

func newStubApiaries(t *testing.T) *stubApiaries {
	s := &stubApiaries{validateStatus: http.StatusOK, applyStatus: http.StatusOK, applyBody: `{"results":[]}`}
	mux := http.NewServeMux()
	mux.HandleFunc("/internal/sync/validate", func(w http.ResponseWriter, r *http.Request) {
		atomic.AddInt32(&s.validateHits, 1)
		if r.Header.Get("Authorization") != "" {
			atomic.StoreInt32(&s.sawBearer, 1)
		}
		_, _ = io.Copy(io.Discard, r.Body)
		w.Header().Set("Content-Type", "application/problem+json")
		w.WriteHeader(s.validateStatus)
		if s.validateStatus == http.StatusUnprocessableEntity {
			_, _ = w.Write([]byte(`{"title":"Validation failed","status":422,"code":"validation.failed"}`))
		}
	})
	mux.HandleFunc("/internal/sync/apply", func(w http.ResponseWriter, r *http.Request) {
		atomic.AddInt32(&s.applyHits, 1)
		_, _ = io.Copy(io.Discard, r.Body)
		w.Header().Set("Content-Type", "application/json")
		w.WriteHeader(s.applyStatus)
		_, _ = w.Write([]byte(s.applyBody))
	})
	s.server = httptest.NewServer(mux)
	t.Cleanup(s.server.Close)
	return s
}

// captureDefaultLogger redirects slog's package-level default logger to a
// buffer for the duration of the test, restoring the previous default on
// cleanup. The coordinator logs upstream transport failures via
// slog.ErrorContext, which logs through the default logger.
func captureDefaultLogger(t *testing.T) *bytes.Buffer {
	t.Helper()
	var buf bytes.Buffer
	prev := slog.Default()
	slog.SetDefault(slog.New(slog.NewJSONHandler(&buf, nil)))
	t.Cleanup(func() { slog.SetDefault(prev) })
	return &buf
}

// TestCoordinator_Handle is a table-driven test over the two-phase
// validate-then-apply contract (sync.md §6.2): a validate rejection must
// short-circuit before apply ever runs, and any non-2xx from either phase
// (transient failure or the upstream being unreachable) must relay as 502 so
// PowerSync retries the still-queued batch.
func TestCoordinator_Handle(t *testing.T) {
	cases := []struct {
		name              string
		validateStatus    int
		applyStatus       int
		useUnreachableURL bool
		wantStatus        int
		wantValidateHits  int32
		wantApplyHits     int32
	}{
		{
			name: "validate then apply succeeds", validateStatus: http.StatusOK, applyStatus: http.StatusOK,
			wantStatus: http.StatusOK, wantValidateHits: 1, wantApplyHits: 1,
		},
		{
			name: "validate reject relays 422 without applying", validateStatus: http.StatusUnprocessableEntity,
			wantStatus: http.StatusUnprocessableEntity, wantValidateHits: 1, wantApplyHits: 0,
		},
		{
			name: "apply transient failure maps to 502", validateStatus: http.StatusOK, applyStatus: http.StatusInternalServerError,
			wantStatus: http.StatusBadGateway, wantValidateHits: 1, wantApplyHits: 1,
		},
		{
			name: "upstream down maps to 502", useUnreachableURL: true,
			wantStatus: http.StatusBadGateway,
		},
	}

	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			var c *Coordinator
			var stub *stubApiaries
			if tc.useUnreachableURL {
				var err error
				c, err = NewCoordinator("http://127.0.0.1:1", "http://127.0.0.1:1", "http://127.0.0.1:1", "http://127.0.0.1:1")
				if err != nil {
					t.Fatalf("NewCoordinator: %v", err)
				}
			} else {
				stub = newStubApiaries(t)
				stub.validateStatus = tc.validateStatus
				stub.applyStatus = tc.applyStatus
				var err error
				c, err = NewCoordinator(stub.server.URL, stub.server.URL, stub.server.URL, stub.server.URL)
				if err != nil {
					t.Fatalf("NewCoordinator: %v", err)
				}
			}

			resp := c.handle(context.Background(), caller{bearer: "Bearer tok"}, []byte(`{"ops":[]}`))
			if resp.status != tc.wantStatus {
				t.Fatalf("status = %d, want %d, body = %s", resp.status, tc.wantStatus, resp.body)
			}
			if stub != nil {
				if got := atomic.LoadInt32(&stub.validateHits); got != tc.wantValidateHits {
					t.Errorf("validateHits = %d, want %d", got, tc.wantValidateHits)
				}
				if got := atomic.LoadInt32(&stub.applyHits); got != tc.wantApplyHits {
					t.Errorf("applyHits = %d, want %d", got, tc.wantApplyHits)
				}
			}
		})
	}
}

// TestCoordinator_Success_ForwardsBearerAndRelaysApplyBody covers what the
// table above deliberately leaves out: the exact bearer/body plumbing on the
// happy path.
func TestCoordinator_Success_ForwardsBearerAndRelaysApplyBody(t *testing.T) {
	stub := newStubApiaries(t)
	stub.applyBody = `{"results":[{"id":"x","op":"put","result":"applied"}]}`
	c, err := NewCoordinator(stub.server.URL, stub.server.URL, stub.server.URL, stub.server.URL)
	if err != nil {
		t.Fatalf("NewCoordinator: %v", err)
	}

	resp := c.handle(context.Background(), caller{bearer: "Bearer tok"}, []byte(`{"ops":[]}`))
	if resp.status != http.StatusOK {
		t.Fatalf("status = %d, want 200", resp.status)
	}
	if string(resp.body) != stub.applyBody {
		t.Errorf("body = %s, want %s", resp.body, stub.applyBody)
	}
	if atomic.LoadInt32(&stub.sawBearer) != 1 {
		t.Error("bearer was not forwarded upstream")
	}
}

// TestCoordinator_ValidateTransportFailure_LogsAndReturns502 is HIGH #2: a
// DNS/connection/TLS/timeout failure calling the owning service's validate
// endpoint must be logged (there was previously zero diagnostic trail) while
// still mapping to a 502 for the caller.
func TestCoordinator_ValidateTransportFailure_LogsAndReturns502(t *testing.T) {
	buf := captureDefaultLogger(t)
	c, err := NewCoordinator("http://127.0.0.1:1", "http://127.0.0.1:1", "http://127.0.0.1:1", "http://127.0.0.1:1")
	if err != nil {
		t.Fatalf("NewCoordinator: %v", err)
	}

	resp := c.handle(context.Background(), caller{bearer: "Bearer tok"}, []byte(`{"ops":[]}`))
	if resp.status != http.StatusBadGateway {
		t.Fatalf("status = %d, want 502", resp.status)
	}
	if !strings.Contains(buf.String(), "sync validate call failed") {
		t.Errorf("expected the validate transport failure to be logged, got: %s", buf.String())
	}
	if !strings.Contains(buf.String(), `"level":"ERROR"`) {
		t.Errorf("expected an ERROR-level log record, got: %s", buf.String())
	}
}

// TestCoordinator_ApplyTransportFailure_LogsAndReturns502 is the apply-phase
// counterpart: the connection is hijacked and closed mid-response (rather
// than answered with an HTTP status) to simulate a genuine transport failure
// distinct from a well-formed 5xx status.
func TestCoordinator_ApplyTransportFailure_LogsAndReturns502(t *testing.T) {
	buf := captureDefaultLogger(t)

	mux := http.NewServeMux()
	mux.HandleFunc("/internal/sync/validate", func(w http.ResponseWriter, r *http.Request) {
		_, _ = io.Copy(io.Discard, r.Body)
		w.WriteHeader(http.StatusOK)
	})
	mux.HandleFunc("/internal/sync/apply", func(w http.ResponseWriter, r *http.Request) {
		_, _ = io.Copy(io.Discard, r.Body)
		if hj, ok := w.(http.Hijacker); ok {
			if conn, _, err := hj.Hijack(); err == nil {
				_ = conn.Close()
			}
		}
	})
	server := httptest.NewServer(mux)
	t.Cleanup(server.Close)

	c, err := NewCoordinator(server.URL, server.URL, server.URL, server.URL)
	if err != nil {
		t.Fatalf("NewCoordinator: %v", err)
	}

	resp := c.handle(context.Background(), caller{bearer: "Bearer tok"}, []byte(`{"ops":[]}`))
	if resp.status != http.StatusBadGateway {
		t.Fatalf("status = %d, want 502", resp.status)
	}
	if !strings.Contains(buf.String(), "sync apply call failed") {
		t.Errorf("expected the apply transport failure to be logged, got: %s", buf.String())
	}
}

// TestCoordinator_UpstreamResponseBody_IsSizeCapped is MEDIUM #1: reading the
// upstream response had no size cap, asymmetric with the request-side cap
// applied to the inbound client batch.
func TestCoordinator_UpstreamResponseBody_IsSizeCapped(t *testing.T) {
	oversized := bytes.Repeat([]byte("x"), maxBatchBytes+1024)
	mux := http.NewServeMux()
	mux.HandleFunc("/internal/sync/validate", func(w http.ResponseWriter, r *http.Request) {
		_, _ = io.Copy(io.Discard, r.Body)
		w.WriteHeader(http.StatusOK)
	})
	mux.HandleFunc("/internal/sync/apply", func(w http.ResponseWriter, r *http.Request) {
		_, _ = io.Copy(io.Discard, r.Body)
		w.Header().Set("Content-Type", "application/json")
		w.WriteHeader(http.StatusOK)
		_, _ = w.Write(oversized)
	})
	server := httptest.NewServer(mux)
	t.Cleanup(server.Close)

	c, err := NewCoordinator(server.URL, server.URL, server.URL, server.URL)
	if err != nil {
		t.Fatalf("NewCoordinator: %v", err)
	}

	resp := c.handle(context.Background(), caller{bearer: "Bearer tok"}, []byte(`{"ops":[]}`))
	if len(resp.body) > maxBatchBytes {
		t.Errorf("upstream response body = %d bytes, want capped at <= %d", len(resp.body), maxBatchBytes)
	}
}

// TestBadGateway_BuildsRFC9457ProblemJSON is MEDIUM #2: badGateway must build
// its payload through the shared problem.Problem shape (marshaled), not a
// bespoke fmt.Sprintf-assembled JSON string.
func TestBadGateway_BuildsRFC9457ProblemJSON(t *testing.T) {
	resp := badGateway("sync validation is unavailable")
	if resp.status != http.StatusBadGateway {
		t.Fatalf("status = %d, want 502", resp.status)
	}
	if resp.contentType != "application/problem+json" {
		t.Errorf("contentType = %q, want application/problem+json", resp.contentType)
	}

	var p problem.Problem
	if err := json.Unmarshal(resp.body, &p); err != nil {
		t.Fatalf("decode problem+json body: %v (body = %s)", err, resp.body)
	}
	if p.Title != "Bad Gateway" {
		t.Errorf("title = %q, want Bad Gateway", p.Title)
	}
	if p.Status != http.StatusBadGateway {
		t.Errorf("status field = %d, want 502", p.Status)
	}
	if p.Detail != "sync validation is unavailable" {
		t.Errorf("detail = %q, want %q", p.Detail, "sync validation is unavailable")
	}
	if p.Code != "sync.upstream_unavailable" {
		t.Errorf("code = %q, want sync.upstream_unavailable", p.Code)
	}
}

// TestNewCoordinator_TrimsTrailingSlash is MEDIUM #3: an operator-supplied
// INTERNAL_APIARIES_URL/INTERNAL_ACTIVITIES_URL/INTERNAL_JOURNEYS_URL/
// INTERNAL_TODOS_URL with a trailing slash must not produce a double-slash
// path when concatenated with "/internal/sync/...".
func TestNewCoordinator_TrimsTrailingSlash(t *testing.T) {
	c, err := NewCoordinator("http://apiaries.internal.svc/", "http://activities.internal.svc/", "http://journeys.internal.svc/", "http://todos.internal.svc/")
	if err != nil {
		t.Fatalf("NewCoordinator: %v", err)
	}
	if c.apiariesURL != "http://apiaries.internal.svc" {
		t.Errorf("apiariesURL = %q, want %q (trailing slash trimmed)", c.apiariesURL, "http://apiaries.internal.svc")
	}
	if c.routes[activityEntityType] != "http://activities.internal.svc" {
		t.Errorf("routes[activity] = %q, want %q (trailing slash trimmed)", c.routes[activityEntityType], "http://activities.internal.svc")
	}
	if c.routes[journeyEntityType] != "http://journeys.internal.svc" || c.routes[journeyPlanItemEntityType] != "http://journeys.internal.svc" {
		t.Errorf("routes = %+v, want journey and journey_plan_item both routed to the trimmed journeysURL", c.routes)
	}
	if c.routes[todoEntityType] != "http://todos.internal.svc" {
		t.Errorf("routes[todo] = %q, want %q (trailing slash trimmed)", c.routes[todoEntityType], "http://todos.internal.svc")
	}
}

func TestNewCoordinator_RequiresActivitiesURL(t *testing.T) {
	if _, err := NewCoordinator("http://apiaries.internal.svc", "", "http://journeys.internal.svc", "http://todos.internal.svc"); err == nil {
		t.Fatalf("NewCoordinator with an empty activitiesURL succeeded, want an error")
	}
}

func TestNewCoordinator_RequiresJourneysURL(t *testing.T) {
	if _, err := NewCoordinator("http://apiaries.internal.svc", "http://activities.internal.svc", "", "http://todos.internal.svc"); err == nil {
		t.Fatalf("NewCoordinator with an empty journeysURL succeeded, want an error")
	}
}

func TestNewCoordinator_RequiresTodosURL(t *testing.T) {
	if _, err := NewCoordinator("http://apiaries.internal.svc", "http://activities.internal.svc", "http://journeys.internal.svc", ""); err == nil {
		t.Fatalf("NewCoordinator with an empty todosURL succeeded, want an error")
	}
}

// --- Multi-owning-service routing (#39, sync.md §6.1/§6.3: the first real
// second owning service) ---

// stubOwner is a minimal owning-service double recording which ops its
// validate/apply endpoints received, so a routing test can assert an op
// landed at the RIGHT service. It models the owning service's own
// idempotency (real InsertApiary/InsertActivity are keyed on the
// client-generated UUID PK): appliedOps de-duplicates by op id, so a batch
// re-sent by the coordinator's forward-retry never records the same op twice
// — the property the forward-retry design depends on.
type stubOwner struct {
	server         *httptest.Server
	mu             sync.Mutex
	validateStatus int
	validateBody   string // the 422 body, when not the default one
	applyStatus    int    // status the apply endpoint answers with (default 200)
	applyResults   string // the {"results":[...]} body to answer apply with
	validatedOps   []Op
	appliedIDs     map[string]bool // idempotent record of ops applied (by id)
	applyCalls     int             // how many times apply was invoked (incl. retries)
}

func (s *stubOwner) appliedCount() int {
	s.mu.Lock()
	defer s.mu.Unlock()
	return len(s.appliedIDs)
}

func (s *stubOwner) applied(id string) bool {
	s.mu.Lock()
	defer s.mu.Unlock()
	return s.appliedIDs[id]
}

func (s *stubOwner) applyCallCount() int {
	s.mu.Lock()
	defer s.mu.Unlock()
	return s.applyCalls
}

func (s *stubOwner) setApplyStatus(status int) {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.applyStatus = status
}

func newStubOwner(t *testing.T) *stubOwner {
	s := &stubOwner{
		validateStatus: http.StatusOK,
		applyStatus:    http.StatusOK,
		applyResults:   `{"results":[]}`,
		appliedIDs:     map[string]bool{},
	}
	mux := http.NewServeMux()
	mux.HandleFunc("/internal/sync/validate", func(w http.ResponseWriter, r *http.Request) {
		var batch struct {
			Ops []Op `json:"ops"`
		}
		_ = json.NewDecoder(r.Body).Decode(&batch)
		s.mu.Lock()
		s.validatedOps = append(s.validatedOps, batch.Ops...)
		vs, problemBody := s.validateStatus, s.validateBody
		s.mu.Unlock()
		if problemBody == "" {
			problemBody = `{"title":"Validation failed","status":422,"code":"validation.failed"}`
		}
		w.Header().Set("Content-Type", "application/problem+json")
		w.WriteHeader(vs)
		if vs == http.StatusUnprocessableEntity {
			_, _ = w.Write([]byte(problemBody))
		}
	})
	mux.HandleFunc("/internal/sync/apply", func(w http.ResponseWriter, r *http.Request) {
		var batch struct {
			Ops []Op `json:"ops"`
		}
		_ = json.NewDecoder(r.Body).Decode(&batch)
		s.mu.Lock()
		s.applyCalls++
		as := s.applyStatus
		// A failed apply applies NOTHING (the owning service's own tx rolls
		// back), so only record ops on a 200 — modeling that a transient
		// failure leaves no partial state to duplicate on retry.
		if as == http.StatusOK {
			for _, op := range batch.Ops {
				s.appliedIDs[op.ID] = true // idempotent: re-sent id is a no-op
			}
		}
		body := s.applyResults
		s.mu.Unlock()
		w.Header().Set("Content-Type", "application/json")
		w.WriteHeader(as)
		if as == http.StatusOK {
			_, _ = w.Write([]byte(body))
		}
	})
	s.server = httptest.NewServer(mux)
	t.Cleanup(s.server.Close)
	return s
}

// Op is the minimal per-op shape these routing tests decode — a local
// stand-in for the wire shape services/apiaries/api/sync.go's Op and
// services/activities/api/sync.go's Op both use (entity_type + id are all
// that's needed to prove routing).
type Op struct {
	EntityType string `json:"entity_type"`
	ID         string `json:"id"`
}

// TestCoordinator_Handle_RoutesByEntityType is the core routing guarantee
// this PR adds: an "activity" op must reach activitiesURL, every other op
// must reach apiariesURL — NOT whichever service happens to be listed
// first, and NOT both services receiving every op.
func TestCoordinator_Handle_RoutesByEntityType(t *testing.T) {
	apiaries := newStubOwner(t)
	activities := newStubOwner(t)
	c, err := NewCoordinator(apiaries.server.URL, activities.server.URL, apiaries.server.URL, apiaries.server.URL)
	if err != nil {
		t.Fatalf("NewCoordinator: %v", err)
	}

	body := []byte(`{"ops":[
		{"op":"put","entity_type":"apiary","id":"apiary-1","updated_at":"2026-07-16T10:00:00Z","data":{}},
		{"op":"put","entity_type":"activity","id":"activity-1","updated_at":"2026-07-16T10:00:00Z","data":{}}
	]}`)
	resp := c.handle(context.Background(), caller{bearer: "Bearer tok"}, body)
	if resp.status != http.StatusOK {
		t.Fatalf("status = %d, want 200, body = %s", resp.status, resp.body)
	}

	if len(apiaries.validatedOps) != 1 || apiaries.validatedOps[0].ID != "apiary-1" {
		t.Fatalf("apiaries validated ops = %+v, want exactly the apiary-1 op", apiaries.validatedOps)
	}
	if len(activities.validatedOps) != 1 || activities.validatedOps[0].ID != "activity-1" {
		t.Fatalf("activities validated ops = %+v, want exactly the activity-1 op", activities.validatedOps)
	}
	if apiaries.appliedCount() != 1 || !apiaries.applied("apiary-1") {
		t.Fatalf("apiaries applied = %d op(s), want exactly the apiary-1 op", apiaries.appliedCount())
	}
	if activities.appliedCount() != 1 || !activities.applied("activity-1") {
		t.Fatalf("activities applied = %d op(s), want exactly the activity-1 op", activities.appliedCount())
	}
}

// TestCoordinator_Handle_RoutesJourneyOpsToJourneysService is #45's routing
// extension: BOTH "journey" and "journey_plan_item" ops must reach a THIRD
// owning service (journeysURL), distinct from apiariesURL/activitiesURL —
// proving the routing table generalizes past the original two-service
// special case rather than defaulting unrecognized-but-real entity types to
// apiariesURL.
func TestCoordinator_Handle_RoutesJourneyOpsToJourneysService(t *testing.T) {
	apiaries := newStubOwner(t)
	activities := newStubOwner(t)
	journeys := newStubOwner(t)
	c, err := NewCoordinator(apiaries.server.URL, activities.server.URL, journeys.server.URL, apiaries.server.URL)
	if err != nil {
		t.Fatalf("NewCoordinator: %v", err)
	}

	body := []byte(`{"ops":[
		{"op":"put","entity_type":"apiary","id":"apiary-1","updated_at":"2026-07-16T10:00:00Z","data":{}},
		{"op":"put","entity_type":"journey","id":"journey-1","updated_at":"2026-07-16T10:00:00Z","data":{}},
		{"op":"put","entity_type":"journey_plan_item","id":"plan-item-1","updated_at":"2026-07-16T10:00:00Z","data":{}}
	]}`)
	resp := c.handle(context.Background(), caller{bearer: "Bearer tok"}, body)
	if resp.status != http.StatusOK {
		t.Fatalf("status = %d, want 200, body = %s", resp.status, resp.body)
	}

	if len(apiaries.validatedOps) != 1 || apiaries.validatedOps[0].ID != "apiary-1" {
		t.Fatalf("apiaries validated ops = %+v, want exactly the apiary-1 op", apiaries.validatedOps)
	}
	if len(activities.validatedOps) != 0 {
		t.Fatalf("activities validated ops = %+v, want none", activities.validatedOps)
	}
	gotIDs := map[string]bool{}
	for _, op := range journeys.validatedOps {
		gotIDs[op.ID] = true
	}
	if len(journeys.validatedOps) != 2 || !gotIDs["journey-1"] || !gotIDs["plan-item-1"] {
		t.Fatalf("journeys validated ops = %+v, want exactly journey-1 and plan-item-1", journeys.validatedOps)
	}
	if !apiaries.applied("apiary-1") || !journeys.applied("journey-1") || !journeys.applied("plan-item-1") {
		t.Fatalf("expected apiary-1, journey-1 and plan-item-1 all applied")
	}
}

// TestCoordinator_Handle_MultiService_MergesApplyResults proves the merged
// response actually carries BOTH services' per-op results back to the
// client — a client watching for its own op's id in the response must see
// it regardless of which owning service applied it.
func TestCoordinator_Handle_MultiService_MergesApplyResults(t *testing.T) {
	apiaries := newStubOwner(t)
	apiaries.applyResults = `{"results":[{"id":"apiary-1","op":"put","result":"applied"}]}`
	activities := newStubOwner(t)
	activities.applyResults = `{"results":[{"id":"activity-1","op":"put","result":"applied"}]}`
	c, err := NewCoordinator(apiaries.server.URL, activities.server.URL, apiaries.server.URL, apiaries.server.URL)
	if err != nil {
		t.Fatalf("NewCoordinator: %v", err)
	}

	body := []byte(`{"ops":[
		{"op":"put","entity_type":"apiary","id":"apiary-1","updated_at":"2026-07-16T10:00:00Z","data":{}},
		{"op":"put","entity_type":"activity","id":"activity-1","updated_at":"2026-07-16T10:00:00Z","data":{}}
	]}`)
	resp := c.handle(context.Background(), caller{bearer: "Bearer tok"}, body)
	if resp.status != http.StatusOK {
		t.Fatalf("status = %d, want 200, body = %s", resp.status, resp.body)
	}
	var got struct {
		Results []struct {
			ID string `json:"id"`
		} `json:"results"`
	}
	if err := json.Unmarshal(resp.body, &got); err != nil {
		t.Fatalf("decode merged response: %v, body = %s", err, resp.body)
	}
	ids := map[string]bool{}
	for _, r := range got.Results {
		ids[r.ID] = true
	}
	if !ids["apiary-1"] || !ids["activity-1"] {
		t.Fatalf("merged results = %+v, want both apiary-1 and activity-1", got.Results)
	}
}

// TestCoordinator_Handle_MultiService_OneRejectionAppliesNeither is the
// atomicity guarantee (sync.md §6.3): if the activities op fails validation,
// the apiaries op — even though its OWN service would happily validate it —
// must never be applied either. The whole client transaction is one unit of
// intent (sync.md §6.1).
func TestCoordinator_Handle_MultiService_OneRejectionAppliesNeither(t *testing.T) {
	apiaries := newStubOwner(t)
	activities := newStubOwner(t)
	activities.validateStatus = http.StatusUnprocessableEntity
	c, err := NewCoordinator(apiaries.server.URL, activities.server.URL, apiaries.server.URL, apiaries.server.URL)
	if err != nil {
		t.Fatalf("NewCoordinator: %v", err)
	}

	body := []byte(`{"ops":[
		{"op":"put","entity_type":"apiary","id":"apiary-1","updated_at":"2026-07-16T10:00:00Z","data":{}},
		{"op":"put","entity_type":"activity","id":"activity-1","updated_at":"2026-07-16T10:00:00Z","data":{}}
	]}`)
	resp := c.handle(context.Background(), caller{bearer: "Bearer tok"}, body)
	if resp.status != http.StatusUnprocessableEntity {
		t.Fatalf("status = %d, want 422 (activities rejection must abort the whole push), body = %s", resp.status, resp.body)
	}
	if apiaries.appliedCount() != 0 {
		t.Fatalf("apiaries applied %d op(s), want none — a sibling service's rejection must abort the whole push", apiaries.appliedCount())
	}
	if activities.appliedCount() != 0 {
		t.Fatalf("activities applied %d op(s), want none", activities.appliedCount())
	}
}

// TestCoordinator_Handle_SingleServiceBatch_NeverCallsTheOtherService is the
// common-case regression guard (sync.md §1's "overwhelming majority"): a
// batch with only apiary ops must not touch activitiesURL at all.
func TestCoordinator_Handle_SingleServiceBatch_NeverCallsTheOtherService(t *testing.T) {
	apiaries := newStubOwner(t)
	activities := newStubOwner(t)
	c, err := NewCoordinator(apiaries.server.URL, activities.server.URL, apiaries.server.URL, apiaries.server.URL)
	if err != nil {
		t.Fatalf("NewCoordinator: %v", err)
	}

	body := []byte(`{"ops":[{"op":"put","entity_type":"apiary","id":"apiary-1","updated_at":"2026-07-16T10:00:00Z","data":{}}]}`)
	resp := c.handle(context.Background(), caller{bearer: "Bearer tok"}, body)
	if resp.status != http.StatusOK {
		t.Fatalf("status = %d, want 200, body = %s", resp.status, resp.body)
	}
	if len(activities.validatedOps) != 0 || activities.appliedCount() != 0 {
		t.Fatalf("activities service was contacted for an apiary-only batch: validated=%+v applied=%d", activities.validatedOps, activities.appliedCount())
	}
}

// TestCoordinator_Handle_MultiService_PartialApplyFailureHealsOnRetry is the
// eventual-consistency regression the design comments assert (sync.md
// §6.2/§6.3): in a multi-service push, group A (apiaries) apply succeeds but
// group B (activities) apply then fails transiently (502) → the client gets
// 502 and the whole batch stays queued. On PowerSync's idempotent
// forward-retry of the SAME batch, group A is re-sent but — because the
// owning service is idempotent on the client UUID PK — does NOT duplicate its
// already-applied op, and group B now succeeds, so the retry completes 200.
func TestCoordinator_Handle_MultiService_PartialApplyFailureHealsOnRetry(t *testing.T) {
	apiaries := newStubOwner(t)
	activities := newStubOwner(t)
	// Group B's apply fails transiently on the first attempt.
	activities.setApplyStatus(http.StatusInternalServerError)
	c, err := NewCoordinator(apiaries.server.URL, activities.server.URL, apiaries.server.URL, apiaries.server.URL)
	if err != nil {
		t.Fatalf("NewCoordinator: %v", err)
	}

	body := []byte(`{"ops":[
		{"op":"put","entity_type":"apiary","id":"apiary-1","updated_at":"2026-07-16T10:00:00Z","data":{}},
		{"op":"put","entity_type":"activity","id":"activity-1","updated_at":"2026-07-16T10:00:00Z","data":{}}
	]}`)

	// First push: apiaries applied apiary-1, activities apply 502 → client 502.
	first := c.handle(context.Background(), caller{bearer: "Bearer tok"}, body)
	if first.status != http.StatusBadGateway {
		t.Fatalf("first push status = %d, want 502 (activities apply failed transiently), body = %s", first.status, first.body)
	}
	if !apiaries.applied("apiary-1") {
		t.Fatalf("apiary-1 should have been applied on the first push (its group's apply succeeded before activities failed)")
	}
	if activities.appliedCount() != 0 {
		t.Fatalf("activities applied %d op(s) on a 502, want 0 (a failed apply commits nothing)", activities.appliedCount())
	}

	// Group B recovers; PowerSync retries the whole batch idempotently.
	activities.setApplyStatus(http.StatusOK)
	second := c.handle(context.Background(), caller{bearer: "Bearer tok"}, body)
	if second.status != http.StatusOK {
		t.Fatalf("retry status = %d, want 200 (the batch heals on forward-retry), body = %s", second.status, second.body)
	}

	// The key property: apiary-1 was NOT duplicated by the retry (the owning
	// service's idempotency on the client UUID PK absorbed the re-send), and
	// activity-1 is now applied exactly once.
	if apiaries.appliedCount() != 1 {
		t.Fatalf("apiaries applied %d distinct op(s) after retry, want 1 — forward-retry must not duplicate an already-applied op", apiaries.appliedCount())
	}
	if apiaries.applyCallCount() != 2 {
		t.Fatalf("apiaries apply was called %d time(s), want 2 (once per push — the coordinator DOES re-send; idempotency lives in the owning service)", apiaries.applyCallCount())
	}
	if activities.appliedCount() != 1 || !activities.applied("activity-1") {
		t.Fatalf("activities applied = %d op(s) after retry, want exactly activity-1", activities.appliedCount())
	}
}

// --- Todo routing (#50, the second real additional owning service after
// activities) ---

// TestGroupOpsByOwner_RoutesTodoEntityTypeToTodos is the direct unit-test
// counterpart of TestCoordinator_Handle_RoutesByEntityType, exercising
// groupOpsByOwner itself rather than the full Coordinator.handle round trip:
// a "todo" op must land in its own group keyed by todosURL, never merged
// into the apiariesURL default group or the activitiesURL group.
func TestGroupOpsByOwner_RoutesTodoEntityTypeToTodos(t *testing.T) {
	body := []byte(`{"ops":[
		{"op":"put","entity_type":"apiary","id":"apiary-1","updated_at":"2026-07-16T10:00:00Z","data":{}},
		{"op":"put","entity_type":"todo","id":"todo-1","updated_at":"2026-07-16T10:00:00Z","data":{}}
	]}`)
	groups, order, _ := groupOpsByOwner(body, "http://apiaries.internal.svc", map[string]string{
		activityEntityType: "http://activities.internal.svc",
		todoEntityType:     "http://todos.internal.svc",
	})

	if len(order) != 2 {
		t.Fatalf("groups = %v, want exactly 2 (apiaries + todos)", order)
	}
	todoGroup, ok := groups["http://todos.internal.svc"]
	if !ok {
		t.Fatalf("no group routed to todosURL, groups = %+v", groups)
	}
	var parsed struct {
		Ops []Op `json:"ops"`
	}
	if err := json.Unmarshal(todoGroup, &parsed); err != nil {
		t.Fatalf("decode todos group: %v", err)
	}
	if len(parsed.Ops) != 1 || parsed.Ops[0].ID != "todo-1" {
		t.Fatalf("todos group ops = %+v, want exactly the todo-1 op", parsed.Ops)
	}
	if _, ok := groups["http://activities.internal.svc"]; ok {
		t.Fatalf("activitiesURL unexpectedly received a group for a batch with no activity op")
	}
}

// TestCoordinator_MultiGroup_ApiaryPlusTodo is TestCoordinator_Handle_
// RoutesByEntityType's todo counterpart, exercised through the full
// Coordinator (not just groupOpsByOwner): a batch mixing an apiary op with a
// todo op must route each to its own owning service and merge both
// services' apply results back to the caller.
func TestCoordinator_MultiGroup_ApiaryPlusTodo(t *testing.T) {
	apiaries := newStubOwner(t)
	apiaries.applyResults = `{"results":[{"id":"apiary-1","op":"put","result":"applied"}]}`
	todos := newStubOwner(t)
	todos.applyResults = `{"results":[{"id":"todo-1","op":"put","result":"applied"}]}`
	c, err := NewCoordinator(apiaries.server.URL, apiaries.server.URL, apiaries.server.URL, todos.server.URL)
	if err != nil {
		t.Fatalf("NewCoordinator: %v", err)
	}

	body := []byte(`{"ops":[
		{"op":"put","entity_type":"apiary","id":"apiary-1","updated_at":"2026-07-16T10:00:00Z","data":{}},
		{"op":"put","entity_type":"todo","id":"todo-1","updated_at":"2026-07-16T10:00:00Z","data":{}}
	]}`)
	resp := c.handle(context.Background(), caller{bearer: "Bearer tok"}, body)
	if resp.status != http.StatusOK {
		t.Fatalf("status = %d, want 200, body = %s", resp.status, resp.body)
	}

	if len(apiaries.validatedOps) != 1 || apiaries.validatedOps[0].ID != "apiary-1" {
		t.Fatalf("apiaries validated ops = %+v, want exactly the apiary-1 op", apiaries.validatedOps)
	}
	if len(todos.validatedOps) != 1 || todos.validatedOps[0].ID != "todo-1" {
		t.Fatalf("todos validated ops = %+v, want exactly the todo-1 op", todos.validatedOps)
	}
	if apiaries.appliedCount() != 1 || !apiaries.applied("apiary-1") {
		t.Fatalf("apiaries applied = %d op(s), want exactly the apiary-1 op", apiaries.appliedCount())
	}
	if todos.appliedCount() != 1 || !todos.applied("todo-1") {
		t.Fatalf("todos applied = %d op(s), want exactly the todo-1 op", todos.appliedCount())
	}

	var got struct {
		Results []struct {
			ID string `json:"id"`
		} `json:"results"`
	}
	if err := json.Unmarshal(resp.body, &got); err != nil {
		t.Fatalf("decode merged response: %v, body = %s", err, resp.body)
	}
	ids := map[string]bool{}
	for _, r := range got.Results {
		ids[r.ID] = true
	}
	if !ids["apiary-1"] || !ids["todo-1"] {
		t.Fatalf("merged results = %+v, want both apiary-1 and todo-1", got.Results)
	}
}

// TestCoordinator_Handle_TodoOnlyBatch_NeverCallsActivities is the
// single-service regression guard for the todo routing path, mirroring
// TestCoordinator_Handle_SingleServiceBatch_NeverCallsTheOtherService: a
// batch with only todo ops must not touch activitiesURL at all.
func TestCoordinator_Handle_TodoOnlyBatch_NeverCallsActivities(t *testing.T) {
	apiaries := newStubOwner(t)
	activities := newStubOwner(t)
	todos := newStubOwner(t)
	c, err := NewCoordinator(apiaries.server.URL, activities.server.URL, apiaries.server.URL, todos.server.URL)
	if err != nil {
		t.Fatalf("NewCoordinator: %v", err)
	}

	body := []byte(`{"ops":[{"op":"put","entity_type":"todo","id":"todo-1","updated_at":"2026-07-16T10:00:00Z","data":{}}]}`)
	resp := c.handle(context.Background(), caller{bearer: "Bearer tok"}, body)
	if resp.status != http.StatusOK {
		t.Fatalf("status = %d, want 200, body = %s", resp.status, resp.body)
	}
	if len(activities.validatedOps) != 0 || activities.appliedCount() != 0 {
		t.Fatalf("activities service was contacted for a todo-only batch: validated=%+v applied=%d", activities.validatedOps, activities.appliedCount())
	}
	if todos.appliedCount() != 1 || !todos.applied("todo-1") {
		t.Fatalf("todos applied = %d op(s), want exactly the todo-1 op", todos.appliedCount())
	}
}

// A refusal of one service's sub-batch names the op by its index in the batch
// the client sent, not in the sub-batch (#1014).
func TestCoordinator_Handle_MultiService_RefusalNamesTheClientsIndexes(t *testing.T) {
	apiaries := newStubOwner(t)
	activities := newStubOwner(t)
	activities.validateStatus = http.StatusUnprocessableEntity
	activities.validateBody = `{"title":"Validation failed","status":422,"code":"validation.failed","errors":[` +
		`{"field":"ops[1].data.apiary_id","code":"not_found","message":"m"},` +
		`{"field":"ops[0].id","code":"not_found","message":"m"},` +
		`{"field":"ops","code":"too_many","message":"m"},` +
		`{"field":"ops[7].id","code":"not_found","message":"m"}]}`
	c, err := NewCoordinator(apiaries.server.URL, activities.server.URL, apiaries.server.URL, apiaries.server.URL)
	if err != nil {
		t.Fatalf("NewCoordinator: %v", err)
	}

	resp := c.handle(context.Background(), caller{bearer: "Bearer tok"}, []byte(`{"ops":[
		{"entity_type":"apiary","id":"a"},{"entity_type":"activity","id":"b"},
		{"entity_type":"apiary","id":"c"},{"entity_type":"activity","id":"d"}]}`))
	var got problem.Problem
	if err := json.Unmarshal(resp.body, &got); err != nil || resp.status != http.StatusUnprocessableEntity {
		t.Fatalf("status = %d, body = %s, %v", resp.status, resp.body, err)
	}
	var fields []string
	for _, e := range got.Errors {
		fields = append(fields, e.Field)
	}
	// An index the sub-batch does not have names no op.
	want := []string{"ops[3].data.apiary_id", "ops[1].id", "ops", "ops"}
	if !slices.Equal(fields, want) || got.Code != "validation.failed" {
		t.Fatalf("fields = %v, code %q, want %v", fields, got.Code, want)
	}
}

// A single-service refusal is relayed byte for byte.
func TestCoordinator_Handle_SingleService_RefusalIsUntouched(t *testing.T) {
	apiaries := newStubOwner(t)
	apiaries.validateStatus = http.StatusUnprocessableEntity
	apiaries.validateBody = `{ "errors": [ {"field":"ops[0].id","code":"not_found"} ] }`
	c, err := NewCoordinator(apiaries.server.URL, apiaries.server.URL, apiaries.server.URL, apiaries.server.URL)
	if err != nil {
		t.Fatalf("NewCoordinator: %v", err)
	}
	resp := c.handle(context.Background(), caller{bearer: "Bearer tok"}, []byte(`{"ops":[{"entity_type":"apiary","id":"a"}]}`))
	if string(resp.body) != apiaries.validateBody {
		t.Fatalf("body = %s, want %s", resp.body, apiaries.validateBody)
	}
}

// organizationOwner is an owning service that records the organization it was
// told and answers validate and apply as set.
type organizationOwner struct {
	url                   string
	validate, apply       int
	body                  string
	mu                    sync.Mutex
	sawValidate, sawApply []string
}

func newOrganizationOwner(t *testing.T) *organizationOwner {
	t.Helper()
	o := &organizationOwner{validate: http.StatusOK, apply: http.StatusOK, body: `{"title":"Conflict","status":409,"code":"organization.mismatch"}`}
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		_, _ = io.Copy(io.Discard, r.Body)
		status, saw := o.validate, &o.sawValidate
		if strings.HasSuffix(r.URL.Path, "/apply") {
			status, saw = o.apply, &o.sawApply
		}
		o.mu.Lock()
		*saw = append(*saw, strings.Join(r.Header.Values("X-Expected-Organization"), ","))
		o.mu.Unlock()
		if status != http.StatusOK {
			w.Header().Set("Content-Type", "application/problem+json")
			w.WriteHeader(status)
			_, _ = w.Write([]byte(o.body))
			return
		}
		_, _ = w.Write([]byte(`{"results":[]}`))
	}))
	t.Cleanup(srv.Close)
	o.url = srv.URL
	return o
}

// upload posts ops to the real BatchHandler as a caller resolved to org,
// naming expected when it is not empty.
func upload(t *testing.T, apiaries, activities *organizationOwner, org, expected, ops string) *httptest.ResponseRecorder {
	t.Helper()
	coord, err := NewCoordinator(apiaries.url, activities.url, apiaries.url+"/j", apiaries.url+"/t")
	if err != nil {
		t.Fatalf("NewCoordinator: %v", err)
	}
	req := httptest.NewRequest(http.MethodPost, "/v1/sync/batch", strings.NewReader(`{"ops":[`+ops+`]}`))
	if expected != "" {
		req.Header.Set("X-Expected-Organization", expected)
	}
	req = req.WithContext(authn.ContextWithClaims(req.Context(), authn.Claims{Sub: "sub-1", OrganizationID: org}))
	rec := httptest.NewRecorder()
	BatchHandler(coord)(rec, req)
	return rec
}

func TestCoordinator_ExpectedOrganization(t *testing.T) {
	const org = "a0000000-0000-4000-8000-00000000000a"
	const apiaryOp = `{"entity_type":"apiary"}`
	const bothOps = apiaryOp + `,{"entity_type":"activity"}`

	t.Run("forwards the organization resolved here, not the text received", func(t *testing.T) {
		a, b := newOrganizationOwner(t), newOrganizationOwner(t)
		if rec := upload(t, a, b, org, strings.ToUpper(org), bothOps); rec.Code != http.StatusOK {
			t.Fatalf("answer = %d %s", rec.Code, rec.Body.String())
		}
		for _, saw := range [][]string{a.sawValidate, a.sawApply, b.sawValidate, b.sawApply} {
			if !slices.Equal(saw, []string{org}) {
				t.Fatalf("owner was told %q, want %q", saw, org)
			}
		}
	})
	t.Run("forwards nothing for an app that sends nothing", func(t *testing.T) {
		a, b := newOrganizationOwner(t), newOrganizationOwner(t)
		upload(t, a, b, org, "", bothOps)
		for _, saw := range [][]string{a.sawValidate, a.sawApply, b.sawValidate, b.sawApply} {
			if !slices.Equal(saw, []string{""}) {
				t.Fatalf("owner was told %q, want nothing", saw)
			}
		}
	})
	t.Run("relays a mismatch from a later validate and applies nothing", func(t *testing.T) {
		a, b := newOrganizationOwner(t), newOrganizationOwner(t)
		b.validate = http.StatusConflict
		rec := upload(t, a, b, org, org, bothOps)
		if rec.Code != http.StatusConflict || rec.Body.String() != b.body {
			t.Fatalf("answer = %d %s, want the owner's 409", rec.Code, rec.Body.String())
		}
		if len(a.sawApply)+len(b.sawApply) != 0 {
			t.Fatalf("applied %v %v, want none", a.sawApply, b.sawApply)
		}
	})
	for name, set := range map[string]func(o *organizationOwner){
		"validate": func(o *organizationOwner) { o.validate = http.StatusConflict },
		"apply":    func(o *organizationOwner) { o.apply = http.StatusConflict },
	} {
		for _, ops := range []string{apiaryOp, bothOps} {
			t.Run("relays a mismatch from "+name, func(t *testing.T) {
				a, b := newOrganizationOwner(t), newOrganizationOwner(t)
				set(a)
				if rec := upload(t, a, b, org, org, ops); rec.Code != http.StatusConflict {
					t.Fatalf("answer = %d %s, want 409", rec.Code, rec.Body.String())
				}
			})
			t.Run("another 409 from "+name+" stays a 502", func(t *testing.T) {
				a, b := newOrganizationOwner(t), newOrganizationOwner(t)
				set(a)
				a.body = `{"title":"Conflict","status":409,"code":"resource.conflict"}`
				if rec := upload(t, a, b, org, org, ops); rec.Code != http.StatusBadGateway {
					t.Fatalf("answer = %d %s, want 502", rec.Code, rec.Body.String())
				}
			})
		}
	}
}
