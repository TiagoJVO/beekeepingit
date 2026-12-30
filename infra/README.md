# Infrastructure

The single-cluster Kubernetes platform (`NFR-ARC-3`) and the Helm umbrella chart that deploys
it (`NFR-ARC-1`, `D-1`). See [`docs/architecture/platform.md`](../docs/architecture/platform.md)
for the as-built design; intent/decisions live in
[`requirements/decisions.md`](../requirements/decisions.md) and
[`requirements/tech-stack.md`](../requirements/tech-stack.md).

## Quickstart

A single command brings up the whole local dev environment (`#22`, `NFR-ARC-2`/`NFR-ARC-3`) —
Postgres+PostGIS, Authentik, PowerSync, MinIO, and the gateway/ingress — and another tears it down:

```sh
infra/cluster/dev-up.sh    # idempotent: safe to re-run against an already-provisioned cluster
infra/cluster/dev-down.sh  # uninstalls the releases, then deletes the k3d cluster
```

Requires `k3d`, `kubectl`, `helm`, `flux`, and `flock` on `PATH`. On Windows, run these from the
WSL2 environment (see the local-dev-environment notes) — the scripts are plain POSIX `bash`.

`dev-up.sh` does NOT bootstrap GitOps (apply the `beekeepingit-gitops` repo's `clusters/dev/`, the
one-time wiring that makes Flux auto-sync from `main`) — that would deploy the umbrella chart from
`main`, ignoring whatever's checked out locally, the opposite of what a pre-merge dev/test loop
needs. It also skips the observability stack (`#87`) — not one of `#22`'s components, and its
HelmRelease depends on that same bootstrap `GitRepository`. The Flux manifests live in the separate
[`beekeepingit-gitops`](https://github.com/TiagoJVO/beekeepingit-gitops) repo now (D-27/ADR-0018);
see its README for the post-merge bootstrap step.

### Step-by-step (what `dev-up.sh`/`dev-down.sh` actually do)

Every command that reaches the cluster names the local context, `k3d-beekeeping`, so it cannot act on
another cluster that happens to be active (`#914`). `scripts/test-local-kube-context.sh` (part of
`task lint`) checks this for the scripts.

```sh
# 1. Bring up the local cluster (k3d, idempotent) — also installs/upgrades the
#    CloudNativePG operator, a cluster-scoped prerequisite for the `postgres`
#    subchart (see charts/postgres/Chart.yaml and ADR-0010)
infra/cluster/up.sh

# 2. Install/upgrade the Flux controllers (idempotent) — authentik/minio below are
#    Flux HelmReleases, so this is a real prerequisite, not optional. Base
#    controllers only: Flux is read-only (D-27/ADR-0018 dropped image-automation).
flux --context k3d-beekeeping install

# 3. Fetch chart dependencies (local + vendored third-party, see the chart's README) —
#    re-run after cloning, after changing a dependency version, AND after editing any
#    local subchart's templates/values (helm installs the packaged charts/*.tgz
#    snapshot under this dir, not the live source — a stale snapshot silently
#    installs old content otherwise).
helm dependency build infra/helm/beekeepingit

# 4. Install (or upgrade) the platform. Deliberately no `--wait`: PowerSync can't
#    pass its readiness probe until the postgres subchart's schema-grants Job (a
#    post-install hook, since the `powersync` role doesn't exist yet at install
#    time) has granted it access to `powersync_storage` — and Helm only runs
#    post-install hooks *after* `--wait` is satisfied for the main resources, so
#    waiting here would deadlock PowerSync against its own grant.
#
#    The post-install/post-upgrade hooks run in this order (ADR-0023/#541,
#    ADR-0024/#545):
#      0. schema-grants     the powersync database grant FIRST, then schema
#                           USAGE/CREATE for each `<schema>_migrator` and USAGE
#                           (CREATE revoked) for each `<schema>_svc`
#      1. migrator-adopt    OFF by default — the one-off #545 ownership
#                           transition, one Job per schema. See "Transitioning
#                           an existing cluster" below
#      2. <service>-migrate one Job per DB-backed service, running that service's
#                           migrations as its own `<schema>_migrator`
#      3. table-grants      one Job per schema, as that schema's migrator: table
#                           DML grants, history-table and goose-ledger REVOKEs
#      4. authentik-db-grants  who may connect to Authentik's own database (#92), where
#                           `global.authentikCnpgCluster` is on, as in dev
#    Weight 0 is deliberately kept independent of migrations: it is what unblocks
#    PowerSync (see step 7), so a slow or stuck migration must never stall it.
infra/cluster/with-lock.sh helm --kube-context k3d-beekeeping upgrade --install beekeepingit infra/helm/beekeepingit \
  -f infra/helm/beekeepingit/environments/dev.yaml \
  --namespace beekeepingit-dev --create-namespace

# 5. Wait for postgres explicitly instead (see step 4's note). `dev-up.sh`'s
#    actual `wait_for_pod` helper polls until a matching pod exists before this
#    call — `kubectl wait` errors immediately ("no matching resources found")
#    rather than waiting, if the Deployment/StatefulSet/HelmRelease that owns
#    the pod hasn't created it yet:
kubectl --context k3d-beekeeping -n beekeepingit-dev wait --for=condition=ready pod \
  -l cnpg.io/cluster=beekeepingit-postgres --timeout=180s

# 6. Authentik/MinIO are separate Flux HelmReleases (ADR-0012/ADR-0016), not part
#    of the umbrella release above, and their manifests live in the beekeepingit-gitops
#    repo now (D-27/ADR-0018). dev-up.sh resolves a checkout via gitops-dir.sh (a
#    shallow clone, or a BEEKEEPINGIT_GITOPS_DIR override); apply them directly for
#    local-only testing. Their `dependsOn: [beekeepingit]` targets a HelmRelease
#    *object* that only exists once bootstrapped, so strip it for this direct-apply
#    path (committed files untouched) — step 4's install already guarantees what
#    dependsOn was protecting (the config/Postgres Secrets + blueprint ConfigMap
#    these reference are created synchronously when the release's resources are
#    applied, independent of `--wait`):
gitops_dir="$(infra/cluster/gitops-dir.sh)"
#    Authentik's chart and image version are not the gitops pin but the `appVersion` of
#    charts/authentik (authentik-release.sh), as in CI.
infra/cluster/authentik-release.sh manifest "$gitops_dir/apps/dev/authentik-helmrelease.yaml" \
  | infra/cluster/with-lock.sh kubectl --context k3d-beekeeping apply -f -
sed '/^  dependsOn:$/,+1d' "$gitops_dir/apps/dev/minio-helmrelease.yaml" \
  | infra/cluster/with-lock.sh kubectl --context k3d-beekeeping apply -f -

# 7. Wait for the PowerSync rollout (now unblocked by the schema-grants hook above)
kubectl --context k3d-beekeeping -n beekeepingit-dev rollout status deployment/beekeepingit-powersync --timeout=180s

# 8. Wait for Authentik/MinIO (see step 5's note on the pod-exists-first race), then
#    smoke-test the backing services (Postgres/PostGIS; #84). Authentik and its database
#    take a few minutes to boot (bootstrap migrations + blueprint apply), so
#    allow more time. MinIO's vendored chart predates the app.kubernetes.io/* label
#    convention — it only sets the legacy app=minio,release=<release-name> labels.
kubectl --context k3d-beekeeping -n beekeepingit-dev wait --for=condition=ready pod -l app.kubernetes.io/instance=authentik --timeout=420s
kubectl --context k3d-beekeeping -n beekeepingit-dev rollout status deployment/authentik-server --timeout=420s
kubectl --context k3d-beekeeping -n beekeepingit-dev rollout status deployment/authentik-worker --timeout=420s
infra/cluster/authentik-release.sh check --context k3d-beekeeping -n beekeepingit-dev
kubectl --context k3d-beekeeping -n beekeepingit-dev wait --for=condition=ready pod -l app=minio,release=minio --timeout=180s
helm --kube-context k3d-beekeeping test beekeepingit --namespace beekeepingit-dev

# 9. Tear down
infra/cluster/with-lock.sh kubectl --context k3d-beekeeping delete --ignore-not-found \
  -f "$gitops_dir/apps/dev/authentik-helmrelease.yaml" \
  -f "$gitops_dir/apps/dev/minio-helmrelease.yaml"
infra/cluster/with-lock.sh helm --kube-context k3d-beekeeping uninstall beekeepingit --namespace beekeepingit-dev
infra/cluster/down.sh
```

## Verify the environment

Each of `#22`'s acceptance checks, in one place (all assume `dev-up.sh` finished successfully):

```sh
# PostGIS is enabled (helm test already runs this; shown here standalone)
kubectl -n beekeepingit-dev exec beekeepingit-postgres-1 -- \
  psql -U postgres -d beekeepingit -c "SELECT postgis_version();"

# Authentik: seeded OIDC provider's discovery doc reachable through the gateway on
# the dedicated auth host (add app.beekeepingit.local, auth.beekeepingit.local AND
# admin.beekeepingit.local — the admin app's host, #449 — to /etc/hosts pointing at
# 127.0.0.1, or use --resolve like this). The issuer is
# https://auth.beekeepingit.local:8443/application/o/beekeepingit/ (oidc-integration.md §6).
curl -sk --resolve auth.beekeepingit.local:8443:127.0.0.1 \
  https://auth.beekeepingit.local:8443/application/o/beekeepingit/.well-known/openid-configuration

# MinIO: reachable via an S3-compatible client (health endpoint shown here; `mc`/`aws s3`
# work the same way once port-forwarded)
kubectl -n beekeepingit-dev port-forward svc/minio 9000:9000 &
curl -s -o /dev/null -w '%{http_code}\n' http://127.0.0.1:9000/minio/health/live

# PowerSync: pod healthy, replication + storage connected, no JWKS-fetch errors
kubectl -n beekeepingit-dev get pods -l app.kubernetes.io/name=powersync
kubectl -n beekeepingit-dev logs -l app.kubernetes.io/name=powersync --tail=50

# Gateway: routes to backend services on three hosts (ADR-0016, #449) — the auth host
# to Authentik (the curl above exercises this), the app host to the PWA + Go APIs
# (/v1/*) + PowerSync (/sync-stream), and the admin host to the React admin app.
# The admin app is cross-origin from the app-host API, so the Go services answer its
# browser CORS (Access-Control-Expose-Headers: ETag) via the servicetemplate CORS
# middleware — origins set per environment (global.adminOrigin).
```

PowerSync's real org-scoped Sync Rules + the `sync`-service JWKS connector landed with
`#23`/`#106` (the `#22` placeholder sync-config + OIDC-JWKS stopgap are gone).

## Database roles

Two login roles per schema (`D-6`, [ADR-0024](../docs/adr/0024-per-schema-migrator-roles.md)),
plus the database owner. Credentials are generated in-cluster
(`charts/postgres/templates/secrets.yaml`) and never leave it.

| Role                | Owns                            | Held by                     | May                                                                           |
| ------------------- | ------------------------------- | --------------------------- | ----------------------------------------------------------------------------- |
| `<schema>_migrator` | every relation in `<schema>`    | that service's migrate Job  | `USAGE, CREATE` on its own schema; full DDL/DML on what it owns               |
| `<schema>_svc`      | nothing                         | that service's running pods | `USAGE` on its own schema; DML on domain tables; `INSERT`/`SELECT` on history |
| `beekeepingit`      | the databases and all 7 schemas | `schema-grants`, adopt Job  | `GRANT ... ON SCHEMA`; **no** access to tables it does not own                |

Each of these roles, and `powersync`, also holds its own `CONNECT` on the database: operators from
CloudNativePG 1.31 on do not give it to every role on a new database (`#890`).

Neither per-schema role is a member of anything, in either direction — that is the isolation, and
`services/shared/dbaccess/migrator_isolation_test.go` fails if a membership reappears.

### Transitioning an existing cluster (#545)

**A fresh install needs none of this.** The migrate Job creates every table as
`<schema>_migrator` from the first release, so the adopt Jobs would be seven no-ops. This is only
for a cluster (i.e. staging) that already deployed #541, where `beekeepingit` owns everything.

**Prerequisite: the cluster must already be running #541's release.** Flipping the flag swaps
`beekeepingit`'s `<schema>_svc` memberships for the migrator ones, so any relation still owned by
`<schema>_svc` — the pre-#541 layout — becomes unreachable. The adopt Job checks for this first and
fails the release naming the offending relations rather than emitting a bare `must be owner of
table`; if you see that error, deploy #541's release first and retry.

Run the transition release **once** with the flag on, then turn it off again:

```sh
# 1. Transition release. Renders the adopt Jobs (hook weight 1) and gives
#    beekeepingit temporary membership in every <schema>_migrator.
helm upgrade --install beekeepingit infra/helm/beekeepingit \
  -f infra/helm/beekeepingit/environments/staging.yaml \
  --namespace beekeepingit-staging \
  --set postgres.migratorTransition.enabled=true

# 2. Verify: every relation in every schema is owned by its own migrator, and
#    no beekeepingit-scoped default privileges are left behind.
kubectl -n beekeepingit-staging exec beekeepingit-postgres-1 -- psql -U postgres -d beekeepingit -c "
  SELECT n.nspname, count(*) FILTER (WHERE pg_get_userbyid(c.relowner) <> n.nspname || '_migrator') AS not_yet_moved
    FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
   WHERE c.relkind IN ('r','p','S','v','m','f')
     AND n.nspname NOT IN ('pg_catalog','information_schema','public')
   GROUP BY n.nspname ORDER BY 1;"
kubectl -n beekeepingit-staging exec beekeepingit-postgres-1 -- psql -U postgres -d beekeepingit -c "
  SELECT count(*) AS beekeepingit_scoped_default_acls
    FROM pg_default_acl WHERE defaclrole = 'beekeepingit'::regrole;"

# 3. Turn it off. This is not optional tidying: while it is on, beekeepingit is
#    a member of all seven migrator roles, which is the cross-schema bridge the
#    change exists to remove. CNPG's role reconciler issues the REVOKEs itself
#    once the memberships leave cluster.yaml — no manual step.
helm upgrade beekeepingit infra/helm/beekeepingit \
  -f infra/helm/beekeepingit/environments/staging.yaml \
  --namespace beekeepingit-staging
```

**`helm rollback` does not work across this change.** The pre-#545 `table-grants` Job connects as
`beekeepingit` and issues `GRANT ... ON ALL TABLES`, which a non-owner cannot do once ownership has
moved — so the rollback release's weight-3 hook fails. Recovery is forward-only, or a reverse adopt
run by hand. The reverse SQL, per schema, as a **superuser** (`beekeepingit` cannot do it alone
once the memberships are gone — it is not a member of the migrator roles in steady state):

```sql
-- Reverse adopt for one schema. Substitute <schema>; run one schema at a time,
-- and keep the whole thing in ONE transaction for the same reason the forward
-- Job does: serving pods hold live <schema>_svc connections throughout.
BEGIN;
DO $do$
DECLARE r record;
BEGIN
  FOR r IN
    SELECT c.oid::regclass AS ident, c.relkind
      FROM pg_class c
     WHERE c.relnamespace = '<schema>'::regnamespace
       AND c.relkind IN ('r','p','S','v','m','f')
       AND c.relowner <> 'beekeepingit'::regrole
     ORDER BY CASE c.relkind WHEN 'r' THEN 1 WHEN 'p' THEN 1 WHEN 'f' THEN 2
                             WHEN 'S' THEN 3 WHEN 'v' THEN 4 ELSE 5 END
  LOOP
    EXECUTE format('ALTER %s %s OWNER TO beekeepingit',
                   CASE r.relkind WHEN 'r' THEN 'TABLE' WHEN 'p' THEN 'TABLE'
                                  WHEN 'f' THEN 'FOREIGN TABLE' WHEN 'S' THEN 'SEQUENCE'
                                  WHEN 'v' THEN 'VIEW' WHEN 'm' THEN 'MATERIALIZED VIEW' END,
                   r.ident);
  END LOOP;
END
$do$;
ALTER DEFAULT PRIVILEGES FOR ROLE <schema>_migrator IN SCHEMA <schema> REVOKE ALL ON TABLES FROM <schema>_svc;
ALTER DEFAULT PRIVILEGES FOR ROLE <schema>_migrator IN SCHEMA <schema> REVOKE ALL ON SEQUENCES FROM <schema>_svc;
REVOKE ALL ON ALL TABLES IN SCHEMA <schema> FROM <schema>_svc;
REVOKE ALL ON ALL SEQUENCES IN SCHEMA <schema> FROM <schema>_svc;
SET LOCAL ROLE beekeepingit;
GRANT SELECT, INSERT, UPDATE, DELETE ON ALL TABLES IN SCHEMA <schema> TO <schema>_svc;
GRANT USAGE, SELECT ON ALL SEQUENCES IN SCHEMA <schema> TO <schema>_svc;
ALTER DEFAULT PRIVILEGES FOR ROLE beekeepingit IN SCHEMA <schema> GRANT SELECT, INSERT, UPDATE, DELETE ON TABLES TO <schema>_svc;
ALTER DEFAULT PRIVILEGES FOR ROLE beekeepingit IN SCHEMA <schema> GRANT USAGE, SELECT ON SEQUENCES TO <schema>_svc;
REVOKE UPDATE, DELETE, TRUNCATE ON <schema>.audit_log FROM <schema>_svc;
REVOKE UPDATE, DELETE, TRUNCATE ON <schema>.sync_conflict_log FROM <schema>_svc;
COMMIT;
```

Note this restores the **pre-#545** ACL, full-DML defaults included — it is a recovery path back to
a known-good older release, not a state anything should be left in.

## Sharing the local cluster across concurrent sessions

The local `beekeeping` k3d cluster is one shared, mutable resource — if two sessions (e.g. two
concurrent Claude Code agents in different git worktrees) run `infra/cluster/up.sh`/`down.sh` or
`helm install/upgrade/uninstall` against it at the same time, they can race: one tearing down the
cluster (or a release) while the other is mid-operation, causing exactly the kind of node/pod
churn that looks like environment flakiness but is actually a collision.

`up.sh`/`down.sh` take a `flock`-based lock on `/tmp/k3d-beekeeping.lock` themselves, so they
serialize automatically against each other (from any worktree — the lock is keyed by the cluster
name, not by path, since different worktrees are different directories on disk but the same
lockfile path is shared across all of them within one WSL2 instance). For anything else that
mutates the cluster — `helm install`/`upgrade`/`uninstall`, ad-hoc `kubectl apply` — wrap it with
[`infra/cluster/with-lock.sh`](cluster/with-lock.sh), which takes the same lock:

```sh
infra/cluster/with-lock.sh helm --kube-context k3d-beekeeping install beekeepingit infra/helm/beekeepingit -f ...
```

Read-only commands (`kubectl get`, `helm test`, `helm lint`/`template`) don't need the lock.

This is a **local-dev-only** convention — it has no bearing on CI. Live-cluster CI does exist
(`.github/workflows/helm-e2e.yml`, `#154`, which even runs `up.sh`/`down.sh` themselves), but each
GitHub-hosted runner is a fresh, isolated machine that shares no filesystem with this one or with
other concurrent runs, so the `flock` serialization simply no-ops there — the lock protects the one
shared local cluster, and CI has no such shared resource to protect.

## Secrets & remote cluster operations

**In-cluster secrets provision themselves.** Every secret the platform needs at runtime —
per-service Postgres credentials, PowerSync credentials, Authentik's secret key/bootstrap
identity/DB password, MinIO root credentials — is generated _inside_ the cluster by the umbrella
chart (Helm `lookup` + `randAlphaNum`, preserved across upgrades; `NFR-SEC`). They are never
stored in git, GitHub, or on disk, and no bring-up script needs to supply them. The one
out-of-band exception is `beekeepingit-authentik-email-credentials` (the email relay's login,
#361), which `scaleway-up.sh` creates when the variables below are set
([Outbound email](#outbound-email-417)); the Google, platform-operator and database-backup Secrets
follow the same pattern. With backups on or stored, `up` refuses to create an empty database
([Database backups and restore](../docs/operations/backups.md)).

**External credentials are plain environment variables, sourced from two places:**

- **Local runs**: `infra/cluster/.env` (gitignored), loaded by every `infra/cluster` script via
  `env.sh` — copy [`.env.example`](cluster/.env.example) and fill in what you need. Values already
  exported in your shell win over the file.
- **GitHub Actions**: the same variable names, injected from GitHub secrets/variables by
  [`cluster-ops.yml`](../.github/workflows/cluster-ops.yml). GitHub secrets are **write-only** — a
  local run cannot read them back — which is why the `.env` file exists at all. Treat GitHub as
  the canonical store; the `.env` file is a local working copy.

| Name                                                            | Kind                     | Used for                                                                                                                                                                        |
| --------------------------------------------------------------- | ------------------------ | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `SCW_ACCESS_KEY` / `SCW_SECRET_KEY`                             | environment secret       | Scaleway API auth (`scaleway-up.sh`/`scaleway-down.sh`)                                                                                                                         |
| `SCW_DEFAULT_PROJECT_ID` / `SCW_DEFAULT_ORGANIZATION_ID`        | environment secret       | Scaleway project/org scoping                                                                                                                                                    |
| `CF_API_TOKEN` / `CF_ZONE_ID`                                   | environment secret       | Cloudflare dynamic DNS: A records pushed on bring-up, removed on pause/destroy (optional)                                                                                       |
| `AUTHENTIK_EMAIL_USERNAME` / `AUTHENTIK_EMAIL_PASSWORD`         | environment secret       | out-of-band email relay Secret (#361, #417)                                                                                                                                     |
| `AUTHENTIK_GOOGLE_CLIENT_ID` / `AUTHENTIK_GOOGLE_CLIENT_SECRET` | environment secret       | out-of-band Google federation Secret (optional, #363/#364)                                                                                                                      |
| `PLATFORM_OPERATOR_EMAIL` / `PLATFORM_OPERATOR_PASSWORD`        | environment secret       | first credentials of the platform operator (optional, #899; generated when unset)                                                                                               |
| `BACKUP_{APP,AUTHENTIK}_{ACCESS_KEY,SECRET_KEY,SSE_KEY}`        | environment secret       | a storage key and an encryption key per database, in two cluster Secrets (optional, #92, #1035; set by `scw-backup-setup.sh`; only `up` gets them)                              |
| `APP_HOST` / `AUTH_HOST` / `ADMIN_HOST`                         | environment **variable** | per-environment public hostnames, scoped to each gate environment — `ADMIN_HOST` is **optional** (unset skips the admin host's A record; #556)                                  |
| `TRAEFIK_PROXY_PROTOCOL`                                        | environment **variable** | optional; the Load Balancer passes real client addresses to Traefik unless this is `false`; `gateway.authRateLimits` needs them (#416, #882, `docs/architecture/auth.md` §8.21) |

Store the secrets **scoped to the gate environments** (`staging-gate`/`production-gate`), not
repo-wide: the workflow's `run` job carries the gate environment, so environment secrets resolve
first — and the ungated staging path then never holds prod-capable credentials. Ideally issue a
separate, IAM-restricted Scaleway API key per environment. (Repo-level secrets also work as a
single-maintainer fallback, at the cost of that separation.) Create them once (manual — an agent
must not handle the values):

```sh
gh secret set SCW_ACCESS_KEY --env staging-gate    # paste when prompted; repeat for the others
gh variable set APP_HOST --env staging-gate --body beekeepingit-rc.melargil.pt
gh variable set AUTH_HOST --env staging-gate --body auth.beekeepingit-rc.melargil.pt
gh variable set ADMIN_HOST --env staging-gate --body admin.beekeepingit-rc.melargil.pt
```

(The `staging-gate`/`production-gate` environments are D-27's release-approval gates; create one
under _Settings → Environments_ first if it doesn't exist yet.)

Setting `ADMIN_HOST` **creates nothing on its own** — the A record is pushed by the next
`cluster-ops` `up`/`scale-up` run (look for `cloudflare: A admin.… -> <ip>` in the job log). Wait
for that before adding `gateway.adminHost`/`global.adminOrigin` to the deployed gitops values:
naming a host that has no A record turns the ACME order's `rejectedIdentifier` rejection into a
failed HTTP-01 challenge, and one failed authorization invalidates the whole multi-SAN order —
the app and auth certificates go down with it (#556, ADR-0020).

**Adding another external credential** takes four coordinated edits: a guarded block in
[`scaleway-up.sh`](cluster/scaleway-up.sh) that creates the Secret, the `run` job's `env:` in
[`cluster-ops.yml`](../.github/workflows/cluster-ops.yml), a commented entry in
[`.env.example`](cluster/.env.example), and a row in the table above. The two optional pairs listed
there are this same shape twice — copy either.

**Three of those four fail silently**, which is the reason this is written down at all. Miss the
script block and no Secret is created; miss the workflow env and every CI run takes the script's
"not set — skipping" path; miss `.env.example` and a local run has no way to discover the variable
exists. Only the table row is merely documentation.

**What the absence then does is per-consumer** — the two existing pairs differ, so check yours.
Google's entries in the
[Authentik blueprint](helm/beekeepingit/charts/authentik/files/beekeepingit.blueprint.yaml) carry
`conditions:`, which the importer evaluates before the model resolves, so the entries are skipped
outright: a deliberate clean no-op — the deployment stays green and the button simply never
appears. The SMTP pair is gated a layer further out instead, by a Helm `if` on the config Secret's
keys (and on TLS being on, #417); the blueprint's email-verification stage itself is unconditional, so it still runs and still
tries to send — just unauthenticated against the configured relay. Silent either way, but only the
first is a feature quietly not appearing.

Name the pair `<CONSUMER>_<PURPOSE>` (`AUTHENTIK_EMAIL_*`, `AUTHENTIK_GOOGLE_*`) and scope it to the
gate environments as above, never repo-wide. Compose the Secret with `--from-file` plus process
substitution of the `printf` **builtin**, never `--from-literal` — that would put the value in argv,
where `ps` / `/proc/*/cmdline` expose it. The Secret's **key** names are a contract with the chart
template that `lookup`s them (e.g.
[`charts/authentik/templates/config-secret.yaml`](helm/beekeepingit/charts/authentik/templates/config-secret.yaml)),
not free-form.

**Branded email templates are mounted by the external HelmRelease (#648, #858).** The same
chart-renders-it / external-release-consumes-it split as the blueprint ConfigMap: this chart renders
`beekeepingit-authentik-email-templates` (the BeekeepingIT-branded mails of `files/email/`) and
sets `AUTHENTIK_EMAIL__TEMPLATE_DIR=/templates`, and `beekeepingit-gitops`'s
`apps/<env>/authentik-helmrelease.yaml` mounts that ConfigMap under the upstream chart's
`global.volumes` / `global.volumeMounts`, which reach **both** the server and the worker (the worker
sends, the server previews). A release that changes a mail needs a restart of both
([auth.md §8.20](../docs/architecture/auth.md)).

The `mountPath` is **`/templates/email`**, one directory below `templateDir`: a ConfigMap key cannot
contain `/`, and Django resolves the template by the name the email stage asks for,
`email/account_confirmation.html`. Mounting the whole ConfigMap a level deeper puts every flat key at
`email/<key>` with no `items:`/`path:` list to keep in sync across the two repos — a second template
ships by dropping a file in `charts/authentik/files/email/`. Two things not to change without reading
[`docs/architecture/auth.md` §8.19](../docs/architecture/auth.md): `templateDir` is a cross-repo
contract (pinned by `scripts/check-authentik-brand-posture.sh`), and the mount must not become
`subPath:` (a subPath mount never receives ConfigMap updates) or move up to `/templates` (that
directory is Django's search path for _every_ template, not just email).

The failure direction is deliberate: with nothing mounted, Authentik's own template renders —
unbranded mail, never no mail. That is why the branding was safe to ship ahead of the mount, and also
why a wrong mount does not announce itself. Verify with a captured mail in the Mailpit sink, not with
a running pod.

**The tab icon is mounted the same way (#859).** This chart renders `beekeepingit-authentik-media`
(`favicon.png`), and each `apps/<env>/authentik-helmrelease.yaml` mounts it, `optional: true`, at
`/media/public/beekeepingit`. Without the mount sign-in works and the tab shows no icon of ours. See
[`docs/architecture/auth.md` §8.20](../docs/architecture/auth.md).

**On-demand runs from GitHub**: the [`cluster-ops.yml`](../.github/workflows/cluster-ops.yml)
`workflow_dispatch` workflow runs one of the four scripts below with those secrets — pick
`environment` (staging/prod) and `action` (up/down/scale-down/scale-up) in the Actions tab. Staging
runs immediately; prod waits for `production-gate`'s required reviewer on **every** action; `down`
additionally requires typing the exact cluster name into the `confirm` input, since it permanently
deletes a real, billed cluster. Workflow runs for the same environment do not overlap (#903): a second
one waits, a third replaces the one waiting (even if it then fails validation), and a prod run
awaiting approval holds the slot. Scripts run locally are not covered. Note the D-26 scope guard: bringing up the prod _cluster_ is fine
(it holds no user data), but deployments stay staging-grade until DR (`D-40`) and GDPR
export/erasure (#90) land.

### Pausing and resuming an environment without losing data (#539)

Tearing an environment down with `scaleway-down.sh` is a **permanent, destructive** operation — it
deletes the cluster, its node pool, its block-storage volumes, and its Load Balancers
(`with-additional-resources=true`), so a subsequent `scaleway-up.sh` always starts from a genuinely
empty state (`bootstrap.initdb`, fresh Authentik/MinIO). That's the right tool when you actually
want to throw an environment away, but it's the wrong default for "I'm done for today, stop the
meter until tomorrow" — routinely destroying and re-provisioning an environment for that is not a
restart, it's a repeated data-loss event.

**`scaleway-scale-down.sh`/`scaleway-scale-up.sh` are the routine pause/resume pair instead.**
Rather than deleting the cluster, `scale-down` deletes the environment's LoadBalancer-type
Service(s) (so Scaleway's cloud-controller-manager cleanly deprovisions the billed Load Balancer
behind them through its own reconciliation, instead of the script calling the Scaleway API directly
against a Service the CCM still believes it owns) and deletes the node pool — confirmed live that
Scaleway rejects scaling a non-autoscaling pool's size to 0 directly, so the pool object itself has
to go, not just resize to empty. The **cluster itself — its control plane, its etcd, and therefore
every `PersistentVolumeClaim`, `PersistentVolume`, and the CNPG `Cluster` custom resource — stays
alive**, since a pool is pure compute. `scale-up` creates a fresh pool (or scales an existing one,
if a prior scale-down was interrupted before deleting it) and reinstalls the cluster-scoped
prerequisites that lived on the deleted nodes (CNPG operator, Traefik — which provisions a fresh
Load Balancer — cert-manager, Flux); CNPG Postgres, Authentik, and MinIO reschedule onto the new
nodes and reattach their already-`Bound` PVCs through completely standard Kubernetes CSI semantics.
**There is no volume-reattachment logic anywhere in this design, because nothing is ever detached
from the cluster's object model** — only from its compute. `scale-up` fails with a clear error
(rather than silently creating a new cluster) if the target cluster doesn't exist at all — it
resumes a paused environment, it doesn't create one.

This works because Kapsule's control plane is **free on the default "Mutualized" tier, independent
of node count** (confirmed on Scaleway's pricing page) — a cluster scaled to 0 nodes costs nothing
beyond its still-attached block-storage volumes, which you're paying for either way if you want the
data kept. `scale-down` does **not** require the `confirm` input `down` does: it destroys nothing.

Two things this design does **not** have a documented answer for, so don't treat them as settled:

- **Control-plane tier.** This only holds if the cluster is on the Mutualized tier, not a paid
  Dedicated one (`scw k8s cluster get <id> region=<region>` → check `.Type`). Confirmed for
  `beekeepingit-staging` on 2026-08-31 (`type: kapsule`, the Mutualized offer — #554); confirm once
  per NEW cluster. Also observed on that same run: at 0 pools the cluster reports `pool_required`
  and its API endpoint stops resolving until a pool exists again — expected, not breakage.
- **Long-idle zero-node clusters.** Scaleway's docs don't state a policy either way on reaping
  clusters left at 0 nodes for extended periods. Don't rely on `scale-down` for multi-week/-month
  pauses without checking directly with Scaleway first — for that horizon, `scaleway-down.sh` (full
  teardown) is the safer, better-understood choice.

Both teardown scripts also remove the environment's DNS records — see the next section.

| Script                   | Effect                                                         | Data          |
| ------------------------ | -------------------------------------------------------------- | ------------- |
| `scaleway-up.sh`         | create the cluster (or reconcile an existing one)              | n/a (fresh)   |
| `scaleway-down.sh`       | **permanently destroy** the cluster + volumes + Load Balancers | **destroyed** |
| `scaleway-scale-down.sh` | delete the node pool; cluster/control plane keep running       | **kept**      |
| `scaleway-scale-up.sh`   | recreate the node pool; fails if the cluster doesn't exist     | **kept**      |

### The platform operator account (#899)

Every environment starts with one account that can administer the whole platform
([D-32](../requirements/decisions.md)): username `platform-operator`, in Authentik's
`platform-operator` group. A deploy creates it once, on a new environment and on one that is
already running, with nothing to configure and no step in Authentik.

**Get in.** Read the generated password, then sign in to the admin app with username
`platform-operator` and change the password (_Rotate_ below):

```sh
kubectl -n <namespace> get secret beekeepingit-platform-operator \
  -o jsonpath='{.data.password}' | base64 -d
```

The first sign-in ends with setting up an authenticator app and shows six recovery codes (#964).
Write the codes down and keep them apart from the password. Do the same for `akadmin`. Right after
the release that brings this, on each environment:

1. Wait until the `BlueprintInstance` is `successful`, with `last_applied` after the release
   (the command under [seed accounts](#turning-seed-accounts-off-on-an-existing-environment-899)
   prints it).
2. [End the sessions](#end-every-session-980) of `platform-operator` and of `akadmin`: an open
   session, or an admin refresh token, works up to 8 hours without a second step.
3. Sign in as each, set up the app, keep the codes. Until then whoever knows the password can set up
   their own device, so keep this to minutes, and check afterwards that each account lists exactly
   the devices you made. Do it on a device of your own, in a new private window.

Whoever you add to the `platform-operator` group: end their sessions right after.

**Choose the credentials instead (optional).** Before the first deploy that creates the account,
set `PLATFORM_OPERATOR_EMAIL` and/or `PLATFORM_OPERATOR_PASSWORD` (random, at least 16
characters) as secrets of the gate environment and run `cluster-ops` `up`. They are read once: after
the `beekeepingit-platform-operator` Secret exists they change nothing. Use an address that no other
account in the environment has, or signing in by email becomes ambiguous. This account cannot sign
in with Google.

**Rotate.** Change the password in Authentik: sign in at `https://<AUTH_HOST>/if/user/`, then
_Settings → Change password_. Later deploys keep it, and the Secret above goes stale.

**Lost password.** Sign in at `https://<AUTH_HOST>/if/admin/` as `akadmin` (password in the
`beekeepingit-authentik-config` Secret, key `AUTHENTIK_BOOTSTRAP_PASSWORD`) and reset it under
_Directory → Users_. The Secret above holds only the first password: if it was changed since, or if
the Secret was deleted and a deploy made a new one, it does not open the account. "Forgot
password?" sends nothing to this account or to `akadmin`; everybody else resets their own
([auth.md §8.24](../docs/architecture/auth.md)). A session from a recovery link cannot change the
password without the current one.

**Locked out.** Too many wrong passwords lock this account like any other
([auth.md §8.21](../docs/architecture/auth.md)): wait 15 minutes, or try another connection. Its
username is public, so somebody can keep it locked on purpose for addresses it never signed in from,
and it has no Google sign-in to fall back on. This link, valid for 10 minutes, signs in without a
password and without that check:

```sh
kubectl -n <namespace> exec deploy/authentik-worker -- ak create_recovery_key 10 platform-operator
```

Open the printed path on `https://<AUTH_HOST>`, then the admin app in the same browser. From then on
only wrong passwords from your own address can lock you out. The link also asks for no second step.

**Stop using it.** To work under a personal account, add that account to the `platform-operator`
group in Authentik, then **deactivate** `platform-operator`. Do not delete or
rename it: a later deploy would create it again with its first password.

If somebody had already registered the username `platform-operator`, the deploy leaves that account
as it is and it is **not** an operator. Rename it in Authentik; the next release that changes
the blueprint then creates the operator.

**Check it.** This prints `True True 1` when the account is active, an operator, and the only one with
that username. More than `1` means an older account differs from it only in case and can block its
sign-in: rename that one in Authentik.

```sh
kubectl -n <namespace> exec deploy/authentik-worker -- ak shell -c \
  "from authentik.core.models import User; u = User.objects.get(username='platform-operator'); print(u.is_active, u.groups.filter(name='platform-operator').exists(), User.objects.filter(username__iexact='platform-operator').count())"
```

### Two-step verification: a lost device

[auth.md §8.28](../docs/architecture/auth.md) says who is asked for what. The second step is never
recovered by email. An administrator removes devices in `https://<AUTH_HOST>/if/admin/`, signed in
as `akadmin`: _Directory → Users → the account → MFA Authenticators_.

| What happened                            | What to do                                                                                                                                                                                         |
| ---------------------------------------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Device lost, recovery codes kept         | Sign in with a code (each works once). On the account page, _Credentials_: remove the lost device, set up a new one, and make new codes (_Static tokens_)                                          |
| Device **stolen**                        | The same, but delete the old _Static Token_ before making new codes, which do not replace it. Also change the password and [end that account's sessions](#end-every-session-980)                   |
| Device and codes lost, or all codes used | An administrator removes the devices. For an ordinary person, first confirm the request is theirs by another way than email alone                                                                  |
| The operator's device and codes lost     | `akadmin` removes the devices; the operator signs in and sets up at once. Do both in one sitting                                                                                                   |
| `akadmin`'s device and codes lost        | `kubectl -n <namespace> exec deploy/authentik-worker -- ak create_recovery_key 10 akadmin`, open the path, account page: remove, set up, new codes                                                 |
| Codes refused from the app               | Check the phone's clock; sign in with a recovery code meanwhile. If the clock is right, somebody may be typing wrong codes after your password: change it, then remove the app and set it up again |

To turn it off, remove the app or passkey **and** the codes.

The emergency link and `authentik-bootstrap-token` (an `akadmin` API token in a cluster Secret) get
past the second step. Both take access to the cluster.

### Turning seed accounts off on an existing environment (#899)

An environment that ran with `global.seedDevData` on loses its seed users at the next deploy with
it off. The blueprint applies as one transaction, so an error in any entry keeps them while the
deploy still looks green. Check it once:

```sh
kubectl -n <namespace> exec deploy/authentik-worker -- ak shell -c \
  "from authentik.blueprints.models import BlueprintInstance; from authentik.core.models import User; [print(i.path, i.status, i.last_applied) for i in BlueprintInstance.objects.filter(path__endswith='/beekeepingit.yaml')]; print('seed users left:', User.objects.filter(username__in=['test.beekeeper@beekeepingit.local', 'unverified.beekeeper@beekeepingit.local', 'non.operator@beekeepingit.local', 'test.operator@beekeepingit.local']).count())"
```

Expect `successful`, a time after the deploy, and `0`. Rolling back to a release from before #899
creates the users again. Memberships and invitations that a seed user granted are ordinary rows and
stay until an admin removes them.

### DNS records on teardown (#614)

Bring-up points the A records of `APP_HOST`, `AUTH_HOST` and (optional) `ADMIN_HOST` at Traefik's
Load Balancer. No static IP is reserved (cost), so pausing or destroying the environment returns
that IP to Scaleway's shared pool; a record left behind would let its next holder serve on our
names and obtain certificates for them. `scaleway-scale-down.sh` and `scaleway-down.sh` therefore
delete those records **first**, while the IP is still ours, and the next `up`/`scale-up` creates
them again (always DNS-only and exactly one per name: a record changed by hand is put back, and extra A records
of these hosts are deleted, #709). They are deleted rather than switched to `proxied: true` because a proxied record breaks
cert-manager's HTTP-01 self-check. The code is
[`scw-cloudflare-dns.sh`](cluster/scw-cloudflare-dns.sh); its behaviour is pinned, with a stubbed
Cloudflare/Scaleway/Kubernetes, by `scripts/test-scaleway-dns-teardown.sh` (part of `task lint`).

| Situation                                                                           | What happens                                                                                                                                                       |
| ----------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| Record points at this cluster's Load Balancer                                       | deleted, before the IP is released                                                                                                                                 |
| Record points somewhere else                                                        | **kept**; the teardown completes, then the run **fails** so somebody checks it — check **before** re-running, which would delete it                                |
| Another name in the zone points at the IP (e.g. `ADMIN_HOST` missing from this run) | the run **fails before releasing the IP** and names the record                                                                                                     |
| Cluster already paused or gone (no IP to compare with)                              | deleted by name — unless it points at a Load Balancer IP the Scaleway API key can still see: then kept, and the run fails                                          |
| No such record                                                                      | nothing to do; re-running is safe                                                                                                                                  |
| Cloudflare unreachable, or the token is rejected                                    | the run **fails before pausing/destroying anything** — the environment keeps running (and billing); records already deleted by then come back with `scale-up`/`up` |
| `CF_API_TOKEN` unset                                                                | DNS is skipped with a warning; the teardown proceeds — remove the records by hand                                                                                  |

Failing a pause over DNS is deliberate: a few more hours of compute costs cents and a re-run fixes
it. After a Cloudflare failure, re-run the same action — on an already paused cluster it only checks
DNS. That check lists Load Balancer IPs, so the Scaleway API key needs read access to Load Balancers;
without it that run fails and deletes nothing. It sees only what the key sees: running `prod` with
staging's hostnames (or the reverse) is caught only when the key covers both. If it reports a
still-allocated IP because the node pool was deleted by hand, `scale-up` and then `scale-down` clears
both the Load Balancer and the records.

After a resume, a resolver that looked a name up during the pause may keep answering "does not exist"
for up to the zone's negative-cache time (typically 30 minutes).

**To pause or destroy without the DNS step** (Cloudflare down for long, or a cluster too broken to
report its IP), run the script locally with an empty token, which wins over `infra/cluster/.env`,
and then remove the records by hand:

```sh
CF_API_TOKEN= infra/cluster/scaleway-scale-down.sh
```

**To remove the records by hand:** Cloudflare dashboard → the zone → _DNS → Records_ → delete the
**A** records named exactly `APP_HOST`, `AUTH_HOST` and `ADMIN_HOST` (for staging
`beekeepingit-rc`, `auth.beekeepingit-rc` and `admin.beekeepingit-rc`), and nothing else in the
zone. Do it **before** the pause when you can. Check with
`dig +short beekeepingit-rc.melargil.pt @1.1.1.1`, which must print nothing once the 120-second TTL
has passed.

### Enabling "Continue with Google" on an environment (#363, #365)

Google federation is **off unless its credentials exist in the cluster** — the blueprint entry is
condition-gated on them, so an environment without them deploys cleanly with no Google button and
no outbound call to Google at blueprint-apply time (see
[`docs/architecture/auth.md`](../docs/architecture/auth.md) §8.13 for why that gate is
load-bearing). Turning it on is three steps, none of which put a secret in git.

1. **Create the OAuth client** in [Google Cloud Console](https://console.cloud.google.com/) →
   _APIs & Services → Credentials → Create credentials → OAuth client ID_, application type **Web
   application**. Configure the OAuth consent screen first if the project has none.
2. **Add the redirect URI exactly as Authentik builds it** — trailing slash included, because
   Authentik reverses the same URL when it sends the user out _and_ when it rebuilds it for the
   token exchange; a mismatch fails the exchange with `redirect_uri_mismatch`:

   ```text
   https://<AUTH_HOST>/source/oauth/callback/google/
   ```

   e.g. `https://auth.beekeepingit-rc.melargil.pt/source/oauth/callback/google/`. The slug
   (`google`) is the source's slug in the blueprint — change one and you change both.

3. **Store the credentials as environment secrets and let `cluster-ops` provision them** —
   `AUTHENTIK_GOOGLE_CLIENT_ID` and `AUTHENTIK_GOOGLE_CLIENT_SECRET`, scoped to that
   environment's gate (_Settings → Environments → `<env>`_), exactly as the SMTP relay
   credentials are. `scaleway-up.sh` step 4b then creates/updates the out-of-band
   `beekeepingit-authentik-google-credentials` Secret on every run; the chart merges it into
   `beekeepingit-authentik-config` via `lookup`, and the upstream Authentik chart env-mounts it
   onto the server and worker.

   Run the **`cluster-ops`** workflow (`up`) against that environment to apply them. It is
   idempotent, so this is also how a **rotated** client secret lands. When the credentials are new
   or changed, the run also reconciles the release, restarts Authentik (a short sign-in
   interruption) and applies the blueprint again. It fails if that does not work, and the next run
   tries again.

   > **Prefer this to a manual `kubectl create secret`.** A hand-made Secret is invisible to the
   > bring-up path, so the next cluster rebuild drops it — and because the blueprint entry is
   > `conditions:`-gated, the deployment stays green while the Google button simply disappears,
   > with nothing failing to explain why. If you must do it by hand (an environment with no
   > `cluster-ops` path yet), mirror the script's form rather than `--from-literal`, which would
   > expose the client secret through `ps` / `/proc/*/cmdline`:
   >
   > ```sh
   > kubectl -n <namespace> create secret generic beekeepingit-authentik-google-credentials \
   >   --from-file=client-id=<(printf %s "$AUTHENTIK_GOOGLE_CLIENT_ID") \
   >   --from-file=client-secret=<(printf %s "$AUTHENTIK_GOOGLE_CLIENT_SECRET") \
   >   --dry-run=client -o yaml | kubectl apply -f -
   > ```

   The `lookup` only sees the Secret on a **subsequent** render, so the release must be
   re-rendered once it exists — on a Flux-managed environment
   `flux reconcile helmrelease beekeepingit -n flux-system --force`, or a re-run of the umbrella
   `helm upgrade` where the release is managed directly — and then the Authentik worker re-applies
   the blueprint. Verify with
   `kubectl -n <namespace> get secret beekeepingit-authentik-config -o jsonpath='{.data}' | grep -o BEEKEEPINGIT_GOOGLE_CLIENT_ID`
   and by loading the login page: a **Continue with Google** button appears on Authentik's own
   login card.

   Enabling this in the **dev** namespace leaves the dev/CI federation stand-in enabled too
   (`environments/dev.yaml`); the blueprint binds **both** buttons onto the login card in that
   case, so seeing two is expected, not a misconfiguration.

   To turn it off again, delete the Secret and re-run `helm upgrade`: the next render drops the
   env, the blueprint's condition goes false, and the unconditional identification-stage entry
   resets `sources: []` so the button disappears. The `OAuthSource` row itself is left behind
   (blueprints don't delete) — remove it in the Authentik admin UI if you want it gone entirely.

**Manual verification checklist (required once per environment,
[#510](https://github.com/TiagoJVO/beekeepingit/issues/510)).** CI proves the config, the
deny/enroll posture and everything up to the outbound request, but **nothing automated completes a
sign-in through a real Google account** — a live e2e against Google is not automatable (consent
screen + bot detection). Run this by hand after step 3, and record the result on the issue:

- [ ] The app's **Continue with Google** button goes straight to Google's consent screen — one
      hop, no stop at Authentik's login form.
- [ ] **(#365, registration.)** Signing in with a Google account whose address matches **no** local
      account creates a **new** account and lands in the app's onboarding — profile creation, then
      organization create (or, if a pending invitation matches the address, the inviting
      organization is joined instead, with no create prompt). _Directory → Users_ in the Authentik
      admin UI shows exactly **one** new user (username `federated-…`), with attributes
      `email_verified: true` and a `upn`, and its source connections show Google. If it is instead
      **denied**, Google's `verified_email` flag is missing or non-boolean — the fail-closed
      direction; check _Events_ and re-read `docs/architecture/auth.md` §8.15 before changing
      anything (the fix belongs in the `mapping-federation-account-link` resolver, never in a
      `user_matching_mode` change).
- [ ] **(#364, the one thing CI cannot reach at all.)** Signing in with a Google account whose
      verified address **does** match an existing, email-verified local account lands in the app on
      **that** account — no duplicate user is created, and _Directory → Users → that user → source
      connections_ now shows Google. This is the only check that proves Google really returns
      `verified_email: true` in its userinfo; every automated test synthesizes that payload. If it
      is instead **denied**, the flag is missing or non-boolean — check _Events_ in the admin UI and
      re-read `docs/architecture/auth.md` §8.14 before changing anything.
- [ ] Signing out and using **Continue with Google** again lands on the same account **immediately**
      — the second time it resolves on the stored subject, not the email.
- [ ] Signing in with a password, connecting Google under _Settings → Connected services_, then
      signing out and using **Continue with Google** lands in the app on the **same account** —
      same apiaries, same organization.
- [ ] That federated session's token carries the **same `sub`** as the password session (decode
      `localStorage["bk.id_token"]`), and the app needed no reconfiguration — the D-7 boundary.
- [ ] **Sign out** from that federated session returns to the login screen and a fresh page load
      does not restore it (the server-side SSO session was revoked).

`scaleway-up.sh` ends fully **GitOps-bootstrapped** (it applies the
[`beekeepingit-gitops`](https://github.com/TiagoJVO/beekeepingit-gitops) repo's `clusters/<env>/`
— Flux sources + the cert-manager `ClusterIssuer`), so a fresh cluster converges on its own;
`SKIP_GITOPS_BOOTSTRAP=1` opts out. With the bootstrap on, it then waits (up to 30 minutes) for
Authentik to apply our blueprint, and applies it once more if a first-run deadlock stopped it (#956).
It never fails on this: it prints a `::warning::` with the command to run. This is the opposite of `dev-up.sh`, which deliberately skips
bootstrap so the local checkout (not `main`) is what gets deployed.

## End every session (#980)

For a security incident. The repository owner runs it (D-27), with `kubectl` on the environment.
It deletes login sessions, authorization codes, the refresh and access tokens of both apps, app
passwords, API tokens, and recovery and email links. Service accounts, authentik's own tokens and
`authentik-bootstrap-token` stay.

**One person.** First make sure they cannot simply sign in again: deactivate the account in
authentik, or reset the password and check the second factors and the linked Google account. Never
delete the account. Then, from the repository root, with the exact username or the user id:

```bash
ns=beekeepingit-staging # the environment's namespace
kubectl -n "$ns" exec deploy/authentik-server -- env END_SESSIONS_FOR='<username or id>' \
  ak shell -c "$(cat infra/cluster/authentik-end-sessions.py)"
```

It prints the account it matched. It stops unless exactly one matches, and if another account has
that value as username or email, ignoring case: then use the id, or rename the other account. Make a recovery link for them only after the run,
never before.

**Everybody.** The same command with `env END_SESSIONS_EVERYBODY=yes` and no `END_SESSIONS_FOR`. If
the operator's account may be affected, also rotate `authentik-bootstrap-token`.

**What does not end at once.** An access token already issued keeps working until it expires: up to
15 minutes for the APIs, about 20 for sync. To stop everything at once (optional), stop the gateway
for those 20 minutes. Every host on the cluster is down meanwhile:

```bash
kubectl -n traefik get deploy traefik -o jsonpath='{.spec.replicas}' # note the number
kubectl -n traefik scale deploy/traefik --replicas=0
# after 20 minutes, with the number noted above
kubectl -n traefik scale deploy/traefik --replicas=1
```

**Phones.** At its next refresh the field app is refused and shows the login screen. Its local data
stays, and changes not yet sent upload when the **same** person signs in again. They are lost if
somebody else signs in on that device first, or if the account is deleted. A deactivated person's
unsent changes upload only once the account is active again. A phone that is offline keeps working
until it reconnects.

## Updating Authentik (#1003)

**One version, named here.** `appVersion` in
[`charts/authentik/Chart.yaml`](helm/beekeepingit/charts/authentik/Chart.yaml) is what CI and
`dev-up.sh` install (chart and image), so a change of version is tested by its own pull request.
Staging and prod take the version from the gitops repository: keep the chart `version` there equal
to it, with no `global.image.tag`.

**Only one feature line at a time.** Since 2026.8 Authentik refuses to start on a database whose last
version is not the same or the previous feature line, and it cannot go back to an older version.

**2026.5 to 2026.11 starts from a new environment.** Decided by the product owner for staging, which
holds only test data (#1003): no step through 2026.8, no dump, no upgrade. Everybody signs up again,
and because each person's `sub` changes, the app data goes too. A phone that was signed in shows the
login screen, and its unsent changes are lost when the new account signs in.

Do not delete only the databases: the running 2026.5 pods would migrate the empty one again, which
2026.11 then refuses, and Flux does not recreate a deleted CNPG cluster. First merge the gitops
change that sets `global.authOrigin`, and release the chart, but do not promote it yet: a release that
needs 2026.11 must not run beside 2026.5. Then:

1. Ask the owner.
2. The owner runs the `cluster-ops` workflow, `down`, for staging, with
   `confirm=beekeepingit-staging`. It ends once the cluster is gone; if it fails while waiting, do
   not go on until `scw k8s cluster list name=beekeepingit-staging` is empty.
3. Merge the promotion and then **both** gitops changes, now: after `down` and before `up`. One moves
   the Authentik release to the new version; the other gives it its own database
   (`authentikCnpgCluster`, `postgresql.enabled: false`, the volumes;
   [backups.md](../docs/operations/backups.md)). Whichever is missing at `up` cannot be added later
   without a second wipe.
4. `cluster-ops`, `up`.
5. Check that the pods run the new version, that our blueprint is `successful`, the sign-in host in
   `AUTHENTIK_WEB__BASE_URL` (Authentik stores the first value it gets; change a wrong one in its
   system settings), sign-up, a Google sign-in and sign-out.

A local cluster made before the update, or before Authentik had its own database (`#92`), is deleted
and created again (`dev-down.sh`, `dev-up.sh`).

**The way back** is the same route: ask the owner, `down` with the same confirmation, then, before
`up`, revert the promotion and **both** gitops changes (the version, and Authentik's own database).
Whatever was created on 2026.11 is lost; no way back keeps the data.

**Avatars.** A new database takes `AUTHENTIK_AVATARS=initials` from the chart, so nothing is asked of
gravatar.com. On a database made without it, the owner sets **System settings > Avatars** to
`initials` once, in Authentik's admin interface.

**Before a later update**, when the data matters: upgrade one feature line at a time, take a
`pg_dump` of Authentik's database before each step, and run `infra/ci/authentik-two-tabs-test.sh`.

## Updating PowerSync (#1047)

The version is `powersync.image.tag` in [`values.yaml`](helm/beekeepingit/values.yaml), and the same in
the subchart. It reaches staging and prod with a release. At start, the new version updates its own
storage database (`powersync_storage`) by itself. Phones keep their data and their unsent changes:
those stay on the phone until our services accept them, whatever happens to this storage.

**Going back needs one step by hand.** An older version refuses to start on a storage that a newer one
updated (`The last run migration ... was not found`). Kubernetes keeps the newer pod running
meanwhile, so sync goes on. From 1.32.4 back to 1.23.2, revert the release, then the owner runs this in
`powersync_storage`, on the primary database pod:

```sql
BEGIN;
SET search_path TO powersync;
ALTER TABLE sync_rules DROP COLUMN version_label;
ALTER TABLE source_tables DROP COLUMN source_metadata;
ALTER TABLE custom_write_checkpoints DROP COLUMN checkpoint_requested_at;
ALTER TABLE write_checkpoints DROP COLUMN checkpoint_requested_at;
UPDATE migrations SET last_run = '1771491856000-sync-plan',
  log = (SELECT jsonb_agg(e) FROM jsonb_array_elements(log) e WHERE e->>'name' <= '1771491856000-sync-plan');
COMMIT;
```

**Then delete the 1.23.2 pod that is not Ready**, so that it starts at once; its own next retry can take
5 minutes. Until it runs, sync fails: the 1.32.4 pod now misses columns it needs. A phone that sends a
change gets an error and nothing new, but loses nothing and tries again. If the 1.23.2 pod still says
`was not found`, the 1.32.4 pod restarted and updated the storage again: run the SQL again, and delete
the pod again.

If both releases have the same sync config (`syncConfig` in the subchart), nobody downloads everything
again. If they differ, every phone does (see the next section). Two shortcuts are worse:

- PowerSync's own `migrate down` goes further back than needed and stops halfway with an error.
- Dropping the database makes every phone download everything again, and leaves a replication slot
  that keeps WAL up to the limit (`max_slot_wal_keep_size`). It then ends `lost`, and has to be
  dropped before the next Postgres major version
  ([steps](../docs/operations/maintenance.md#powersync-stopped-replicating)).

For another pair of versions, compare the files in
`modules/module-postgres-storage/src/migrations/scripts` of the two upstream tags.

## Changing what devices download (#1056)

The sync config is `syncConfig` in
[`charts/powersync/values.yaml`](helm/beekeepingit/charts/powersync/values.yaml). No overlay and no
gitops file sets it, so it reaches staging and prod with a release. The new PowerSync pod takes over
and goes on serving the old config while it copies the tables, with a second replication slot for
that time. It then switches and drops the old slot. Every phone downloads its organization again,
and unsent changes stay ([sync.md](../docs/architecture/sync.md) §3.6).

Release it at a quiet time: rows written during the switch can briefly show an older state
([powersync-service#989](https://github.com/powersync-ja/powersync-service/issues/989)).

After the release, check (read only):

- The PowerSync pod is the new one, Ready and not restarting. Flux does not wait, so a config that
  PowerSync refuses leaves the release green: the new pod exits and never counts as available
  (`minReadySeconds`), so the old pod is kept. It serves only while it does not restart: fix or
  revert at once.
- Its log has no `Sync config error` and no deprecation warning.
- `SELECT slot_name, active FROM pg_replication_slots` shows one `powersync_` slot after a few
  minutes. A slot that stays behind keeps WAL up to the limit and then ends `lost`
  ([steps](../docs/operations/maintenance.md#powersync-stopped-replicating)).
- A record made in the app reaches a second device.

If nothing new arrives while the pod is Ready, replication has stopped
([powersync-service#1003](https://github.com/powersync-ja/powersync-service/issues/1003)). A restart
recovers it. The owner runs:

```bash
kubectl -n beekeepingit-<env> rollout restart deployment/beekeepingit-powersync
```

The way back is to revert the release. It is a config change like any other: one more copy, one more
download, and unsent changes stay. After the PowerSync major version that removes
`bucket_definitions`, the config from before #1056 cannot come back.

## Outbound email (#417)

Staging, and later prod, send through **Scaleway Transactional Email** (D-26). Dev and CI use
Mailpit. Two senders share one login: Authentik (sign-up) and the organizations service
(invitations).

|                    |                                                                     |
| ------------------ | ------------------------------------------------------------------- |
| Relay              | `smtp.tem.scaleway.com`, port `2587`, STARTTLS                      |
| Username, password | the Scaleway Project ID, and the secret key of a send-only API key  |
| Where it is set    | `authentik.email.*` and `services.smtp.*`; both must agree          |
| Daily ceiling      | `dailyCeiling` in both blocks, per sender, per 24 hours; `0` is off |
| Staging's sender   | `no-reply@mail.beekeepingit-rc.melargil.pt`                         |

Port 2587 is used because Scaleway nodes block 25, 465, 587 and 2465 by default. If 2587 does not
work from the cluster, use 587 and "Enable SMTP" on the shared "Kapsule default security group".

Pause, resume and destroy do not touch the relay. The login Secret survives a pause, `up` writes
it again from the GitHub secrets, and `down` leaves the sending domain, the key and the DNS records
in place.

### Set up an environment

Staging and prod **never share** a Scaleway Project: the username is the Project ID and the plan is
per Project. This is the owner's decision of 2026-12-26 (D-26): staging stays in the current
Project, prod gets its own when it is set up.

1. In the environment's own Project, activate Transactional Email (**Essential** plan) and accept
   the terms and the DPA.
2. Add the sending domain as an external domain. It is a **subdomain**
   (`mail.beekeepingit-rc.melargil.pt` for staging).
3. In Cloudflare, add SPF, DKIM and MX exactly as the console shows, and DMARC at
   `_dmarc.<subdomain>`: `v=DMARC1; p=none; rua=mailto:<address>`. **Every record goes on the
   sending subdomain only. Never touch the SPF or MX records of the parent zone's root**: they
   carry its own mail.
4. Start the verification and wait for "verified" (up to 48 hours).
5. Create an IAM application, a policy with only `TransactionalEmailEmailSmtpCreate` for this one
   Project, and an API key that expires in one year.
6. **Only after the release that carries #417 is on the environment**, store the login, then run
   `cluster-ops` `up`. An older release would send the login to Mailpit and stop sign-up.

   Set the expiry variable together with the key: without it the **Email check** workflow fails.

   ```sh
   gh secret set AUTHENTIK_EMAIL_USERNAME --env staging-gate    # the Project ID
   gh secret set AUTHENTIK_EMAIL_PASSWORD --env staging-gate    # the API key's secret key
   gh variable set AUTHENTIK_EMAIL_KEY_EXPIRES --env staging-gate --body YYYY-MM-DD
   ```

7. Prove the relay **before sign-up uses it** (next section).
8. Change the gitops values in three steps, each merged and checked before the next: the relay
   values for both senders, then a pod annotation on the Authentik release so that it restarts with
   them, then Mailpit off. Before each, render the chart with the gitops values and check host,
   port, sender, TLS and Mailpit. To undo them, see [Roll back](#roll-back).
9. Run the **Email check** workflow. Then sign up with a new account and send one invitation, to a
   Gmail and an Outlook mailbox: not in spam, links work, SPF, DKIM and DMARC pass.
10. After a week of clean DMARC reports, change `p=none` to `p=quarantine`.

### Prove the relay from the cluster

This logs in from the Authentik worker and sends one real message. The key goes over stdin, never
on a command line. Replace the recipient, and run it once for Gmail and once for Outlook.

```sh
read -r project_id            # the Project ID
read -rs secret_key           # the secret key, not echoed
printf '%s\n%s\n' "$project_id" "$secret_key" |
  kubectl -n beekeepingit-staging exec -i deploy/authentik-worker -- python -c '
import smtplib, ssl, sys
from email.message import EmailMessage
user, key = sys.stdin.read().split()
sender, to = sys.argv[1], sys.argv[2]
msg = EmailMessage()
msg["From"], msg["To"], msg["Subject"] = sender, to, "BeekeepingIT relay test"
msg.set_content("Relay test.")
with smtplib.SMTP("smtp.tem.scaleway.com", 2587, timeout=30) as smtp:
    smtp.starttls(context=ssl.create_default_context())
    smtp.login(user, key)
    print(smtp.send_message(msg) or "accepted")
' no-reply@mail.beekeepingit-rc.melargil.pt you@gmail.com
unset secret_key
```

Check SPF, DKIM and DMARC in the received message. Once, also run it with a sender on a domain
that is not verified, and note what the relay answers.

### Replace the key

1. Create a new API key for the same IAM application, expiring in one year.
2. Store it (`AUTHENTIK_EMAIL_PASSWORD`) and the new `AUTHENTIK_EMAIL_KEY_EXPIRES`.
3. Run `cluster-ops` `up`. It reconciles the release and restarts Authentik and organizations.
4. Run **Email check**, then one real sign-up and one invitation: the check does not see faults
   inside the cluster.
5. Delete the old key.

### When email fails

Sign-up shows no error: the person waits at the email step. The daily **Email check** workflow
logs in from GitHub without sending. It fails on a missing expiry date or
secret, a refused login or sender, or fewer than 30 days left on the key, and opens an issue
([maintenance](../docs/operations/maintenance.md)). An invitation shows "Not sent"; the organizations log has `smtp send refused` with the
step and the SMTP code. A relay that cannot be reached gives no code: the line is then
`smtp send failed`, with a `kind` (`dns`, `timeout`, `tls`, `connect` or `other`).

- **Bounces.** Scaleway emails the owner when 7% are rejected in 24 hours, and locks the domain
  below a reputation score of 50. A bounced address is blocked for a week, then a month, then for
  good; five a day can be unblocked in the console. **On staging use real mailboxes only**, never
  `example.com` or `.local`.

### Roll back

In this order, each step checked before the next. Sign-up stops if the senders point at a Mailpit
that is not running.

1. If Mailpit is off, turn it on in the gitops values and wait until it is ready.
2. Revert the relay values of both senders.
3. Change the pod annotation on the Authentik release, so that it restarts with them.

**Going back to a release without #417** (rc23 or earlier): do the three steps above, then delete
the `beekeepingit-authentik-email-credentials` Secret. Do not run `cluster-ops` `up` on the old
release while `AUTHENTIK_EMAIL_USERNAME` and `AUTHENTIK_EMAIL_PASSWORD` are set on the gate: it
writes the Secret again, and an old release sends that login to Mailpit.

### Prod

Same steps, with prod's own Project, its own sending domain and `production-gate`. Set
`environments/prod.yaml` and the gitops values for both senders. **Email check** covers staging
only.

## Layout

| Path                                                         | What it is                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                              |
| ------------------------------------------------------------ | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| [`cluster/`](cluster/)                                       | Local k8s cluster (k3d) bring-up (`up.sh`) and teardown (`down.sh`); whole-environment single-command bring-up/teardown (`dev-up.sh`/`dev-down.sh`, `#22`); Scaleway Kapsule staging/prod bring-up/teardown (`scaleway-up.sh`/`scaleway-down.sh`, D-26) and data-preserving pause/resume (`scaleway-scale-down.sh`/`scaleway-scale-up.sh`, `#539`), with shared preamble/prereq logic (`scw-common.sh`, `scw-cluster-prereqs.sh`) and env/secrets loading (`env.sh` + `.env.example`)                                                                                                   |
| [`helm/beekeepingit/`](helm/beekeepingit/)                   | The Helm **umbrella chart** — see its own [README](helm/beekeepingit/README.md) for the subchart/values conventions                                                                                                                                                                                                                                                                                                                                                                                                                                                                     |
| [`helm/observability/`](helm/observability/)                 | The **observability stack** chart (#87) — its own Flux `HelmRelease`, deployed after MinIO; see its [README](helm/observability/README.md)                                                                                                                                                                                                                                                                                                                                                                                                                                              |
| [`gitops/`](gitops/)                                         | **Flux** GitOps wiring that reconciles the charts onto the cluster from this repo — see its own [README](gitops/README.md)                                                                                                                                                                                                                                                                                                                                                                                                                                                              |
| [`ci/`](ci/)                                                 | Probes CI execs **inside** cluster pods, where the assertion can't be made from outside — today `authentik-federation-probe.py` (#363), run through `ak shell` in the Authentik worker by `helm-e2e.yml`; and `cnpg-connect-probe.sh` (#890), run by `cnpg-operator.yml`; `backup-restore-test.sh` (#92) drives a k3d cluster for `backup-drill.yml`; `sync-config/` (#1056) tests the PowerSync sync config inside the PowerSync image, no cluster, in `helm-e2e.yml`; `powersync-slot-test.sh` checks there that a stopped PowerSync loses its slot at the WAL limit and copies again |
| [`observability-smoke-test.sh`](observability-smoke-test.sh) | Fires a correlated trace+log+metric through the OTel Collector — a verification aid until `#23`'s services emit real telemetry                                                                                                                                                                                                                                                                                                                                                                                                                                                          |
| [`grafana-open.sh`](grafana-open.sh)                         | Dev convenience: fetches Grafana's admin password, port-forwards it, and opens the browser                                                                                                                                                                                                                                                                                                                                                                                                                                                                                              |

Postgres+PostGIS, the OIDC provider (Authentik — [ADR-0016](../docs/adr/0016-replace-keycloak-with-authentik.md),
originally Keycloak at **#84**), MinIO and the gateway are the umbrella chart's first real
subcharts. **PowerSync** (self-hosted Open Edition, [ADR-0005](../docs/adr/0005-sync-engine-choice.md))
lands with **#22** — see [`docs/architecture/walking-skeleton.md`](../docs/architecture/walking-skeleton.md)
§7.1. The walking-skeleton services + PWA subcharts, plus PowerSync's real org-scoped
Sync Rules and the `sync`-service JWKS connector, land with **#23**/**#106**, wiring into this
umbrella chart rather than standing up their own release.

The **observability stack** (OTel Collector, Prometheus, Grafana, Loki, Tempo — `NFR-OBS-1`)
landed with **#87**: see
[`docs/architecture/platform.md#observability`](../docs/architecture/platform.md#observability)
for the design.
