// Command todos is the owning service of todo records (#50, EPIC-05 M5,
// FR-TD-1, FR-TEN-2, FR-HIS-1). It owns the `todos.todos`,
// `todos.sync_conflict_log` and `todos.audit_log` tables: the client-facing
// REST create/edit/complete/reopen/delete routes (api/write.go) and the
// internal sync validate/apply endpoints (api/sync.go) the write-back
// coordinator (services/sync) calls so an offline todo change reconciles on
// sync (FR-OF-1). Both write paths verify a client-supplied assignee_id
// belongs to an ACTIVE member of the caller's organization via the
// organizations service itself (api/members_client.go) before writing
// anything — todos has no database access to the organizations schema
// (ownership rule 1). List/filter UI (#53) is explicitly out of scope.
// Wiring follows services/activities/main.go (itself following
// services/servicetemplate/example/main.go).
//
// #51 (FR-TD-1) adds the optional apiary_id field: a todo may be associated
// with a specific apiary, or left as a general, org-level todo. Both write
// paths verify a client-supplied apiary_id belongs to the caller's
// organization via the apiaries service itself (api/apiaries_client.go)
// before writing anything, mirroring the assignee_id guard above and
// activities' own apiary_id guard.
package main

import (
	"context"
	"fmt"
	"log/slog"
	"net/http"
	"os"

	"github.com/TiagoJVO/beekeepingit/services/servicetemplate"
	"github.com/TiagoJVO/beekeepingit/services/servicetemplate/authn"
	"github.com/TiagoJVO/beekeepingit/services/servicetemplate/config"
	"github.com/TiagoJVO/beekeepingit/services/servicetemplate/health"
	"github.com/TiagoJVO/beekeepingit/services/servicetemplate/logging"
	"github.com/TiagoJVO/beekeepingit/services/servicetemplate/otelboot"
	"github.com/TiagoJVO/beekeepingit/services/shared/dbaccess"
	"github.com/TiagoJVO/beekeepingit/services/todos/api"
)

func main() {
	ctx := context.Background()

	// "migrate" runs the deploy-time migration admin process and exits; with
	// no argument the binary serves (#541, 12-factor XII). DDL never happens
	// on the serving path any more — see migrate.go for why.
	if len(os.Args) > 1 && os.Args[1] == "migrate" {
		if err := runMigrate(ctx); err != nil {
			slog.Error("fatal", slog.Any("error", err))
			os.Exit(1)
		}
		return
	}

	// "purge" is the nightly purge of deleted organizations (#506): purge.go.
	if len(os.Args) > 1 && os.Args[1] == "purge" {
		if err := runPurge(ctx); err != nil {
			slog.Error("fatal", slog.Any("error", err))
			os.Exit(1)
		}
		return
	}

	if err := run(ctx); err != nil {
		slog.Error("fatal", slog.Any("error", err))
		os.Exit(1)
	}
}

func run(ctx context.Context) error {
	cfg, err := config.Load()
	if err != nil {
		return fmt.Errorf("load config: %w", err)
	}

	identityURL := os.Getenv("INTERNAL_IDENTITY_URL")
	organizationsURL := os.Getenv("INTERNAL_ORGANIZATIONS_URL")
	apiariesURL := os.Getenv("INTERNAL_APIARIES_URL")
	if identityURL == "" || organizationsURL == "" || apiariesURL == "" {
		return fmt.Errorf("config: INTERNAL_IDENTITY_URL, INTERNAL_ORGANIZATIONS_URL and INTERNAL_APIARIES_URL are required")
	}
	memberVerifier, err := api.NewMemberVerifier(organizationsURL, nil)
	if err != nil {
		return fmt.Errorf("build member verifier: %w", err)
	}
	// apiaryVerifier (#51) closes the "may be associated with a specific
	// apiary" cross-org IDOR gap the same way memberVerifier already closes
	// it for assignee_id — see api/apiaries_client.go's package doc for the
	// full rationale.
	apiaryVerifier, err := api.NewApiaryVerifier(apiariesURL, nil)
	if err != nil {
		return fmt.Errorf("build apiary verifier: %w", err)
	}

	providers, err := otelboot.Bootstrap(ctx, otelboot.Config{
		ServiceName:       cfg.ServiceName,
		ServiceNamespace:  "beekeepingit",
		CollectorEndpoint: cfg.OTelEndpoint,
		Insecure:          true,
	})
	if err != nil {
		return fmt.Errorf("bootstrap otel: %w", err)
	}

	logger := logging.NewLogger(cfg, providers.LoggerProvider)
	slog.SetDefault(logger)
	pool, err := dbaccess.Connect(ctx, cfg.DB)
	if err != nil {
		return fmt.Errorf("connect db: %w", err)
	}
	defer pool.Close()

	authnMW, err := authn.NewMiddleware(ctx, authn.Config{
		IssuerURL:    cfg.OIDCIssuerURL,
		Audience:     cfg.OIDCAudience,
		DiscoveryURL: cfg.OIDCDiscoveryURL,
	})
	if err != nil {
		return fmt.Errorf("build authn middleware: %w", err)
	}
	orgMW, err := authn.NewOrgResolver(authn.ResolveConfig{
		IdentityBaseURL:      identityURL,
		OrganizationsBaseURL: organizationsURL,
	})
	if err != nil {
		return fmt.Errorf("build org resolver: %w", err)
	}
	// Todos are shared by both membership roles (FR-TEN-2: "shared across
	// all org members"; D-23: assignment is not an access boundary) — no
	// admin-only todo operation exists in v1, mirroring activities/main.go's
	// own rationale for keeping RequireRole as real enforcement, not a no-op.
	roleMW := authn.RequireRole("admin", "user")
	scoped := func(h http.Handler) http.Handler { return authnMW(orgMW(roleMW(h))) }

	checks := health.NewRegistry()
	checks.Register("db", func(ctx context.Context) error { return pool.Ping(ctx) })

	srv, err := servicetemplate.New(cfg, providers, logger, checks)
	if err != nil {
		return fmt.Errorf("build server: %w", err)
	}
	srv.Mount("/v1/todos", scoped(api.Router(pool, memberVerifier, apiaryVerifier)))
	srv.Mount("/internal/sync", scoped(api.InternalSyncRouter(pool, memberVerifier, apiaryVerifier)))

	return srv.Run(ctx)
}
