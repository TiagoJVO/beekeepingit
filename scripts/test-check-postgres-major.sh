#!/usr/bin/env bash
# Behaviour of scripts/check-postgres-major.sh (#92). No network.
#
# Run by `task repo:postgres-major` -> `task repo:lint`.
set -euo pipefail

repo_root="$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)"
tmp="$(mktemp -d)"
trap 'rm -rf "${tmp}"' EXIT
chart="${tmp}/infra/helm/beekeepingit"
mkdir -p "${chart}/charts/postgres"
major="$(sed -n 's/^major=\([0-9]*\)$/\1/p' "${repo_root}/scripts/check-postgres-major.sh")"
failures=0

# images <umbrella tag> <subchart tag>
images() {
  printf 'postgres:\n  image: ghcr.io/cloudnative-pg/postgis:%s\n' "$1" >"${chart}/values.yaml"
  printf 'image: ghcr.io/cloudnative-pg/postgis:%s\n' "$2" >"${chart}/charts/postgres/values.yaml"
}
# expect <ok|fail> <name>
expect() {
  local got=ok
  bash "${repo_root}/scripts/check-postgres-major.sh" "${tmp}" >"${tmp}/out" 2>&1 || got=fail
  if [ "${got}" != "$1" ]; then
    printf '✗ [postgres-major-test] %s: got %s, want %s\n' "$2" "${got}" "$1" >&2
    sed 's/^/    /' "${tmp}/out" >&2
    failures=$((failures + 1))
  fi
}

same="${major}.9-3.7.0-system-trixie"
images "${same}" "${same}"
expect ok "the written major"
images "$((major + 1)).0-3.7.0-system-trixie" "${same}"
expect fail "a new major in the umbrella chart"
grep -q 'maintenance.md#move-postgres-to-a-new-major-version' "${tmp}/out" || {
  echo "✗ [postgres-major-test] the message does not point to the upgrade steps" >&2
  failures=$((failures + 1))
}
images "${same}" "$((major + 1)).0-3.7.0-system-trixie"
expect fail "a new major in the postgres chart"
images "${same}" "latest"
expect fail "a tag without a major"
printf 'postgres: {}\n' >"${chart}/values.yaml"
expect fail "no image line"

[ "${failures}" -eq 0 ] || exit 1
echo "✓ [postgres-major-test] passed"
