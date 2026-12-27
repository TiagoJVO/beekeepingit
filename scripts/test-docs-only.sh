#!/usr/bin/env bash
# Behaviour of scripts/docs-only.sh (#1022) and of the ci.yml step that calls it, in throwaway git
# repositories. No network.
#
# Run by `task repo:docs-only-test` -> `task repo:lint`.
set -euo pipefail

repo_root="$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)"
ci="${repo_root}/.github/workflows/ci.yml"
tmp="$(mktemp -d)"
trap 'rm -rf "${tmp}"' EXIT
# A caller's GIT_DIR (a hook sets it) would send the commits below to the real repository.
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
export GIT_AUTHOR_NAME=test GIT_AUTHOR_EMAIL=test@example.test
export GIT_COMMITTER_NAME=test GIT_COMMITTER_EMAIL=test@example.test

git init -q -b main "${tmp}/repo"
cd "${tmp}/repo"
mkdir -p docs scripts services/apiaries
echo a >docs/a.md
echo 'package main' >services/apiaries/main.go
cp "${repo_root}/scripts/docs-only.sh" scripts/
git add -A
git update-index --chmod=+x scripts/docs-only.sh
git commit -qm base
base="$(git rev-parse HEAD)"

failures=0
fail() {
  printf '✗ [docs-only-test] %s\n' "$1" >&2
  failures=$((failures + 1))
}

# expect <docs|code> <name> <base> <head>
expect() {
  local got=code
  ! bash scripts/docs-only.sh "$3" "$4" >/dev/null 2>&1 || got=docs
  [ "${got}" = "$1" ] || fail "$2: got ${got}, want $1"
}

# change <docs|code> <path>...: a commit on top of the base that writes every path
change() {
  local want="$1" path
  shift
  git reset -q --keep "${base}"
  for path in "$@"; do
    mkdir -p "$(dirname -- "${path}")"
    echo changed >>"${path}"
  done
  git add -A
  git commit -qm change
  expect "${want}" "$*" "${base}" HEAD
}

change docs docs/a.md
change docs docs/new.md docs/adr/0001-x.md 'docs/guia de campo é.md'
change docs requirements/decisions.md .claude/rules/x.md .github/PULL_REQUEST_TEMPLATE.md
change docs CONTRIBUTING.md SECURITY.md infra/README.md contracts/README.md contracts/validation/README.md

change code services/apiaries/main.go
change code docs/a.md services/apiaries/main.go
# Read by check-repo-map.sh, the maintenance tests, or a component's build.
change code README.md
change code CLAUDE.md
change code docs/operations/maintenance.md
change code services/apiaries/README.md
change code client/README.md
change code admin/README.md
change code infra/helm/beekeepingit/README.md
change code client/tool/icons/README.md
# Not Markdown, or somewhere the list does not name.
change code docs/notes.txt
change code requirements/diagram.png
change code NEW.md
change code newdir/a.md
change code scripts/docs-only.sh
change code .github/workflows/ci.yml
change code taskfiles/repo.yml

git reset -q --keep "${base}"
git rm -q docs/a.md
git commit -qm delete
expect docs 'deleted doc' "${base}" HEAD

# A rename counts both sides.
git reset -q --keep "${base}"
git mv services/apiaries/main.go docs/main.md
git commit -qm rename
expect code '.go renamed to .md' "${base}" HEAD

expect code 'empty diff' "${base}" "${base}"
expect code 'unknown base' 0000000000000000000000000000000000000000 HEAD
expect code 'no arguments' '' ''

# --- The ci.yml step: only a pull request into main, checked out as its merge commit ---
step="$(awk '/^        id: docs$/ { found = 1 }
  found && /^        run: \|$/ { body = 1; next }
  body && !/^          / { exit }
  body' "${ci}")"
[ -n "${step}" ] || fail 'ci.yml has no step with id docs'

# run_step <want: true|false> <name> <event> <base_ref>
run_step() {
  : >"${tmp}/output"
  EVENT="$3" BASE_REF="$4" GITHUB_OUTPUT="${tmp}/output" bash -e -c "${step}" >/dev/null 2>&1 || true
  [ "$(cat "${tmp}/output")" = "docs_only=$1" ] || fail "ci.yml step, $2: want docs_only=$1"
}

# merge <path>: leave HEAD as GitHub's merge commit of a branch that writes <path>
merge() {
  git reset -q --keep "${base}"
  git checkout -q -B pr
  echo changed >>"$1"
  git commit -qam pr
  git checkout -q main
  git merge -q --no-ff pr -m merge
}

merge docs/a.md
run_step true 'docs pull request' pull_request main
run_step false 'push' push main
run_step false 'another base branch' pull_request feature
merge services/apiaries/main.go
run_step false 'code pull request' pull_request main
git reset -q --keep "${base}"
echo changed >>docs/a.md
git commit -qam one-parent
run_step false 'not a merge commit' pull_request main

# Skipping must need an explicit "true", so a missing output runs everything.
grep -qF 'run: task ci' <<<"$(grep -A1 -F "if: steps.docs.outputs.docs_only != 'true'" "${ci}")" ||
  fail 'ci.yml does not run task ci unless docs_only is true'
grep -qF 'run: task repo:docs' <<<"$(grep -A1 -F "if: steps.docs.outputs.docs_only == 'true'" "${ci}")" ||
  fail 'ci.yml does not run task repo:docs for documentation'

[ "${failures}" -eq 0 ] || exit 1
printf '✓ [docs-only-test] only documentation skips the code checks\n'
