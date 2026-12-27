#!/usr/bin/env bash
# FULL, PERMANENT teardown for a Scaleway Kapsule cluster (D-26) — staging by
# default, prod via BK_CLUSTER_ENV=prod. Deletes the cluster, its node pool,
# AND its block-storage volumes + Load Balancers (with-additional-resources),
# so re-running scaleway-up.sh starts from a genuinely clean, empty state.
# This is a real, billed cloud resource — unlike the local k3d teardown,
# there is no "just recreate it" safety net if this is run by mistake against
# a cluster holding anything you care about. (cluster-ops.yml adds a
# type-the-cluster-name confirmation in front of this for exactly that
# reason.)
#
# For routine "stop paying for compute between sessions" teardown that KEEPS
# all data (Postgres/Authentik/MinIO volumes, Flux state) intact, use
# scaleway-scale-down.sh instead (#539) — this script is for when you
# actually want to destroy the environment, not pause it.
#
# The Cloudflare A records bring-up pushed are deleted FIRST, while the
# LoadBalancer IP they point at is still ours (#614). If that fails, or the IP
# can't be read from the cluster, the script stops before destroying anything.
# Skipped when CF_API_TOKEN is unset — which is also the way past a cluster too
# broken to answer: run with an empty CF_API_TOKEN and remove the records by
# hand (infra/README.md).
#
# Credentials come from the environment, same as scaleway-up.sh: a `scw init`
# profile, or SCW_ACCESS_KEY/SCW_SECRET_KEY/... env vars — locally via
# infra/cluster/.env (see .env.example), in CI via GitHub secrets.
set -euo pipefail

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=infra/cluster/scw-common.sh
. "$script_dir/scw-common.sh"
# shellcheck source=infra/cluster/scw-cloudflare-dns.sh
. "$script_dir/scw-cloudflare-dns.sh"

# No `2>/dev/null || true`: a failed lookup must not pass for "does not exist".
cluster_id="$(scw k8s cluster list name="$cluster_name" region="$region" -o template='{{ .ID }}')"

# The Kubernetes API only answers while a pool exists (#554), so a paused
# cluster has no LoadBalancer IP to read. Without a token there is no DNS step,
# hence no need for kubectl either.
lb_ips=""
if [ -n "$cluster_id" ] && [ -n "${CF_API_TOKEN:-}" ]; then
  pool_ids="$(scw k8s pool list cluster-id="$cluster_id" region="$region" -o template='{{ .ID }}')"
  if [ -n "$pool_ids" ]; then
    command -v kubectl >/dev/null 2>&1 || {
      echo "error: 'kubectl' not found on PATH (needed to read the LoadBalancer IP)" >&2
      exit 1
    }
    scw k8s kubeconfig install "$cluster_id" region="$region"
    if ! lb_ips="$(cluster_lb_ips)"; then
      echo "error: could not read the LoadBalancer IP from '$cluster_name' — nothing was destroyed. See infra/README.md to destroy without the DNS cleanup" >&2
      exit 1
    fi
  fi
fi
if ! remove_dns_records "$lb_ips"; then
  echo "error: DNS cleanup failed — nothing was destroyed, but some DNS records may already be gone. Re-run this script, or scaleway-up.sh to restore them; see infra/README.md to destroy without it" >&2
  exit 1
fi

if [ -n "$cluster_id" ]; then
  echo "deleting cluster '$cluster_name' (id $cluster_id) in $region — this also deletes its node pool(s)"
  # --wait: until the cluster is gone (10 minutes at most), or a following scaleway-up.sh finds
  # the dying one and reuses it.
  scw k8s cluster delete "$cluster_id" region="$region" with-additional-resources=true --wait
  echo "cluster '$cluster_name' is deleted"
else
  echo "cluster '$cluster_name' does not exist in $region — nothing to do"
fi
echo "Database backups stay in their own Scaleway project until they expire. If they are on, or some are"
echo "stored, the next bring-up stops until gitops restores them or you confirm an empty start"
echo "(docs/operations/backups.md)."
echo "DNS: $dns_summary"
echo "Email: the Scaleway sending domain, its API key and its DNS records stay (infra/README.md)"
fail_if_dns_kept
