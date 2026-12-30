#!/usr/bin/env bash
# One-command bring-up for a Scaleway Kapsule cluster (D-26) — staging by
# default, prod via BK_CLUSTER_ENV=prod. Idempotent: safe to re-run against an
# already-provisioned cluster. Ends fully GitOps-bootstrapped (see below), so
# after this script Flux reconciles the environment on its own.
#
# Configuration/secrets come from the environment. For local runs put them in
# infra/cluster/.env (gitignored; loaded via env.sh — see .env.example for the
# full list). In CI (.github/workflows/cluster-ops.yml) the same variable names
# are injected from GitHub secrets/variables. GitHub secrets are write-only —
# a local run cannot read them back — hence the .env file for manual use.
#
# Prerequisites (done once by hand, not by this script):
#   - a Scaleway account with billing set up, in an EU region
#   - API credentials: either `scw init` (stores a local profile) or the
#     SCW_ACCESS_KEY / SCW_SECRET_KEY / SCW_DEFAULT_PROJECT_ID /
#     SCW_DEFAULT_ORGANIZATION_ID env vars (what CI uses — see
#     https://www.scaleway.com/en/docs/console/account/how-to/create-api-keys/)
#
# Optional dynamic DNS (D-27/Phase 5): set CF_API_TOKEN / CF_ZONE_ID /
# APP_HOST / AUTH_HOST (+ the optional ADMIN_HOST) and this script pushes
# Traefik's freshly-assigned LoadBalancer IP to Cloudflare on each bring-up.
# We deliberately do NOT reserve
# a static Scaleway IP (a held flexible IP bills ~EUR3/mo even while
# the cluster is torn down); dynamic DNS keeps the standing cost at zero.
# Skipped if CF_API_TOKEN is unset (then point DNS by hand from the summary
# printed at the end):
#   CF_API_TOKEN  Cloudflare token, scoped to Zone > DNS > Edit on the zone
#   CF_ZONE_ID    the zone's ID (Cloudflare dashboard -> the zone -> API section)
#   APP_HOST      e.g. beekeepingit-rc.melargil.pt
#   AUTH_HOST     e.g. auth.beekeepingit-rc.melargil.pt
#   ADMIN_HOST    OPTIONAL — the admin SPA's own origin (#449, ADR-0016),
#                 e.g. admin.beekeepingit-rc.melargil.pt. Unset simply skips
#                 that A record (#556).
# (STAGING_APP_HOST/STAGING_AUTH_HOST are accepted as legacy aliases; there
# has never been a STAGING_ADMIN_HOST, so ADMIN_HOST is the only spelling.)
#
# Optional database backup keys (#92, #1035, NFR-DR-1, NFR-SEC-1): a storage key and an encryption
# key per database, BACKUP_{APP,AUTHENTIK}_{ACCESS_KEY,SECRET_KEY,SSE_KEY}, made by
# scw-backup-setup.sh. All six or none. With them this script writes the Secrets
# `beekeepingit-backup-app` and `-authentik`; it never replaces the encryption key of a database
# that is being backed up. When the database is to be created anew while there are backups, it stops
# first: see BK_START_EMPTY below.
#
# Optional Authentik outbound-email relay credentials (#361, NFR-SEC-1): set
# AUTHENTIK_EMAIL_USERNAME / AUTHENTIK_EMAIL_PASSWORD and this script creates/
# updates the out-of-band `beekeepingit-authentik-email-credentials` Secret the
# authentik subchart merges into its config at render time (see that chart's
# config-secret.yaml — the cluster-state-not-git idiom; every other in-cluster
# secret is chart-generated and needs nothing from here). A new or changed login, like new
# Google sign-in credentials (step 4b), is rolled out at the end (#417, #983).
#
# GitOps bootstrap: applies the beekeepingit-gitops repo's clusters/<env>/
# (Flux GitRepository/Kustomizations + the cert-manager ClusterIssuer), so
# bring-up is genuinely one command — unlike dev-up.sh, which deliberately
# SKIPS bootstrap because a pre-merge dev loop must deploy the local checkout,
# not `main`. Staging/prod have the opposite need: they should track the gitops
# repo. Set SKIP_GITOPS_BOOTSTRAP=1 to opt out (e.g. debugging an unmerged
# chart against a fresh cluster).
#
# D-26 scope guard on prod: bring-up of the prod cluster is allowed (an empty
# cluster holds no user data), but deployments stay staging-grade until DR
# (D-40) and GDPR export/erasure (#90) land — don't cut a bare (non-rc)
# release onto it before those close.
#
# Gotcha - a stale DNSSEC DS record at the registry silently blocks cert issuance.
# Symptom: the cluster and app come up healthy and the HTTP-01 challenge shows
# Presented=true, but the Certificate stays `pending` and `kubectl describe
# challenge` reports the cert-manager self-check failing with
# `lookup <host> on 10.32.0.10:53: server misbehaving` (10.32.0.10 = CoreDNS).
# Not a cluster fault: if the registry publishes a DS whose key tag no longer
# matches the DNSKEY Cloudflare signs with, every validating resolver (1.1.1.1,
# 8.8.8.8, and CoreDNS's upstream) SERVFAILs, so the host resolves nowhere even
# though the Cloudflare A records are correct. Diagnose: `dig <d> NS @8.8.8.8
# +short` comes back empty, but `dig <d> SOA @1.1.1.1 +cd +short` (validation
# disabled) and a query against the zone's Cloudflare NS both answer => DNSSEC
# validation, not delegation; inspect the published DS with `dig <d> DS @1.1.1.1
# +cd +short`. The fix is registrar-side only - the DS lives at the registry, and
# nothing in Cloudflare or this cluster can remove it: drop the stale DS, or
# replace it with the one shown under Cloudflare DNS > Settings > DNSSEC.
# cert-manager then issues on its next retry. Note melargil.pt's Cloudflare zone
# lives on a separate Cloudflare account, so CF_API_TOKEN must belong to it.
set -euo pipefail

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=infra/cluster/scw-common.sh
. "$script_dir/scw-common.sh"
# shellcheck source=infra/cluster/scw-cluster-prereqs.sh
. "$script_dir/scw-cluster-prereqs.sh"
# The real store, always.
unset BK_BACKUP_OVERRIDE
# shellcheck source=infra/cluster/scw-backup-common.sh
. "$script_dir/scw-backup-common.sh"

namespace="beekeepingit-$env_name"
# DEV1-M (3vCPU/4GB) was the original default but proved insufficient on the
# first staging bring-up (D-26): the full stack (CNPG, Traefik, cert-manager,
# Flux's 6 controllers, Postgres, Authentik + its bundled Postgres, MinIO,
# PowerSync, PWA, 7 Go services) pushed memory *requests* alone to ~90% of
# allocatable, leaving no room for one-off Jobs (Authentik's blueprint-apply
# worker, MinIO's bucket-creation post-install hook) to even get scheduled —
# both sat Pending on "Insufficient memory" indefinitely. DEV1-L (4vCPU/8GB,
# ~€30.66/mo vs DEV1-M's ~€14.26/mo) gives real headroom instead of inching
# up; revisit down if usage stays low once the stack is stable.
node_type="${SCW_NODE_TYPE:-DEV1-L}"

app_host="${APP_HOST:-${STAGING_APP_HOST:-}}"
auth_host="${AUTH_HOST:-${STAGING_AUTH_HOST:-}}"
# Optional, unlike the two above (#556): `production-gate` has no ADMIN_HOST
# variable today, and hard-requiring one would break the next prod bring-up.
admin_host="${ADMIN_HOST:-}"

backup_keys=""
missing="$(missing_keys)"
if [ "$(wc -w <<<"$missing")" = 0 ]; then
  backup_keys=1
  for database in "${backup_paths[@]}"; do
    name="BACKUP_${database^^}_SSE_KEY"
    if ! is_sse_key "${!name}"; then
      echo "error: $name is not an encryption key: 32 bytes in base64" >&2
      exit 1
    fi
  done
  if same_key "$BACKUP_APP_SSE_KEY" "$BACKUP_AUTHENTIK_SSE_KEY"; then
    echo "error: BACKUP_APP_SSE_KEY and BACKUP_AUTHENTIK_SSE_KEY are the same key: each database has its own" >&2
    exit 1
  fi
elif [ "$(wc -w <<<"$missing")" != 6 ]; then
  echo "error: set all six backup keys or none; not set: ${missing% }" >&2
  exit 1
fi

# scw itself was already checked by scw-common.sh above.
for bin in kubectl helm flux yq python3; do
  if ! command -v "$bin" >/dev/null 2>&1; then
    echo "error: '$bin' not found on PATH" >&2
    exit 1
  fi
done

# Resolve the GitOps checkout for step 6 UP FRONT, so a missing/broken
# clusters/<env>/ fails here — before any billed Scaleway resource exists —
# rather than stranding a half-provisioned cluster on the last step.
gitops_dir=""
if [ "${SKIP_GITOPS_BOOTSTRAP:-}" != "1" ]; then
  gitops_dir="$("$script_dir/gitops-dir.sh")"
  if [ ! -d "$gitops_dir/clusters/$env_name" ]; then
    echo "error: '$gitops_dir/clusters/$env_name' does not exist — the beekeepingit-gitops repo has no $env_name bootstrap manifests (set SKIP_GITOPS_BOOTSTRAP=1 to bring the cluster up without them)" >&2
    exit 1
  fi
fi

# A new database must not start empty over backups (#92): empty_start_problem says why not. It is
# asked before anything billed exists, and again below for a cluster left without its database.
empty_start=""
if [ "${SKIP_GITOPS_BOOTSTRAP:-}" != "1" ]; then
  # When it cannot tell (the store does not answer), that stops a new database only.
  empty_start="$(empty_start_problem "$gitops_dir/apps/$env_name/beekeepingit-helmrelease.yaml")" ||
    empty_start="cannot tell whether there are backups (see the error above)"
fi

# 1. Create (or find) the cluster.
cluster_id="$(scw k8s cluster list name="$cluster_name" region="$region" -o template='{{ .ID }}' 2>/dev/null || true)"
if [ -z "$cluster_id" ] && [ -n "$empty_start" ]; then
  echo "error: not creating '$cluster_name': $empty_start" >&2
  exit 1
fi
if [ -n "$cluster_id" ]; then
  echo "cluster '$cluster_name' already exists (id $cluster_id) in $region — reusing it"
else
  # Look up the latest supported version instead of hardcoding one:
  # Kapsule only supports the last ~3 minor releases (~12mo each per
  # https://www.scaleway.com/en/docs/kubernetes/reference-content/version-support-policy/),
  # so a pinned constant here would eventually create a cluster with a
  # rejected version. Override with SCW_K8S_VERSION if you want a specific
  # one instead (e.g. to match an existing cluster's version during upgrade
  # testing).
  k8s_version="${SCW_K8S_VERSION:-}"
  if [ -z "$k8s_version" ]; then
    k8s_version="$(scw k8s version list -o template='{{ .Name }}' | sort -V | tail -1)"
    echo "no SCW_K8S_VERSION set — using latest supported version: $k8s_version"
  fi
  echo "creating cluster '$cluster_name' in $region (version $k8s_version, node type $node_type)"
  cluster_id="$(scw k8s cluster create \
    name="$cluster_name" \
    region="$region" \
    version="$k8s_version" \
    cni=cilium \
    pools.0.name=default \
    pools.0.node-type="$node_type" \
    pools.0.size=1 \
    pools.0.autohealing=true \
    pools.0.autoscaling=false \
    -o template='{{ .ID }}')"
  echo "waiting for cluster '$cluster_name' (id $cluster_id) to become ready — this takes a few minutes"
  scw k8s cluster wait "$cluster_id" region="$region"
fi

# 2. Fetch kubeconfig. `kubeconfig install` sets it as the active context
# itself — not forcing a guessed context name here since it isn't documented
# and getting it wrong would hard-fail this script right after cluster
# creation succeeds. Confirm the active context is the right one instead.
scw k8s kubeconfig install "$cluster_id" region="$region"
echo "active kubectl context: $(kubectl config current-context)"
kubectl cluster-info

# 3. Cluster-scoped prerequisites — mirrors infra/cluster/up.sh's CNPG
# install, plus two things k3d bundled for free that Kapsule doesn't: an
# ingress controller and cert-manager (dev only ever needed a self-signed
# cert; a real public staging host needs a trusted one — see
# charts/gateway/values.yaml's certManager.* values). Shared with
# scaleway-scale-up.sh (#539) — see scw-cluster-prereqs.sh.
install_cluster_prereqs

# The "rolled-out" mark on a credentials Secret says which value Authentik runs with (step 6).
email_secret=beekeepingit-authentik-email-credentials
google_secret=beekeepingit-authentik-google-credentials
login_hash() { printf '%s\0%s' "$1" "$2" | sha256sum | cut -d' ' -f1; }
rolled_out() {
  kubectl -n "$namespace" get secret "$1" --ignore-not-found \
    -o jsonpath='{.metadata.annotations.beekeepingit\.io/rolled-out}'
}
# Another value's mark is removed before the new one is stored, so a run that stops in between
# cannot leave it behind.
drop_old_mark() {
  local mark
  mark="$(rolled_out "$1")"
  [ -z "$mark" ] || [ "$mark" = "$2" ] ||
    kubectl -n "$namespace" annotate secret "$1" beekeepingit.io/rolled-out-
}
mark_rolled_out() {
  kubectl -n "$namespace" annotate secret "$1" "beekeepingit.io/rolled-out=$2" --overwrite
}

# 3b. The keys of the database backups (#92, #1035), which the chart's ObjectStores read once
# backups are on. Before the GitOps bootstrap, so that a restored database finds them. Same
# argv-safety as below.
#
# A database that is backed up writes with the key in its Secret. Another key would leave one folder
# written with two, and neither reads the whole of it.
for database in "${backup_paths[@]}"; do
  there="$(kubectl -n "$namespace" get secret "beekeepingit-backup-$database" --ignore-not-found \
    -o 'jsonpath={.data.SSE_KEY}' | base64 -d)"
  [ -n "$there" ] || continue
  name="BACKUP_${database^^}_SSE_KEY"
  if [ -n "${!name:-}" ] && same_key "${!name}" "$there"; then continue; fi
  backed_up=beekeepingit-postgres
  [ "$database" != authentik ] || backed_up=authentik-db
  plugin="$(kubectl -n "$namespace" get clusters.postgresql.cnpg.io "$backed_up" --ignore-not-found \
    -o 'jsonpath={.spec.plugins[?(@.name=="barman-cloud.cloudnative-pg.io")].parameters.serverName}')"
  if [ -n "$plugin" ]; then
    echo "error: $backed_up is being backed up, and $name is not the key its backups are written with (another one, or none, in GitHub).
  Lost or wrong in GitHub: put your key file in place, delete the secret if there is one, run scw-backup-setup.sh and answer 'use'.
  Replaced on purpose: switch backups off first (docs/operations/backups.md, \"Replace the encryption keys\")." >&2
    exit 1
  fi
  [ -z "$backup_keys" ] ||
    echo "the encryption key of the $database database is replaced in the cluster: the folders written so far open only with the old key's file"
done
if [ -n "$backup_keys" ]; then
  kubectl create namespace "$namespace" --dry-run=client -o yaml | kubectl apply -f -
  for database in "${backup_paths[@]}"; do
    echo "creating/updating the beekeepingit-backup-$database Secret in $namespace"
    access="BACKUP_${database^^}_ACCESS_KEY" secret="BACKUP_${database^^}_SECRET_KEY" sse="BACKUP_${database^^}_SSE_KEY"
    kubectl -n "$namespace" create secret generic "beekeepingit-backup-$database" \
      --from-file=ACCESS_KEY_ID=<(printf %s "${!access}") \
      --from-file=ACCESS_SECRET_KEY=<(printf %s "${!secret}") \
      --from-file=SSE_KEY=<(printf %s "${!sse}") \
      --dry-run=client -o yaml | kubectl apply -f -
  done
else
  echo "no backup keys set — skipping the backup Secrets (backups cannot be switched on without them)"
fi

# 4. Out-of-band Authentik email-relay credentials (#361, NFR-SEC-1) — the ONE
# in-cluster secret the chart can't generate (it's an external relay's
# credentials; everything else is lookup+randAlphaNum-generated in-cluster, see
# the chart's secret templates). Idempotent apply so a rotated password in the
# environment lands on re-run; the namespace is created here since Flux applies
# the release into it asynchronously later. Values never touch disk, logs, or
# any argv: `--from-file` + process substitution of the printf *builtin* keeps
# them off `ps`/`/proc/*/cmdline` (a `--from-literal` would not), and kubectl
# streams the composed Secret straight to the API.
if [ -n "${AUTHENTIK_EMAIL_USERNAME:-}" ] && [ -n "${AUTHENTIK_EMAIL_PASSWORD:-}" ]; then
  echo "creating/updating the beekeepingit-authentik-email-credentials Secret in $namespace"
  kubectl create namespace "$namespace" --dry-run=client -o yaml | kubectl apply -f -
  email_login="$(login_hash "$AUTHENTIK_EMAIL_USERNAME" "$AUTHENTIK_EMAIL_PASSWORD")"
  drop_old_mark "$email_secret" "$email_login"
  kubectl -n "$namespace" create secret generic beekeepingit-authentik-email-credentials \
    --from-file=username=<(printf %s "$AUTHENTIK_EMAIL_USERNAME") \
    --from-file=password=<(printf %s "$AUTHENTIK_EMAIL_PASSWORD") \
    --dry-run=client -o yaml | kubectl apply -f -
else
  echo "AUTHENTIK_EMAIL_USERNAME/AUTHENTIK_EMAIL_PASSWORD not set — skipping the email-relay Secret (no authenticated outbound email until it exists)"
  if [ -n "${GITHUB_ACTIONS:-}" ]; then
    echo "::warning::AUTHENTIK_EMAIL_USERNAME/AUTHENTIK_EMAIL_PASSWORD not set — the email-relay Secret was not written (#417)"
  fi
fi

# 4b. Out-of-band Google federation credentials (#363/#364, NFR-SEC-1) — the
# SECOND external credential in the same class as the relay above, provisioned the
# same way for the same reason: it belongs to an external provider, so the chart
# cannot generate it. Without this block the credentials are a manual `kubectl`
# step that a cluster rebuild silently drops — \"Continue with Google\" would just
# stop appearing, with nothing failing to explain why (the blueprint entry is
# `conditions:`-gated on these values, so an absent Secret is a clean no-op by
# design, not an error).
#
# Same argv-safety as above: `--from-file` + process substitution of the printf
# BUILTIN keeps the client secret out of `ps`/`/proc/*/cmdline`, which
# `--from-literal` would not. Same idempotent apply, so a rotated client secret
# lands on re-run.
#
# The key names (`client-id`/`client-secret`) are the contract with
# charts/authentik/templates/config-secret.yaml, which merges them into
# `beekeepingit-authentik-config` as BEEKEEPINGIT_GOOGLE_CLIENT_ID/_SECRET — the
# env the blueprint's `!Env` tags read at import time. The Google-side half (OAuth
# client + the exact redirect URI) is documented in this directory's README.
if [ -n "${AUTHENTIK_GOOGLE_CLIENT_ID:-}" ] && [ -n "${AUTHENTIK_GOOGLE_CLIENT_SECRET:-}" ]; then
  echo "creating/updating the beekeepingit-authentik-google-credentials Secret in $namespace"
  kubectl create namespace "$namespace" --dry-run=client -o yaml | kubectl apply -f -
  google_login="$(login_hash "$AUTHENTIK_GOOGLE_CLIENT_ID" "$AUTHENTIK_GOOGLE_CLIENT_SECRET")"
  drop_old_mark "$google_secret" "$google_login"
  kubectl -n "$namespace" create secret generic beekeepingit-authentik-google-credentials \
    --from-file=client-id=<(printf %s "$AUTHENTIK_GOOGLE_CLIENT_ID") \
    --from-file=client-secret=<(printf %s "$AUTHENTIK_GOOGLE_CLIENT_SECRET") \
    --dry-run=client -o yaml | kubectl apply -f -
else
  echo "AUTHENTIK_GOOGLE_CLIENT_ID/AUTHENTIK_GOOGLE_CLIENT_SECRET not set — skipping the Google federation Secret (no Continue-with-Google button until it exists, by design)"
fi

# 4b-bis. First credentials of the platform operator (#899), optional. With nothing set the chart
# generates a random password. Read by the chart when it first creates the account, and ignored
# afterwards. Same argv-safety as above. Authentik needs no restart for it: the pods never read it.
if [ -n "${PLATFORM_OPERATOR_EMAIL:-}" ] || [ -n "${PLATFORM_OPERATOR_PASSWORD:-}" ]; then
  if [ -n "${PLATFORM_OPERATOR_PASSWORD:-}" ] && [ "${#PLATFORM_OPERATOR_PASSWORD}" -lt 16 ]; then
    echo "error: PLATFORM_OPERATOR_PASSWORD must have at least 16 characters" >&2
    exit 1
  fi
  # Same rule as the chart, which would otherwise refuse to render and block the whole release.
  if [ -n "${PLATFORM_OPERATOR_EMAIL:-}" ] &&
    ! [[ "$PLATFORM_OPERATOR_EMAIL" =~ ^[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+$ ]]; then
    echo "error: PLATFORM_OPERATOR_EMAIL must be a plain email address" >&2
    exit 1
  fi
  echo "creating/updating the beekeepingit-authentik-operator-credentials Secret in $namespace"
  kubectl create namespace "$namespace" --dry-run=client -o yaml | kubectl apply -f -
  kubectl -n "$namespace" create secret generic beekeepingit-authentik-operator-credentials \
    --from-file=email=<(printf %s "${PLATFORM_OPERATOR_EMAIL:-}") \
    --from-file=password=<(printf %s "${PLATFORM_OPERATOR_PASSWORD:-}") \
    --dry-run=client -o yaml | kubectl apply -f -
else
  echo "PLATFORM_OPERATOR_EMAIL/PLATFORM_OPERATOR_PASSWORD not set — the chart generates the platform operator's password (infra/README.md)"
fi

# 5. GitOps bootstrap — apply the gitops repo's clusters/<env>/ (Flux
# GitRepository/Kustomizations + the cert-manager ClusterIssuer). Idempotent;
# from here Flux reconciles the umbrella release + Authentik/MinIO on its own,
# and deploys are promoted via release-deploy.yml's tag-bump PRs (D-27).
if [ "${SKIP_GITOPS_BOOTSTRAP:-}" != "1" ]; then
  # $gitops_dir was resolved (and clusters/<env>/ existence-checked) up front,
  # before any billed resource was created.
  # A first run that stopped half-way leaves a cluster without a database: still a rebuild.
  if [ -n "$empty_start" ]; then
    database="$(kubectl -n "$namespace" get clusters.postgresql.cnpg.io beekeepingit-postgres --ignore-not-found -o name)"
    if [ -z "$database" ]; then
      echo "error: not deploying the database: $empty_start" >&2
      exit 1
    fi
  fi
  echo "bootstrapping GitOps from the beekeepingit-gitops repo (clusters/$env_name/)"
  kubectl apply -f "$gitops_dir/clusters/$env_name/"
else
  echo "SKIP_GITOPS_BOOTSTRAP=1 — skipping the GitOps bootstrap (apply clusters/$env_name/ yourself when ready)"
fi

# 6. Roll out a new email login (#417) or new Google credentials (#983). The chart copies both
# into Authentik's config when it renders, so the release is reconciled BEFORE the pods restart;
# organizations reads the email Secret itself. Kubernetes does not restart pods when a Secret
# changes. Each Secret's marker is written only when all of this worked, so a run that failed is
# finished by the next one.
new_email=""
new_google=""
if [ -n "${email_login:-}" ] && [ "$(rolled_out "$email_secret")" != "$email_login" ]; then
  new_email=1
fi
if [ -n "${google_login:-}" ] && [ "$(rolled_out "$google_secret")" != "$google_login" ]; then
  new_google=1
fi
if [ -n "$new_email$new_google" ]; then
  release="$(kubectl -n flux-system get helmrelease beekeepingit --ignore-not-found -o name)"
  if [ -z "$release" ]; then
    echo "the beekeepingit release is not there yet — it starts with these credentials"
  else
    echo "rolling out the new credentials"
    flux reconcile helmrelease beekeepingit -n flux-system --force
    for deployment in authentik-server authentik-worker ${new_email:+organizations}; do
      found="$(kubectl -n "$namespace" get deployment "$deployment" --ignore-not-found -o name)"
      if [ -n "$found" ]; then
        kubectl -n "$namespace" rollout restart "deployment/$deployment"
      fi
    done
    # The old worker may have applied the new blueprint file with the old values before it
    # stopped, and Authentik then skips that file. So it is applied again by the new worker.
    if [ -n "$new_google" ]; then
      # Assigned first: inside `[ -n "$(...)" ]` a failed look-up would read as "no worker".
      worker="$(kubectl -n "$namespace" get deployment authentik-worker --ignore-not-found -o name)"
      if [ -n "$worker" ]; then
        kubectl -n "$namespace" rollout status deployment/authentik-worker --timeout=10m
        "$script_dir/scw-blueprint-retry.sh" "$namespace" --apply
      fi
    fi
    if [ -n "$new_email" ]; then mark_rolled_out "$email_secret" "$email_login"; fi
    if [ -n "$new_google" ]; then mark_rolled_out "$google_secret" "$google_login"; fi
  fi
fi

cat <<EOF

Cluster '$cluster_name' ($env_name) ready.

- DNS: if CF_API_TOKEN was set, the A records for the app/auth hosts — and
  the admin host, when ADMIN_HOST is set — were pushed to Cloudflare above.
  Otherwise point them at Traefik's LoadBalancer IP manually:

    kubectl -n traefik get svc traefik -o jsonpath='{.status.loadBalancer.ingress[0].ip}'

- GitOps: clusters/$env_name/ was applied (unless SKIP_GITOPS_BOOTSTRAP=1), so
  Flux now reconciles the environment from the beekeepingit-gitops repo —
  including the cert-manager ClusterIssuer. Watch it converge with:

    flux get kustomizations --watch

EOF

# Our Authentik blueprint (#956): one more apply if a deadlock stopped it. Never fails.
if [ "${SKIP_GITOPS_BOOTSTRAP:-}" != "1" ]; then
  "$script_dir/scw-blueprint-retry.sh" "$namespace" || true
fi
