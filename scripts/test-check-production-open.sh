#!/usr/bin/env bash
# Behaviour of scripts/check-production-open.sh (#992) and that release-deploy.yml runs it before
# anything is published. `gh` is a stub. No network.
#
# Run by `task repo:production-open` -> `task repo:lint`.
set -euo pipefail

repo_root="$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)"
tmp="$(mktemp -d)"
trap 'rm -rf "${tmp}"' EXIT

mkdir -p "${tmp}/bin"
cat >"${tmp}/bin/gh" <<'STUB'
#!/usr/bin/env bash
if [ "$1 $2 $3" != "api repos/owner/repo/issues/993 --jq" ]; then
  echo "unexpected: gh $*" >&2
  exit 1
fi
[ "$ANSWER" != unreadable ] || { echo "gh: HTTP 403" >&2; exit 1; }
[ "$ANSWER" = nothing ] || jq -r "$4" <<<"$ANSWER"
STUB
chmod +x "${tmp}/bin/gh"

failures=0
# run <the issue as GitHub's JSON, or unreadable|nothing> <want: ok|fail> <output must mention>
run() {
  local got=ok out
  out="$(PATH="${tmp}/bin:${PATH}" ANSWER="$1" GITHUB_REPOSITORY=owner/repo \
    bash "${repo_root}/scripts/check-production-open.sh" 2>&1)" || got=fail
  if [ "${got}" != "$2" ] || ! grep -qF -- "$3" <<<"${out}"; then
    printf '✗ [production-open-test] issue %s: ended %s (want %s): %s\n' "$1" "${got}" "$2" "${out}" >&2
    failures=$((failures + 1))
  fi
}
run '{"state":"closed","state_reason":"completed"}' ok 'production is open'
run '{"state":"open","state_reason":null}' fail '::error::Issue #993'
run '{"state":"open","state_reason":"reopened"}' fail '::error::Issue #993'
run '{"state":"closed","state_reason":"not_planned"}' fail '::error::Issue #993'
run '{"state":"closed","state_reason":"duplicate"}' fail '::error::Issue #993'
run '{"state":"closed","state_reason":null}' fail '::error::Issue #993'
run unreadable fail '::error::Could not read issue #993'
run nothing fail '::error::Could not read issue #993'

# The `route` job runs the script for prod only, and every publishing job waits for it.
if ! python3 - "${repo_root}/.github/workflows/release-deploy.yml" <<'PY'; then
import re, sys

text = open(sys.argv[1], encoding="utf-8").read()
parts = re.split(r"(?m)^  ([a-z-]+):\n", text.split("\njobs:\n", 1)[1])
jobs = dict(zip(parts[1::2], parts[2::2]))

def needs(job):
    found = re.search(r"(?m)^    needs: \[?([^\]\n]+)", jobs[job])
    direct = [n.strip() for n in found.group(1).split(",")] if found else []
    return set(direct).union(*(needs(n) for n in direct))

assert re.search(r"if: steps\.r\.outputs\.target == 'prod'\n(.*\n){0,3}?\s+run: scripts/check-production-open\.sh\n",
                 jobs["route"]), "route does not run the check for prod"
for job in ("publish", "publish-client", "publish-admin", "open-pr"):
    assert "route" in needs(job), f"{job} does not wait for route"
    assert not re.search(r"(?m)^    if: .*(always|failure|cancelled)\(", jobs[job]), f"{job} runs after a failure"
PY
  printf '✗ [production-open-test] release-deploy.yml does not stop a production release\n' >&2
  failures=$((failures + 1))
fi

[ "${failures}" -eq 0 ] || exit 1
printf '✓ [production-open-test] a production release waits for issue #993\n'
