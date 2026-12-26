#!/usr/bin/env bash
# Fails while the issue that opens production (#993) is not closed, or cannot be read, so that a
# release to production stops before it publishes anything (#992). release-deploy.yml runs it.
# Needs GH_TOKEN with `issues: read` and GITHUB_REPOSITORY.
set -euo pipefail

issue=993
state="$(gh api "repos/${GITHUB_REPOSITORY:?}/issues/$issue" --jq .state)" || state=""

case "$state" in
  closed) echo "issue #$issue is closed: production is open" ;;
  open)
    echo "::error::Issue #$issue (open production to real users) is still open, so nothing is released to production. Close everything that blocks it, then the issue, and run this release again."
    exit 1
    ;;
  *)
    echo "::error::Could not read issue #$issue, so production is not taken as open. Run this release again when GitHub answers."
    exit 1
    ;;
esac
