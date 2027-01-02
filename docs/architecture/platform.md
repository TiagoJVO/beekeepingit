# Platform: single k8s cluster + Helm umbrella chart

> **Status:** As-built (EPIC-13 #83, #87). Intent: `NFR-ARC-1` (microservices, clear APIs),
> `NFR-ARC-3` (single cluster for v1, design for future scaling without forcing it),
> `NFR-OBS-1`/`NFR-PER-1` (observability), `D-1` (full microservices, still one
> cluster). Tech choice: [`requirements/tech-stack.md`](../../requirements/tech-stack.md)
> (`k8s + Helm`; `OpenTelemetry + Prometheus + Grafana + Loki/Tempo`).

## Cluster

Local, single-node **k3d** cluster named `beekeeping` (bundles Traefik as the ingress
controller/load balancer). Chosen because it runs identically on a developer's WSL2/Docker
machine and on a GitHub-hosted Ubuntu runner (Docker-in-Docker) — no retooling needed when CI
starts deploying to a live cluster (`#86`/`#88`).

- Config: [`infra/cluster/k3d-config.yaml`](../../infra/cluster/k3d-config.yaml) — 1 server, 0
  agents, host ports `8080:80` / `8443:443` mapped to the load balancer.
- Bring-up: [`infra/cluster/up.sh`](../../infra/cluster/up.sh) — idempotent (creates the cluster
  if absent, otherwise starts it).
- Teardown: [`infra/cluster/down.sh`](../../infra/cluster/down.sh) — deletes the cluster and
  flags any orphaned k3d docker volumes.

Postgres+PostGIS, the OIDC IdP, MinIO and the gateway landed with `#84` (see below); the IdP was
**Keycloak** at `#84` and was later **replaced by Authentik** (D-7 revised,
[ADR-0016](../adr/0016-replace-keycloak-with-authentik.md)). PowerSync's
_infra_ (self-hosted service + Postgres storage backend, D-6/ADR-0005) landed with `#22`, with a
placeholder sync-config and an IdP-JWKS stopgap since no domain tables/connector existed yet.
The walking-skeleton Go services, the PWA, and PowerSync's real org-scoped
Sync Rules + connector land with `#23`/`#106`. All deploy through the umbrella chart below rather
than standing up their own release.

One thing doesn't: the **CloudNativePG operator** (below) is cluster-scoped, so — like Traefik —
it's installed once by `up.sh` itself rather than through the umbrella chart.

- **CloudNativePG operator**: `up.sh` also does
  `helm upgrade --install cnpg-operator oci://ghcr.io/cloudnative-pg/charts/cloudnative-pg --version … -n cnpg-system --create-namespace`,
  right after cluster bring-up. The version is **pinned, the same in `up.sh` and
  `scw-cluster-prereqs.sh`** (`#890`). Raising it upgrades a Scaleway cluster on its next resume and
  restarts Postgres once; it changes no privilege on an existing database. From operator 1.31, a
  _new_ application database refuses every role without a `CONNECT` grant, so `schema-grants`
  grants it to each role by name. The chart is pulled from CNPG's **OCI registry**, not the classic
  `https://cloudnative-pg.github.io/charts` Helm repo: that URL now redirects to
  `cloudnative-pg.io`, whose DNS delegation is broken, so `helm repo add` fails outright — while
  the same releases are pushed to `ghcr.io/cloudnative-pg/charts` by upstream's own release
  workflow (`infra/cluster/scw-cluster-prereqs.sh` uses the same source for Kapsule). It's a
  prerequisite for the umbrella chart's `postgres` subchart (its `Cluster` custom resource), not a
  subchart itself — installing/upgrading it on every per-environment `helm upgrade beekeepingit`
  would be wrong for something meant to serve every environment on the cluster (see
  [ADR-0010](../adr/0010-platform-backing-services-provisioning.md)). `down.sh` needs no change:
  deleting the k3d cluster removes it along with everything else.

## Helm umbrella chart

[`infra/helm/beekeepingit/`](../../infra/helm/beekeepingit/) is one Helm chart that composes
every service as a **subchart** under `charts/`, so the whole platform deploys/upgrades as one
release. Conventions (namespace, resource tiers, values schema, how a service subchart plugs in)
are documented in the chart's own [README](../../infra/helm/beekeepingit/README.md) — this
section covers the _why_.

- **Namespace**: one per environment (`beekeepingit-<env>`), created at install time via
  `--create-namespace` rather than a chart-managed `Namespace` resource, so `helm uninstall`
  never risks deleting a namespace holding anything else.
- **Resource sizing**: three presets (`small`/`medium`/`large`, requests+limits) in
  `global.resources`, so every subchart sizes itself from one place per environment instead of
  hardcoding CPU/memory — this is what "resource requests/limits are defined for each
  component" means before any component exists yet.
- **Values schema** (`values.schema.json`): validates `global.environment`
  (`dev`/`staging`/`prod`), `global.namespace`, and the resource-tier shape, enforced by
  `helm lint`/`helm template`/`helm install`.
- **Per-environment overrides**: `environments/{dev,staging,prod}.yaml` overlay `global.*` (`-f`
  on top of `values.yaml`). `dev` (local k3d) and `staging` (Scaleway Kapsule, D-26, ADR-0017) are
  both deployed; `prod` exists to prove the override mechanism per `NFR-ARC-2` and has its
  own inert GitOps scaffold prepared (the beekeepingit-gitops repo's `clusters/prod/` + `apps/prod/`)
  but is deliberately not deployed anywhere yet (D-26 defers it until DR, D-40, and `#90` are in place).
- **Vendored vs hand-rolled subcharts** (`#84`, [ADR-0010](../adr/0010-platform-backing-services-provisioning.md)):
  `postgres` (a CloudNativePG `Cluster` CR, a `Database` CR that keeps the PostGIS extension at the
  image's version (`#1034`), + per-service credential Secrets) and `gateway` (a
  portable `Ingress` + a TLS Secret, reusing k3d's Traefik locally) are hand-rolled — there's
  nothing to vendor for either. `gateway` can also rate-limit Authentik's flow API per client IP
  (`authRateLimits`, #416, [auth.md §8.21](auth.md)); every environment overlay enables it, and it needs
  the real client addresses that Kapsule's Load Balancer passes to Traefik. `authentik` and `minio` only hold what a vendored chart can't own
  itself (generated config/credential Secrets; for the IdP, also the declarative **blueprint**
  ConfigMap — the analogue of a realm import) — the actual vendored charts (the `authentik` chart
  from `charts.goauthentik.io`, the official `charts.min.io` MinIO chart) run as their own
  standalone Flux `HelmRelease`s (the beekeepingit-gitops repo's `apps/dev/`), not nested here, since Flux's
  GitRepository-sourced charts don't recursively resolve a subchart's own vendored dependency (the
  original nested-wrapper approach silently deployed zero of the vendored chart's workload) — see
  [ADR-0012](../adr/0012-keycloak-minio-standalone-helmreleases.md) (which set this standalone
  pattern for the then-Keycloak IdP + MinIO and supersedes the wrapper-chart part of ADR-0010) and
  [ADR-0016](../adr/0016-replace-keycloak-with-authentik.md) (which swapped that IdP to Authentik,
  same pattern). MinIO's own images can no longer be pulled, so its release runs Chainguard's build,
  pinned by digest ([ADR-0012 addendum](../adr/0012-keycloak-minio-standalone-helmreleases.md#addendum-2026-12-26-minio-runs-chainguards-image), #900).
- `powersync` (`#22`, D-6/[ADR-0005](../adr/0005-sync-engine-choice.md)) is hand-rolled too —
  PowerSync's self-hosted Open Edition ships as a bare Docker image, not a Helm chart, and its
  bucket-storage backend is Postgres (not MongoDB, PowerSync's historical default), matching the
  SP-1 spike's proven config and avoiding a second datastore technology.
- The former `charts/smoke/` placeholder (proved the umbrella→subchart wiring before any real
  service existed) was removed once `#84`/`#87` added the first real subcharts.
- `networkpolicy` (EPIC-14 `#89`, `NFR-SEC-1`) is hand-rolled and holds no workload — just
  `NetworkPolicy` objects (`networking.k8s.io/v1`, a namespace-scoped core API resource, not tied
  to a Helm release). A **default-deny** baseline (all ingress + egress) plus one
  **explicit-allow pair per real traffic edge**, generated from a single `values.yaml` edge list
  (`.Values.edges`) rather than hand-duplicated YAML per flow — each edge renders both an egress
  rule (on the caller) and an ingress rule (on the target), since default-deny blocks both
  directions independently, and ports are **container** ports (netpol matches after Service
  DNAT — e.g. Authentik's Service listens on 80 but its rules must say 9000). Edges cover
  gateway→backends, service→service (from `charts/services/values.yaml`'s `INTERNAL_*_URL`
  wiring), service→Postgres, powersync→Postgres, CNPG's own operational plumbing (instance→API
  server, operator→instance status port — without which the `Cluster` never reconciles), and
  Authentik's own internal topology (server/worker/bundled Postgres) — the last because
  Authentik's Deployments live in the **same namespace** (its own standalone Flux `HelmRelease`,
  ADR-0012) and are therefore governed by this chart's default-deny too, even though this chart
  doesn't own their pods. **These policies are enforced on k3d/k3s**: k3s embeds kube-router's
  network-policy controller, so NetworkPolicy is live even though the CNI itself is Flannel
  (which has no netpol support of its own — an easy wrong assumption, made and corrected in
  PR #224's first CI round). Two same-namespace releases are deliberately **excluded** from the
  default-deny selector for now — the **observability stack** and **MinIO** — because their
  internal flows span four vendored third-party charts whose pod labels/ports need live-cluster
  verification before they can be enumerated as edges; tracked on `#89`.

### Nightly jobs (#506)

Two CronJobs, both off during a restore. `organization-purge` (02:30 UTC, `charts/services`) erases
deleted organizations: one pod, one container per service in sequence, as each schema's migrator.
`beekeepingit-powersync-compact` (03:30 UTC, `templates/`, the PowerSync values) compacts
PowerSync's storage and then records the run. The daily maintenance check reports either one late
([maintenance](../operations/maintenance.md#a-nightly-job-is-late)).

## Observability

Stack per `requirements/tech-stack.md`: **OpenTelemetry Collector → Prometheus (metrics) /
Loki (logs) / Tempo (traces) → Grafana**, satisfying `NFR-OBS-1` (logging, monitoring,
alerting) and contributing to `NFR-PER-1`.

It is **its own chart** ([`infra/helm/observability/`](../../infra/helm/observability/)) +
**its own Flux `HelmRelease`**
([`apps/dev/observability-helmrelease.yaml`](https://github.com/TiagoJVO/beekeepingit-gitops/blob/main/apps/dev/observability-helmrelease.yaml)
in the beekeepingit-gitops repo, `dependsOn: [beekeepingit, minio]`), **not part of the beekeepingit umbrella** — its
Loki/Tempo need MinIO's buckets at boot (Tempo hard-fails without its bucket, confirmed
live), and MinIO's own `HelmRelease` depends on the umbrella for the `root-credentials`
Secret; nesting the stack in the umbrella therefore deadlocks a fresh install
([ADR-0013](../adr/0013-observability-stack.md)). The four upstream charts are **direct
remote dependencies** of the observability chart (`repository: https://...`, no local
wrapper — Flux resolves a git-sourced chart's own top-level remote dependencies fine;
only _nested_ ones break, ADR-0012), each with `fullnameOverride` set so the in-cluster
Service names they use to reach each other (`kube-prometheus-stack-prometheus`, `loki`,
`tempo`, `otel-collector`, `alert-webhook-sink`) are fixed rather than derived from the
release name. Config lives in that chart's `values.yaml` under each dependency's name.

- **`prometheus-community/kube-prometheus-stack`** bundles Prometheus, Alertmanager,
  Grafana, kube-state-metrics and node-exporter (plus the `PrometheusRule`/
  `ServiceMonitor`/etc. CRDs, shipped as its own `crds` sub-dependency so `helm install`
  handles their lifecycle; an upgrade does not, see the chart's
  [README](../../infra/helm/observability/README.md#upgrading-kube-prometheus-stack)) — one chart covers metrics, infra metrics (via
  kube-state-metrics/node-exporter), Grafana, and the alerting machinery. Chosen over
  hand-rolling any of this: it's the standard, well-tested way to get this exact
  combination, and using the operator's `PrometheusRule`/Alertmanager-config values
  avoids writing and maintaining custom CRD templates.
- **`grafana/loki`** (`SingleBinary` deployment mode) and **`grafana/tempo`** (the monolithic
  chart) — right-sized for one small dev cluster, both **MinIO-backed** (`minio:9000`, MinIO's
  own standalone Flux `HelmRelease`, ADR-0012; buckets `loki`/`tempo`, created idempotently by
  its post-install job — configured on that `HelmRelease`'s `values:`).
  Credentials come from MinIO's generated `root-credentials` Secret via env vars
  (`AWS_ACCESS_KEY_ID`/`AWS_SECRET_ACCESS_KEY`), never a literal value in `values.yaml`
  (`NFR-SEC`) — Loki's S3 client falls back to them automatically; Tempo needs
  `-config.expand-env=true` plus `${AWS_ACCESS_KEY_ID}`/`${AWS_SECRET_ACCESS_KEY}` placeholders
  in its own config, since its config loader (unlike Loki's) doesn't fall back to them itself.
- **`open-telemetry/opentelemetry-collector`** runs as a single `Deployment` (not a
  per-node `DaemonSet` — unnecessary on a single-node cluster), receiving OTLP
  (gRPC 4317 / HTTP 4318) and exporting: traces → Tempo (`otlp_grpc`), metrics → Prometheus
  (`prometheusremotewrite`, via `prometheus.prometheusSpec.enableRemoteWriteReceiver`),
  logs → Loki (`otlp_http`, Loki's native OTLP ingestion at `/otlp/v1/logs`, Loki 3.x+).

**Resource sizing deviation:** unlike our own custom subcharts, the vendored charts don't
use `global.resources.{small,medium,large}` — those tiers are sized for tiny Go services
(25m/32Mi …), not a real Prometheus/Grafana/Loki/Tempo stack. Each component sets its
own native `resources:` fields directly in `values.yaml` instead, sized for a small dev
cluster (the local `alert-webhook-sink` subchart still uses the tier convention).
Documented here rather than silently diverging.

**Correlation (trace ↔ log ↔ metric):** Grafana's Loki datasource has a `derivedFields`
regex that extracts `trace_id` from a log line and links to the Tempo datasource
(fixed `uid: tempo`/`uid: loki` on both so the cross-reference is stable); Tempo's
datasource has `tracesToLogsV2` pointing back at Loki. The Prometheus datasource is
auto-provisioned by kube-prometheus-stack. One starter dashboard ("BeekeepingIT
Platform Overview" — collector accepted spans/logs/metric-points per second + scrape
targets up) is added via Grafana's values-driven `dashboards`/`dashboardProviders`
keys, no hand-written ConfigMap template.

The services now emit real telemetry through the shared template (`#23`), but the observability
stack is not yet deployed alongside them, so [`infra/observability-smoke-test.sh`](../../infra/observability-smoke-test.sh)
fires one correlated trace+log+metric through the collector (via OTel's `telemetrygen`)
as a stand-in, to prove the pipeline and the trace↔log correlation end-to-end now. The
literal "walking-skeleton traces visible" AC gets closed for real once `#23` ships and
wires its Go service's OTel SDK to `otel-collector:4317` (tracked in `#610`).

[`infra/grafana-open.sh`](../../infra/grafana-open.sh) is a dev convenience for reaching
Grafana itself: it reads the chart-generated admin password out of the
`kube-prometheus-stack-grafana` Secret (never committed — see below), port-forwards the
service, and opens it in a browser.

**Alerting demo:** a custom `PrometheusRule` (injected via
`additionalPrometheusRulesMap`, no hand-written CRD template) fires `OtelCollectorDown`
when the collector's own scrape target goes down; Alertmanager's default route sends
every alert to `alert-webhook-sink` — a tiny local subchart
(`mendhak/http-https-echo`) that just logs each received webhook POST to stdout, so
delivery can be observed with no external account/secret. To simulate:
`kubectl --context k3d-beekeeping scale deploy/otel-collector --replicas=0 -n beekeepingit-dev`, wait ~1 minute,
check `kubectl logs deploy/alert-webhook-sink -n beekeepingit-dev` for the
alert payload, then scale back to `1`.

**Not production alerting**: `alert-webhook-sink` is a local/dev verification aid, not
a real notification channel — wiring a real receiver (Slack/PagerDuty/email) is future
work, deliberately out of scope here (no external account/secret exists to wire yet).

### Client logs

The field app sends no logs or telemetry anywhere. It logs through one seam,
[`client/lib/core/diagnostics/log.dart`](../../client/lib/core/diagnostics/log.dart)
(#849): a debug build uses `dart:developer`, and the released app prints warnings and
errors to the browser's console, because `dart:developer` prints nothing there. The web
engine never calls `PlatformDispatcher.onError`, so a released build runs the app in a
`runZonedGuarded` zone that logs uncaught errors the same way; without it the browser
prints them with their text. A
released line holds a fixed message, the error's type, an API error's status and code,
and for errors the stack frames. It never holds the error's text, which can contain a
record (NFR-SEC-1), so a message must not contain organization data either. A test fails
on `dart:developer`, `print` or `debugPrint` elsewhere in `lib/`.

## CI/CD

GitHub Actions runs a **path-filtered monorepo** pipeline (#88, D-9; see
[ADR-0014](../adr/0014-cicd-pipeline.md)). Workflows are split by concern:

- [`ci.yml`](../../.github/workflows/ci.yml) — repo-wide `task ci` (hygiene + per-language lint +
  test), self-discovering and green before any code lands.
- [`security-scan.yml`](../../.github/workflows/security-scan.yml) — supply-chain scanning, all
  three gates **blocking on HIGH,CRITICAL**: **Trivy `fs`** (dependency + secret) +
  **`govulncheck`** over every Go module + **Trivy `config`** (IaC misconfig — Helm/k8s/Actions/
  Dockerfiles), the last flipped from report-only once #89 triaged the pre-existing baseline (see
  the repo-root [`.trivyignore`](../../.trivyignore) for the individually-justified exceptions).
  Trivy cannot render the umbrella chart, so the `config` job also scans what the charts render
  ([`scan-rendered-charts.sh`](../../scripts/scan-rendered-charts.sh), `#972`), where a pod that may
  run as root fails too. This is the scanning stage EPIC-14 #89 shares and tunes.
- [`build-publish.yml`](../../.github/workflows/build-publish.yml) — a `detect` job emits a matrix
  of only the changed directories containing a `Dockerfile`; each builds → **Trivy image scan** →
  on merge to `main`, publishes to **ghcr.io** tagged by commit. **Active**: `client/` and all four
  domain services (`identity`/`organizations`/`apiaries`/`sync`) each ship a `Dockerfile`, so the
  matrix builds real components on every change. macOS/iOS runners are deferred to M5 /
  EPIC-15 (a disabled placeholder job records this).
- [`image-rescan.yml`](../../.github/workflows/image-rescan.yml) — weekly **Trivy scan of the
  images each environment runs** (the tags in the gitops repo). A HIGH/CRITICAL with a fix, or an
  image that could not be scanned, opens or updates **one issue** assigned to the repository owner;
  a clean scan closes it. The issue shows a deadline per finding, counted from the first scan that
  saw a fix: critical 7 days, high 30. Everything else waits for the monthly update. The third-party
  images that run are scanned too, and get one line per image to move
  ([maintenance.md](../operations/maintenance.md#a-third-party-image-is-vulnerable)).
- [`helm-ci.yml`](../../.github/workflows/helm-ci.yml) — on any change under `infra/helm/**`:
  `helm dependency build`, `helm lint`, and `helm template` (base + each environment overlay) as a
  manifest-rendering dry-run. No live cluster is involved. It also fails if one of our pods would
  mount a ServiceAccount token (`scripts/check-pod-token-mount.sh`, `#865`): none of them calls the
  Kubernetes API.
- [`helm-e2e.yml`](../../.github/workflows/helm-e2e.yml) — the live-cluster counterpart (`#154`):
  stands up an ephemeral k3d cluster via `infra/cluster/up.sh`, installs the umbrella release, waits
  for Postgres/Authentik/the domain-service Deployments, runs `helm test` (the `postgres` PostGIS
  smoke-query hook), then the walking-skeleton Playwright e2e (`client/e2e`, NFR-TST-1, `#162`) —
  login → create → offline edit → sync → convergence → logout — against that same cluster, and
  tears the cluster down regardless of outcome. Like `helm-ci.yml` it runs on every PR/push and
  checks path-relevance _inside_ the job (`dorny/paths-filter`) rather than on the trigger — so it
  can be a required check while still skipping the (minutes-long) live bring-up on PRs that don't
  touch `infra/helm/**`, `infra/cluster/**`, or `client/**`, reporting success in seconds for
  those. All images are built before the cluster exists, the web ones in background steps
  alongside the service ones; the CSP browser proof runs next, while port 8443 is still free for
  its stub, and only then does the cluster come up. The umbrella release then installs in the
  background while Authentik starts, once its Secret and ConfigMaps exist (`#1023`).
  The whole client tree gates the run (not just `client/e2e/**`) because the PWA image
  under test is built in-job from the PR's own checkout (`#236`) — a client-only PR that skipped
  the e2e would ship the one artifact the test exists to exercise unverified (`#245`).
- [`cnpg-operator.yml`](../../.github/workflows/cnpg-operator.yml) — the `postgres` chart alone, on
  the pinned CloudNativePG operator and the next one (`#890`): every database role must connect with
  its own grant on an existing database, on the same one after a pause and resume onto the newer
  operator (which must also keep its data), and on a new one. The existing database starts on an
  older image, and its PostGIS extension must follow the move to the chart's (`#1034`). Runs only
  when those files change; not a required check.
- [`backup-drill.yml`](../../.github/workflows/backup-drill.yml) — back up, restore to a point in
  time and switch backups off, for the app database and Authentik's (`NFR-DR-1`, `#92`), with the
  `postgres` and `authentik` charts and an object store inside the cluster, over TLS, with a storage
  key and an encryption key per database that must not reach the other's (`#1035`). It also replaces the
  databases', the operator's, cert-manager's and the backup plugin's certificates, runs the restore commands, has the
  watch read its store, gets overwritten files back with the runbook's commands, and
  measures the age of the newest stored data and the time of a restore. A second job replaces and
  revokes a site's certificate against a test ACME server (`#1103`). Weekly, and on PRs that change
  what it tests; not a required check.
- GitOps-manifest validation (`kubeconform` against the Flux CRD schemas) moved to the
  `beekeepingit-gitops` repo's own `gitops-ci.yml` when the manifests were split out (D-27/ADR-0018).
  That workflow's `chart-pin` job also asserts, on every gitops PR, that the staging and prod
  `beekeepingit` `GitRepository` is pinned to a release `tag:` (dev opts out by annotation) and
  that the umbrella `HelmRelease` sources its chart from it (`#611`).

Deploy is **not** done from CI: a published GitHub Release triggers CI to publish images and open a
tag-bump **pull request** against the GitOps state; it is merged and Flux reconciles (D-27,
[ADR-0018](../adr/0018-release-triggered-deploy-pipeline.md)) — see GitOps below.

### Web images: Content-Security-Policy

Both nginx web images send an **enforcing** `Content-Security-Policy` (#462, NFR-SEC-1). The policies
live in [`client/nginx.conf`](../../client/nginx.conf) and
[`admin/nginx.conf`](../../admin/nginx.conf); only `connect-src` differs per environment:

| Image    | `connect-src`                                                                             |
| -------- | ----------------------------------------------------------------------------------------- |
| `client` | `'self'`, the auth host, and the two map tile hosts (Esri, OpenStreetMap)                 |
| `admin`  | `'self'`, the auth host, and the app host (its API is on a different origin from the app) |

The hosts are filled in **when the image is built**, not when the container starts, because the
bundle inside already has its URLs compiled in: an image belongs to one environment, and a policy
chosen later could only disagree with it. `nginx.conf` holds `__CSP_OIDC_ORIGIN__` /
`__CSP_API_ORIGIN__`, each `Dockerfile` declares the matching `ARG` with **no default**, and
`render-csp.sh` fails the build when a value is missing, is not a plain `https://host[:port]`, or is
not an origin the bundle actually calls. There is no fallback to a dev host. In
`release-deploy.yml` the values are read back out of the URLs being baked in, so they are not another
copy to maintain.

What checks it:

- `client/e2e/csp/` runs both built images in a real browser behind a stub identity provider and API:
  sign-in, wasm, workers, sync connection, map tiles, offline boot, and negative controls that must
  be blocked. It runs in `helm-e2e.yml` before the cluster comes up.
- `client/e2e/tests/fixtures.ts` fails any cluster e2e test during which either app violated its
  policy.
- `scripts/check-web-image-hardening.sh` and `scripts/check-deploy-url-drift.sh` (in `task lint`) fail
  if a header goes back to Report-Only, an `ARG` gains a default, or a release build stops deriving
  the origins.

To allow a new host, add it to `connect-src` in `nginx.conf`: literally if it is the same everywhere,
or as a new `__CSP_*__` placeholder with its `ARG` and build argument if it is not.

### Web images: non-root on a read-only root filesystem

Both nginx web images run as uid 101 (#235, NFR-SEC-1), and their pods drop every capability and
mount the root filesystem read-only. An `emptyDir` at `/tmp` takes all nginx writes: the Dockerfiles
move the pid file there and `nginx.conf` the temp directories.

They still listen on port 80. The pod sets the sysctl `net.ipv4.ip_unprivileged_port_start=0`, part
of Kubernetes' safe set, so the Service, the routes and the NetworkPolicy did not move, and the
chart and the images need not change in the same instant: a new pod that cannot start (an older
image in the hardened pod, or the hardened image in an older pod on a kubelet that keeps low ports
privileged) never becomes ready, and the rolling update leaves the old one serving.

Every image build checks its config with `nginx -t`, `helm-e2e.yml` runs that again and the CSP
suite on both built images with the same restrictions, and `helm-ci.yml` requires those in every
rendered environment.

## GitOps (Flux)

The Flux manifests live in the separate
[`beekeepingit-gitops`](https://github.com/TiagoJVO/beekeepingit-gitops) repo (split out per
D-27/[ADR-0018](../adr/0018-release-triggered-deploy-pipeline.md)); Flux sources the umbrella
**chart** from this repo and the **manifests** (HelmReleases, per-env overrides) from there, and
reconciles them onto each cluster — a manual `helm install`/`upgrade` is no longer how `dev` gets
updated once a change merges. See that repo's README for layout and day-to-day operation, and
[ADR-0009](../adr/0009-gitops-flux.md) for why Flux and why hand-wired (not `flux bootstrap`).

**Release-triggered promotion** closes the CI/CD loop (D-27,
[ADR-0018](../adr/0018-release-triggered-deploy-pipeline.md), superseding the image-automation plan
in [ADR-0014](../adr/0014-cicd-pipeline.md) §4): a published Release makes CI build the release
version's images and open a promotion **PR** against the GitOps manifests; it is merged and Flux
reconciles. The AI agent merges it for staging without asking; for production it needs the user's yes
first. That PR moves **both halves of the release** — the image tags in `apps/<env>/` **and**
the `beekeepingit` `GitRepository`'s `ref` in `clusters/<env>/`, so the umbrella **chart** is taken
from the release rather than from `main` (the source `ref` is the only pin available: Flux ignores
`chart.spec.version` for a git source). A merge to `main` therefore changes **nothing** on a live
cluster; merging the promotion PR is the deploy, and reverting it rolls chart and images back
together (ADR-0018 addendum, 2026-08-31). Flux stays **read-only** — no image-automation
controllers, no standing git-write credential. `-rc` releases target `staging`; un-suffixed releases target `prod` behind the
`production-gate` GitHub Environment's approval. `dev` is out of this path (CI can't reach a local
cluster) and stays a manual `helm ... -f environments/dev.yaml` loop. The `-gate` environments only
record "approved to publish" — the plain `staging`/`production` environments on this repo instead
record the real deploy, created by `beekeepingit-gitops`'s `notify-deploy` workflow when the
tag-bump PR actually merges (ADR-0018 addendum).

## Not yet covered here

- Production-grade IdP (Authentik) flow/RBAC hardening (EPIC-14, `#15` — the `#84` seed is dev/CI-
  grade by design, see ADR-0010). Trusted-CA TLS for the gateway is now available (`gateway.
certManager.enabled`, cert-manager + Let's Encrypt, ADR-0017) and live on `staging` — `dev`
  still uses the self-signed cert, since a local k3d cluster has no public endpoint for an ACME
  challenge to reach.
- PowerSync's real org-scoped Sync Rules and per-org sync-token connector (`docs/architecture/sync.md`,
  ADR-0006) — `#22` ships a placeholder sync-config and an IdP-JWKS stopgap since
  `apiaries`/`organizations` don't exist until `#23`/`#106`.
