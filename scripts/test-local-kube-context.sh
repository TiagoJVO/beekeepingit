#!/usr/bin/env bash
# Behaviour suite for the kube context the local dev scripts act on (#914,
# NFR-ARC-3, NFR-SEC-1): infra/cluster/dev-{up,down}.sh, and the up.sh/down.sh
# they call, must only ever reach the local k3d cluster, even when the active
# kube context is a remote one or changes while they run.
#
# Deterministic and offline: every tool that could reach a cluster is a stub that
# logs the context it would have used. The stubs' active context is always a
# remote one: `kubectl config use-context` is accepted but has no effect, as if
# another shell switched it straight back. The scripts are COPIED to a temp dir, so
# a developer's infra/cluster/.env is never loaded.
#
# Run by `task repo:local-kube-context` -> `task repo:lint`.
# Exit codes: 0 = the scripts behave, 1 = a case did not.
set -euo pipefail

repo_root="$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)"
tmp="$(mktemp -d)"
trap 'rm -rf "${tmp}"' EXIT

mkdir -p "${tmp}/bin" "${tmp}/home" "${tmp}/infra/cluster" "${tmp}/gitops/apps/dev"
cp "${repo_root}"/infra/cluster/*.sh "${tmp}/infra/cluster/"
# authentik-release.sh reads our Authentik version from the chart (#1003).
mkdir -p "${tmp}/infra/helm/beekeepingit/charts/authentik"
printf 'appVersion: "1.2.3"\n' >"${tmp}/infra/helm/beekeepingit/charts/authentik/Chart.yaml"
for f in authentik minio; do
  printf 'kind: HelmRelease\n' >"${tmp}/gitops/apps/dev/${f}-helmrelease.yaml"
done

# One stub for the three clients: logs `<context>|<tool> <args>`.
cat >"${tmp}/bin/kubectl" <<'STUB'
#!/usr/bin/env bash
set -euo pipefail
tool="${0##*/}" context=remote args=()
while [ $# -gt 0 ]; do
  case "$tool $1" in
    "kubectl --context" | "flux --context" | "helm --kube-context") context="$2"; shift ;;
    "kubectl --context="* | "flux --context="* | "helm --kube-context="*) context="${1#*=}" ;;
    *) args+=("$1") ;;
  esac
  shift
done
case "$tool ${args[*]}" in
  # These two never reach a cluster.
  "kubectl config use-context k3d-beekeeping" | "helm dependency build "*) exit 0 ;;
  "kubectl kustomize "*) exit 0 ;;
  "kubectl apply -f -") cat >/dev/null ;;
  "kubectl get --raw=/readyz") echo ok ;;
  "kubectl "*" get pod "*) echo "a-pod 1/1 Running" ;;
  *"get deployment/authentik-"*) echo "ghcr.io/goauthentik/server:1.2.3" ;;
  *"exec deployment/authentik-"*) echo "1.2.3" ;;
esac
echo "$context|$tool ${args[*]}" >>"$CALLS"
STUB
cp "${tmp}/bin/kubectl" "${tmp}/bin/helm"
cp "${tmp}/bin/kubectl" "${tmp}/bin/flux"
# k3d acts on a cluster by name, not through the kube context.
cat >"${tmp}/bin/k3d" <<'STUB'
#!/usr/bin/env bash
echo "k3d-beekeeping|k3d $*" >>"$CALLS"
STUB
for bin in docker git flock; do
  printf '#!/usr/bin/env bash\n' >"${tmp}/bin/${bin}"
done
chmod +x "${tmp}"/bin/*

# Never fall through to a real client.
for bin in kubectl helm flux k3d docker git flock; do
  if [ "$(PATH="${tmp}/bin:${PATH}" command -v "${bin}")" != "${tmp}/bin/${bin}" ]; then
    echo "✗ [local-kube-context-test] the '${bin}' stub is not first on PATH" >&2
    exit 1
  fi
done

failures=0
fail() {
  printf '✗ [local-kube-context-test] %s\n' "$1" >&2
  failures=$((failures + 1))
}

# check <script> <call>... — runs the script, then requires every call to have
# named the local context, and each <call> (a substring) to have been made.
check() {
  local script="$1" call stray
  shift
  export CALLS="${tmp}/${script}.calls"
  : >"${CALLS}"
  if ! env -i PATH="${tmp}/bin:${PATH}" HOME="${tmp}/home" KUBECONFIG=/dev/null \
    CALLS="${CALLS}" BEEKEEPINGIT_GITOPS_DIR="${tmp}/gitops" \
    bash "${tmp}/infra/cluster/${script}" >"${tmp}/out" 2>&1; then
    fail "${script} failed; output was:"
    sed 's/^/    /' "${tmp}/out" >&2
  fi
  stray="$(grep -v '^k3d-beekeeping|' "${CALLS}" || true)"
  if [ -n "${stray}" ]; then
    fail "${script} did not name the local context in:"
    printf '%s\n' "${stray}" | sed 's/^/    /' >&2
  fi
  for call in "$@"; do
    grep -qF -- "${call}" "${CALLS}" || fail "${script} never ran '${call}'"
  done
}

check dev-down.sh \
  "kubectl delete" \
  "helm uninstall beekeepingit" \
  "k3d cluster delete beekeeping"
check dev-up.sh \
  "helm upgrade --install cnpg-operator" \
  "flux install" \
  "helm upgrade --install beekeepingit" \
  "kubectl apply -f -" \
  "exec deployment/authentik-worker" \
  "helm test beekeepingit"

if [ "${failures}" -gt 0 ]; then
  exit 1
fi
printf '✓ [local-kube-context-test] dev-up.sh and dev-down.sh only reach the local cluster\n'
