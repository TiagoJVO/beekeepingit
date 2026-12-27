#!/usr/bin/env bash
# Render, without a cluster, what one environment runs besides our own images, so that
# image-rescan.py can list the third-party images in it (#994, NFR-SEC-1).
#
#   render-third-party.sh <env> <gitops checkout> <out folder>    (run from the repository root)
#
# One <out>/<source>.yaml per chart, and one for Flux. What cannot be rendered leaves <source>.failed,
# which the report shows as not scanned.
set -euo pipefail

env="$1" gitops="$2" out="$3"
mkdir -p "$out"
out="$(cd "$out" && pwd)"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

# render <source> <command...>
render() {
  local source="$1" status
  shift
  # Not `if ! "$@"`: bash ignores `set -e` inside a condition, so a failed step would be overlooked.
  set +e
  (
    set -e
    "$@"
  ) >"$out/$source.yaml"
  status=$?
  set -e
  if [ "$status" -ne 0 ]; then
    rm -f "$out/$source.yaml"
    touch "$out/$source.failed"
    echo "::error::could not render $source for $env"
  fi
}

# Our umbrella chart at the tag this environment's Flux follows, with its values in gitops.
umbrella() {
  tag="$(yq 'select(.kind == "GitRepository" and .metadata.name == "beekeepingit") | .spec.ref.tag' \
    "$gitops/clusters/$env/flux-system.yaml")"
  git fetch --quiet origin "refs/tags/$tag"
  git archive FETCH_HEAD infra/helm/beekeepingit | tar -x -C "$work"
  helm dependency build "$work/infra/helm/beekeepingit" >&2
  yq 'select(.kind == "HelmRelease") | .spec.values' "$gitops/apps/$env/beekeepingit-helmrelease.yaml" \
    >"$work/beekeepingit.yaml"
  helm template beekeepingit "$work/infra/helm/beekeepingit" --skip-tests -f "$work/beekeepingit.yaml"
}

# A chart that gitops installs from a Helm repository.
from_gitops() {
  release="$gitops/apps/$env/$1-helmrelease.yaml"
  url="$(yq 'select(.kind == "HelmRepository") | .spec.url' "$release")"
  chart="$(yq 'select(.kind == "HelmRelease") | .spec.chart.spec.chart' "$release")"
  version="$(yq 'select(.kind == "HelmRelease") | .spec.chart.spec.version' "$release")"
  yq 'select(.kind == "HelmRelease") | .spec.values' "$release" >"$work/$1.yaml"
  helm template "$1" "$chart" --repo "$url" --version "$version" --skip-tests -f "$work/$1.yaml"
}

# An operator that the cluster scripts install, at the version pinned there.
from_cluster_script() {
  release="$1"
  shift
  version="$(awk -v start="upgrade --install $release " '
    index($0, start) { on = 1 }
    on && match($0, /--version [^ ]+/) { print substr($0, RSTART + 10, RLENGTH - 10); exit }
    on && !/\\$/ { exit }' infra/cluster/scw-cluster-prereqs.sh)"
  # Without a pin, helm would render the newest chart, not the one that runs.
  [ -n "$version" ] || {
    echo "no version pinned for $release" >&2
    exit 1
  }
  helm template "$release" "$@" --version "$version" --skip-tests
}

render beekeepingit umbrella
render authentik from_gitops authentik
render minio from_gitops minio
render cnpg-operator from_cluster_script cnpg-operator oci://ghcr.io/cloudnative-pg/charts/cloudnative-pg
render traefik from_cluster_script traefik traefik --repo https://traefik.github.io/charts
render cert-manager from_cluster_script cert-manager cert-manager --repo https://charts.jetstack.io \
  --set crds.enabled=true
render plugin-barman-cloud from_cluster_script plugin-barman-cloud \
  oci://ghcr.io/cloudnative-pg/charts/plugin-barman-cloud
# The controllers of `flux install`, as the cluster scripts run it, with the CLI that mise.toml pins.
render flux flux install --export
