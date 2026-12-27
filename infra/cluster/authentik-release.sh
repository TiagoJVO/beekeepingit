#!/usr/bin/env bash
# The Authentik version CI and dev-up.sh install is the `appVersion` of charts/authentik, not what
# the gitops repository pins, so a change of version is tested by its own pull request
# (NFR-SEC-1, D-7, #1003). Tested by scripts/test-authentik-release.sh.
#
#   authentik-release.sh manifest <gitops authentik-helmrelease.yaml>
#       Prints that manifest without `dependsOn`, with chart and image at our version, and without
#       the bundled Postgres: environments/dev.yaml gives Authentik its own CNPG cluster (#92).
#   authentik-release.sh check <kubectl options...>
#       Fails unless the server and the worker run our version.
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
chart="$here/../helm/beekeepingit/charts/authentik/Chart.yaml"
version="$(sed -n 's/^appVersion: "\(.*\)"/\1/p' "$chart")"
: "${version:?no appVersion in the authentik chart}"
kubectl="${KUBECTL:-kubectl}"

manifest() {
  local work
  work="$(mktemp -d)"
  trap 'rm -rf "$work"' RETURN
  cp "$1" "$work/release.yaml"
  cat >"$work/kustomization.yaml" <<YAML
resources: [release.yaml]
patches:
  - patch: |-
      apiVersion: helm.toolkit.fluxcd.io/v2
      kind: HelmRelease
      metadata: { name: authentik, namespace: flux-system }
      spec:
        dependsOn: null
        chart: { spec: { version: "$version" } }
        values: { global: { image: { tag: "$version" } }, postgresql: { enabled: false } }
YAML
  "$kubectl" kustomize "$work"
}

running() {
  local deploy image reported failed=0
  for deploy in authentik-server authentik-worker; do
    image="$("$kubectl" "$@" get "deployment/$deploy" \
      -o 'jsonpath={.spec.template.spec.containers[0].image}')"
    reported="$("$kubectl" "$@" exec "deployment/$deploy" -- \
      python -c 'from authentik import VERSION; print(VERSION)')"
    echo "$deploy: image $image, running $reported"
    if [ "${image##*:}" != "$version" ] || [ "$reported" != "$version" ]; then
      echo "::error::$deploy does not run authentik $version"
      failed=1
    fi
  done
  return "$failed"
}

case "${1:-}" in
  manifest) manifest "$2" ;;
  check)
    shift
    running "$@"
    ;;
  *)
    echo "usage: $0 manifest <file> | check <kubectl options...>" >&2
    exit 2
    ;;
esac
