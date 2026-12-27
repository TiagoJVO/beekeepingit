#!/usr/bin/env bash
# Tests infra/cluster/authentik-release.sh (NFR-SEC-1, D-7, #1003): whatever chart version and
# image tag the gitops manifest pins, CI and dev-up.sh install the version this repository names,
# and the check refuses a pod that runs another one. Needs kubectl, no cluster.
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
release="$root/infra/cluster/authentik-release.sh"
version="$(sed -n 's/^appVersion: "\(.*\)"/\1/p' "$root/infra/helm/beekeepingit/charts/authentik/Chart.yaml")"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
failed=0

check() { # <label> <command...>
  local label="$1"
  shift
  if "$@" >/dev/null 2>&1; then echo "ok   $label"; else
    echo "FAIL $label"
    failed=1
  fi
}
has() { grep -qF -- "$1" "$work/out.yaml"; }
lacks() { ! has "$1"; }

cat >"$work/release.yaml" <<'YAML'
apiVersion: source.toolkit.fluxcd.io/v1
kind: HelmRepository
metadata:
  name: authentik
  namespace: flux-system
spec:
  url: https://charts.goauthentik.io
---
apiVersion: helm.toolkit.fluxcd.io/v2
kind: HelmRelease
metadata:
  name: authentik
  namespace: flux-system
spec:
  dependsOn:
    - name: beekeepingit
  chart:
    spec:
      chart: authentik
      version: "2000.1.1"
      sourceRef:
        kind: HelmRepository
        name: authentik
  values:
    global:
      image:
        tag: "2000.1.2"
      security: { allowInsecureImages: true }
    server:
      replicas: 1
YAML

"$release" manifest "$work/release.yaml" >"$work/out.yaml"
check "the chart version is ours" has "version: $version"
check "the image tag is ours" has "tag: $version"
check "no other version is left" lacks "2000.1"
check "dependsOn is removed" lacks dependsOn
check "the other values stay" has "allowInsecureImages: true"
# CI and dev-up.sh run Authentik on its own CNPG cluster (#92), which dev.yaml turns on.
check "the bundled Postgres is off" has "enabled: false"
check "dev.yaml gives Authentik its own database" \
  grep -qE '^  authentikCnpgCluster: true$' "$root/infra/helm/beekeepingit/environments/dev.yaml"
check "the chart repository stays" has "kind: HelmRepository"

# A stand-in kubectl: answers the image and the version a pod reports.
cat >"$work/kubectl" <<'SH'
#!/usr/bin/env bash
case " $* " in
  *" exec "*) echo "$STUB_RUNNING" ;;
  *) echo "ghcr.io/goauthentik/server:$STUB_IMAGE" ;;
esac
SH
chmod +x "$work/kubectl"
runs() { KUBECTL="$work/kubectl" STUB_IMAGE="$1" STUB_RUNNING="$2" "$release" check -n beekeepingit-dev; }
differs() { ! runs "$1" "$2"; }

check "the right version passes" runs "$version" "$version"
check "another image tag is refused" differs 2000.1.2 "$version"
check "another running version is refused" differs "$version" 2000.1.2

[ "$failed" = 0 ]
