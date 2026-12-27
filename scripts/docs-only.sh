#!/usr/bin/env bash
# Exit 0 only when every file that differs between <base> and <head> is documentation that no other
# check or build reads (#1022). Anything else, an empty diff or an error exits non-zero, so ci.yml
# then runs everything. A file that a script or test starts to read must leave the list below.
#
# Usage: docs-only.sh <base> <head>
set -euo pipefail

# --no-renames: a .go renamed to .md must still show the deleted .go.
git diff --name-only -z --no-renames "$1" "$2" -- | {
  seen=false
  while IFS= read -r -d '' path; do
    seen=true
    case "${path}" in
      # The maintenance tests read its headings.
      docs/operations/*) exit 1 ;;
      docs/*.md | requirements/*.md | .claude/*.md | .github/*.md) ;;
      CONTRIBUTING.md | SECURITY.md | infra/README.md) ;;
      contracts/README.md | contracts/validation/README.md) ;;
      *) exit 1 ;;
    esac
  done
  [ "${seen}" = true ]
}
