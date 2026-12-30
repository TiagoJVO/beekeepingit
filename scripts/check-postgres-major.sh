#!/usr/bin/env bash
# A new major of Postgres is not a normal update: the database is upgraded in place, and the old
# backups do not go with it (#92). This fails when an image in the chart has another major than the
# one written here, so that whoever changes it follows the upgrade steps first.
#
# Run by `task repo:postgres-major` -> `task repo:lint`. Usage: check-postgres-major.sh [repo root]
set -euo pipefail

major=18
root="${1:-$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)}"
chart="$root/infra/helm/beekeepingit"
failures=0
for file in "$chart/values.yaml" "$chart/charts/postgres/values.yaml"; do
  tags="$(sed -n 's|^ *image: ghcr.io/cloudnative-pg/postgis:\([^ ]*\).*|\1|p' "$file")"
  for tag in ${tags:-none}; do
    [[ "$tag" == "$major".* ]] && continue
    echo "✗ [postgres-major] ${file#"$root/"}: the Postgres image is '$tag', not major $major. Follow docs/operations/maintenance.md#move-postgres-to-a-new-major-version, then change 'major' in scripts/check-postgres-major.sh." >&2
    failures=1
  done
done
[ "$failures" = 0 ] || exit 1
echo "✓ [postgres-major] every Postgres image is major $major"
