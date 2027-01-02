# `beekeepingit` — platform umbrella chart

Composes the whole BeekeepingIT platform into **one Helm release** on the single k8s cluster
(`NFR-ARC-1`, `NFR-ARC-3`, `D-1`). Design background:
[`docs/architecture/platform.md`](../../../docs/architecture/platform.md).

## Adding a new service subchart

Two shapes, depending on whether the service needs a maintained upstream chart (see
[ADR-0012](../../../docs/adr/0012-keycloak-minio-standalone-helmreleases.md) for the
standalone-release reasoning, and
[ADR-0010](../../../docs/adr/0010-platform-backing-services-provisioning.md) for what it
supersedes for `authentik`/`minio`, and
[ADR-0016](../../../docs/adr/0016-replace-keycloak-with-authentik.md) for the Keycloak→Authentik
swap). A third shape — a chart of directly-vendored upstream
dependencies deployed as its own Flux `HelmRelease` — exists as the separate
[`infra/helm/observability/`](../observability/) chart (#87,
[ADR-0013](../../../docs/adr/0013-observability-stack.md)); use that as the model for any
future stack that must deploy **after** something this umbrella's dependents create.

### Hand-rolled (no upstream chart, or not worth vendoring — e.g. `postgres`, `gateway`)

1. Create `charts/<service>/` as a normal Helm chart (its own `Chart.yaml`, `values.yaml`,
   `templates/`). Helm composes anything under `charts/` automatically.
2. Add it to this chart's `Chart.yaml` `dependencies:` (name, version, `repository:
file://charts/<service>`) — `helm lint` requires every subchart under `charts/` to be
   declared there.
3. Give it a top-level key in `values.yaml` matching its name (e.g. `<service>: {...}`) — that
   becomes the subchart's own `.Values` scope. Add an `enabled` field and gate every template
   with `{{- if .Values.enabled }}` if the service should be toggleable per environment.
4. Read shared config via `.Values.global` (namespace, resource tiers) — Helm passes `global`
   down to every subchart automatically. Don't hardcode CPU/memory; use
   `{{ index .Values.global.resources <tier> | toYaml }}` (`small`/`medium`/`large`).
5. Reuse the shared label helper: `{{- include "beekeepingit.labels" . | nindent 4 }}` (defined
   in `templates/_helpers.tpl`), plus your own `app.kubernetes.io/name`. Include it on the
   **pod template** of a Deployment too, not only the Deployment's own metadata — CI's
   on-failure diagnostics select pods by `app.kubernetes.io/part-of` and a pod inherits only
   what its template carries (#246; the helper's own comment has the full story). It emits
   `app.kubernetes.io/instance`, so don't also set that key explicitly in the same block.

`charts/postgres/` and `charts/gateway/` are live examples of this pattern (so is the
observability chart's `charts/alert-webhook-sink/`) — copy whichever shape fits.

Note: a cluster-scoped **operator** (e.g. CloudNativePG, which `postgres`'s `Cluster` CR depends
on) is _not_ a subchart at all — it's installed once per cluster by `infra/cluster/up.sh`, the
same way k3d itself bundles Traefik. See `charts/postgres/Chart.yaml` and ADR-0010.

### Standalone Flux release (a maintained upstream chart exists, but Flux can't resolve it nested — e.g. `authentik`, `minio`)

**Don't** nest a vendored chart as a Helm dependency of anything in this umbrella if the umbrella
itself is deployed by Flux straight from Git (see the [`beekeepingit-gitops`](https://github.com/TiagoJVO/beekeepingit-gitops) repo) — its
source-controller only resolves the umbrella's own top-level dependencies from what's checked
into Git, it does not recursively resolve a subchart's own nested vendored dependency (confirmed
directly: a pristine checkout without one, tried once, rendered zero of the vendored chart's
actual resources, silently — see ADR-0012, which supersedes the wrapper-chart approach this
repo used at first).

Instead: deploy the vendored chart as its **own standalone Flux `HelmRepository` + `HelmRelease`**
under the beekeepingit-gitops repo's [`apps/dev/`](https://github.com/TiagoJVO/beekeepingit-gitops/tree/main/apps/dev) (`authentik-helmrelease.yaml`,
`minio-helmrelease.yaml` are live examples), with `dependsOn: [beekeepingit]` if it needs a
Secret/ConfigMap this umbrella creates. If the service needs supplementary resources the vendored
chart can't own itself (a generated-credential Secret — the standard `lookup` + `randAlphaNum`
idiom used throughout: preserve on `helm upgrade`, generate on first install, never a literal
value in git), add a **thin local chart** here (`charts/authentik/`, `charts/minio/` are live
examples) with just those templates — no `dependencies:` section, nothing vendored. The standalone
`HelmRelease`'s `values:` then references those Secrets/ConfigMaps by their literal name (there's
no Helm templating inside a `HelmRelease`'s `values:` block), e.g.
`beekeepingit-authentik-config`. That name is only stable because all three
`HelmRelease`s **pin `spec.releaseName`** — Flux otherwise defaults an unset `releaseName` to
`<targetNamespace>-<HelmRelease name>` when they differ (which would make it
`beekeepingit-dev-beekeepingit-authentik-config`; confirmed against the live cluster).
Pin `spec.releaseName` on any new `HelmRelease` too, for the same reason (ADR-0012).

## Namespace & environments

`global.namespace` names the target namespace; it's created at install time
(`--namespace <ns> --create-namespace`, see [`infra/README.md`](../../README.md)), not by a
chart template, so `helm uninstall` never risks deleting a namespace shared with anything else.

`environments/{dev,staging,prod}.yaml` override `global.namespace`/`global.environment`/
`global.resources` per environment (`NFR-ARC-2` — designed for future environments without
forcing them; only `dev` is actually deployed today). Compose with `-f`:

```sh
helm template beekeepingit . -f environments/dev.yaml
helm install beekeepingit . -f environments/dev.yaml --namespace beekeepingit-dev --create-namespace
```

## Platform operator

Every environment gets one `platform-operator` account (#899), created once by the blueprint. Its
first password is generated into the `beekeepingit-platform-operator` Secret, and the blueprint
ConfigMap carries only a bcrypt hash of it. How to use and rotate it:
[`infra/README.md`](../../README.md#the-platform-operator-account-899).

## Seed accounts and data

`global.seedDevData` creates the seed users and their organization for local development and CI
(#899). It is off by default, `environments/dev.yaml` turns it on, and the values schema refuses it
for any other environment. Where it is off, the blueprint deletes seed users left from an earlier
deploy. The rows the services seeded stay; no new account can take over the seeded user, whose
subject is a fixed UUID. The switch is guarded by `scripts/check-seed-accounts-posture.py`. To
check a removal on a running environment, see
[`infra/README.md`](../../README.md#turning-seed-accounts-off-on-an-existing-environment-899).

## Values schema

`values.schema.json` validates `global.environment` (`dev|staging|prod`), `global.namespace`,
`global.seedDevData` (dev only) and the three resource tiers (`requests`/`limits` × `cpu`/`memory`) — enforced automatically by
`helm lint`/`helm template`/`helm install`. It also validates `global.backups`.

## Backups of the databases

`global.backups.enabled` (on in staging, off elsewhere) makes CNPG archive each database's WAL and take a
nightly base backup through the Barman Cloud plugin, into S3 storage set by `postgres.backup`; a
heartbeat row is committed every 5 minutes. It needs the plugin and, per database, a Secret with its
storage key and its encryption key (`beekeepingit-backup-app`, `-authentik`) on the cluster, which
`scaleway-up.sh` installs and writes (the runbook is
[`docs/operations/backups.md`](../../../docs/operations/backups.md)). A `folder` is used once: raise it for
a new database and every time backups are switched on. CNPG does not catch a reused one. After
switching on, a base backup is taken by hand. `restore` creates a database from an older folder, up
to a `targetTime`; see `values.yaml`. The chart expires nothing.

`global.authentikCnpgCluster` (on in dev) gives Authentik a CNPG cluster of its own, `authentik-db`,
with the same backup, restore and network rules as the app's (`postgres.authentikDatabase` sets its
size and resources). Set it in an environment only together with `postgresql.enabled: false` in the
Authentik release, where its database is new.

`scripts/check-backup-render.py`
checks what renders, and `backup-drill.yml` backs up and restores for real.

## Current subcharts

| Subchart        | What it is                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                          |
| --------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `postgres`      | PostgreSQL + PostGIS (D-6) via a CloudNativePG `Cluster` CR, with a `Database` CR that keeps the PostGIS extension at the image's version — schema-per-service, with TWO credentials per schema: `<schema>_migrator` (owns that schema's relations, used by the deploy-time migrate Job) and `<schema>_svc` (runtime, DML only). See [`../../README.md`](../../README.md) "Database roles" and ADR-0024                                                                                                                                                                                                                                                                                                                                                                                                             |
| `authentik`     | Generated config/Postgres Secrets + blueprint (provider/app/group; dev/CI-only seed user) for OIDC IdP Authentik (D-7, ADR-0016), plus the BeekeepingIT branding: the brand entry's custom CSS, the `beekeepingit-authentik-email-templates` ConfigMap (#648) and the tab icon in `beekeepingit-authentik-media` (#859), which the external release mounts at `/media/public/beekeepingit`. Sender is `email.fromName` + `email.fromAddress` (the address a placeholder until #417); template overrides load from `email.templateDir` (`/templates`), which the external release mounts at `/templates/email` on both the server and the worker (#858) — a cross-repo contract, so that value is pinned by `scripts/check-authentik-brand-posture.sh`. Authentik itself is a separate Flux `HelmRelease` (ADR-0012) |
| `minio`         | Generated root-credentials Secret for S3-compatible object storage (NFR-ARC-2) — MinIO itself is a separate Flux `HelmRelease` (ADR-0012)                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                           |
| `gateway`       | Ingress + self-signed TLS (SAN covers both hosts), reusing k3d's Traefik; the app host fans path-based routes out to the services + PWA, the auth host routes to Authentik (#23, ADR-0016). Optional per-IP limits on Authentik's flow API: `authRateLimits`, enabled in every environment overlay (#416, #882, `docs/architecture/auth.md` §8.21)                                                                                                                                                                                                                                                                                                                                                                                                                                                                  |
| `powersync`     | Self-hosted PowerSync sync engine (D-6/ADR-0005), Postgres storage backend — org-scoped Sync Streams + the `sync` service's JWKS connector (#23/#106), and the values of the nightly `compact` CronJob (#506, `templates/powersync-compact-cronjob.yaml`)                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                           |
| `mailpit`       | Dev/CI SMTP sink (#361, ADR-0019) capturing Authentik's outbound email (verification mail) — SMTP `:1025`, message API/UI `:8025` (in-cluster only; `kubectl port-forward svc/mailpit 8025`). Off in `environments/staging.yaml` and `prod.yaml`, where both senders use a real relay (`authentik.email.*` and `services.smtp.*`; credentials via the out-of-band email-credentials Secret). A deployed cluster follows its gitops values, so staging can still run it while the move to the relay is in progress (`infra/README.md`, "Outbound email")                                                                                                                                                                                                                                                             |
| `services`      | The Go domain/platform services (#23) — `identity`/`organizations`/`apiaries`/`sync`, rendered from one values-driven Deployment+Service template, and the nightly `organization-purge` CronJob over the services with `holdsOrganizationData` (#506)                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                               |
| `pwa`           | The Flutter Web PWA static bundle (#21/#23) served behind nginx at the gateway's `/`                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                |
| `networkpolicy` | Default-deny + explicit-allow `NetworkPolicy` objects (#89, NFR-SEC-1) — no workload of its own; enforced for real on k3d/k3s (embedded kube-router netpol controller). Covers this umbrella's pods AND Authentik's (same namespace, other `HelmRelease`); observability/MinIO are excluded pending live-verified edges — see the chart's `default-deny.yaml`                                                                                                                                                                                                                                                                                                                                                                                                                                                       |

The observability stack (`NFR-OBS-1`, #87) is deliberately **not** in this table — it's the
separate [`infra/helm/observability/`](../observability/) chart, deployed by its own Flux
`HelmRelease` _after_ MinIO (ADR-0013).

The former `charts/smoke/` placeholder that originally proved the umbrella-to-subchart wiring
(dependency declaration, values overrides, global resource tiers) before any real service existed
has been removed now that the ones above are real (`#84`, `#87`).

## Chart dependency archives aren't committed

`helm dependency build` packages every dependency into `charts/*.tgz` — gitignored
(`**/charts/*.tgz`, along with `Chart.lock`), so run it yourself after cloning or
changing a dependency before `lint`/`template`/`install` (the CI job does this
automatically). For this chart it resolves purely from the local `charts/` directories,
no network; the observability chart's build is the one fetching from upstream repos.
