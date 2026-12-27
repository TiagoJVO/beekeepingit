#!/usr/bin/env bash
# Fails unless the issue that opens production (#993) is closed as completed, and also when it
# cannot be read, so that a release to production stops before it publishes anything (#992). release-deploy.yml runs it.
# Needs GH_TOKEN with `issues: read` and GITHUB_REPOSITORY.
set -euo pipefail

issue=993
state="$(gh api "repos/${GITHUB_REPOSITORY:?}/issues/$issue" --jq '"\(.state) \(.state_reason)"')" || state=""

case "$state" in
  "closed completed") echo "issue #$issue is closed as completed: production is open" ;;
  "open "* | "closed "*)
    echo "::error::Issue #$issue (open production to real users) is not closed as completed ($state), so nothing is released to production. Close everything that blocks it, then the issue as completed, and run this release again."
    exit 1
    ;;
  *)
    echo "::error::Could not read issue #$issue, so production is not taken as open. Run this release again when GitHub answers."
    exit 1
    ;;
esac
