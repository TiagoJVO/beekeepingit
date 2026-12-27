#!/usr/bin/env bash
# infra/cluster/up.sh tries the operator install again when the new cluster stops answering for a
# moment (#1095), and for no other reason. Every tool is a stub: `helm` fails as often as FAILURES
# says, with the text in MESSAGE. No cluster.
#
# Run by `task repo:cluster-up` -> `task repo:lint`.
set -euo pipefail

repo_root="$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)"
tmp="$(mktemp -d)"
trap 'rm -rf "${tmp}"' EXIT

# Copied, so a developer's infra/cluster/.env is never loaded.
mkdir -p "${tmp}/bin" "${tmp}/cluster"
cp "${repo_root}/infra/cluster/up.sh" "${repo_root}/infra/cluster/env.sh" "${tmp}/cluster/"
cat >"${tmp}/bin/helm" <<'STUB'
#!/usr/bin/env bash
echo try >>"$TRIES"
[ "$(wc -l <"$TRIES")" -gt "$FAILURES" ] || { echo "Error: $MESSAGE" >&2; exit 1; }
STUB
printf '#!/usr/bin/env bash\ncase "$*" in *readyz*) echo ok ;; esac\n' >"${tmp}/bin/kubectl"
for bin in k3d docker flock sleep; do
  printf '#!/usr/bin/env bash\n' >"${tmp}/bin/${bin}"
done
chmod +x "${tmp}"/bin/*

failures=0
# check <name> <times helm fails> <its error> <expected result> <expected tries>
check() {
  local result=passed tries
  : >"${tmp}/tries"
  env -i PATH="${tmp}/bin:${PATH}" HOME="${tmp}" TRIES="${tmp}/tries" FAILURES="$2" MESSAGE="$3" \
    bash "${tmp}/cluster/up.sh" >"${tmp}/out" 2>&1 || result=failed
  tries="$(wc -l <"${tmp}/tries" | tr -d ' ')"
  if [ "${result} ${tries}" != "$4 $5" ]; then
    echo "✗ [cluster-up-test] $1: ${result} after ${tries} tries, expected $4 after $5" >&2
    sed 's/^/    /' "${tmp}/out" >&2
    failures=1
  fi
}

unreachable="cluster reachability check failed: kubernetes cluster unreachable: the server is currently unable to handle the request"
check "a good install" 0 "" passed 1
check "a cluster away for a moment" 2 "${unreachable}" passed 3
check "a cluster that stays away" 9 "${unreachable}" failed 3
check "an install that is really broken" 9 "context deadline exceeded" failed 1

[ "${failures}" -eq 0 ] || exit 1
echo "✓ [cluster-up-test] the operator install is repeated only while the cluster does not answer"
