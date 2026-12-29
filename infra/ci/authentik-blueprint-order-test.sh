#!/usr/bin/env bash
# Runs authentik-blueprint-order-test.py inside the authentik image we deploy, against a
# throwaway Postgres. Needs docker, helm and python3 with PyYAML. No cluster.
# KEEP_MAILS=<folder> leaves there every mail the sign-in page checks captured, to look at.
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
chart="$here/../helm/beekeepingit"
version="$(sed -n 's/^appVersion: "\(.*\)"/\1/p' "$chart/charts/authentik/Chart.yaml")"
: "${version:?no appVersion in the authentik chart}"
name="authentik-order-$$"
work="$(mktemp -d)"

cleanup() {
  docker rm -f "$name-db" "$name" >/dev/null 2>&1 || true
  docker network rm "$name" >/dev/null 2>&1 || true
  rm -rf "$work"
}
trap cleanup EXIT

helm template beekeepingit "$chart" -f "$chart/environments/dev.yaml" \
  --show-only charts/authentik/templates/blueprint-configmap.yaml |
  python3 -c 'import sys, yaml; print(yaml.safe_load(sys.stdin)["data"]["beekeepingit.yaml"])' \
    >"$work/beekeepingit.yaml"
# The mail templates, mounted where the deployment mounts them (#883).
mkdir "$work/email"
helm template beekeepingit "$chart" -f "$chart/environments/dev.yaml" \
  --show-only charts/authentik/templates/email-templates-configmap.yaml |
  python3 -c 'import sys, yaml
for name, body in yaml.safe_load(sys.stdin)["data"].items():
    open(f"{sys.argv[1]}/{name}", "w").write(body)' "$work/email"
# The script the runbook pipes to `ak shell` (#980).
cp "$here/../cluster/authentik-end-sessions.py" "$work/"
chmod -R a+rX "$work"

docker network create "$name" >/dev/null
docker run -d --name "$name-db" --network "$name" \
  -e POSTGRES_USER=authentik -e POSTGRES_PASSWORD=throwaway -e POSTGRES_DB=authentik \
  postgres:17-alpine >/dev/null

keep=()
if [ -n "${KEEP_MAILS:-}" ]; then
  mkdir -p "$KEEP_MAILS"
  keep=(-v "$(cd "$KEEP_MAILS" && pwd):/mails" -e KEEP_MAILS=/mails)
fi

# ak <database> <scenario> <bash script>
ak() {
  docker run --rm -i --name "$name" --network "$name" \
    -v "$work:/blueprints/mounted/ours:ro" \
    -v "$work/email:/templates/email:ro" \
    ${keep[@]+"${keep[@]}"} \
    -e AUTHENTIK_EMAIL__TEMPLATE_DIR=/templates \
    -e AUTHENTIK_POSTGRESQL__HOST="$name-db" -e AUTHENTIK_POSTGRESQL__PASSWORD=throwaway \
    -e AUTHENTIK_POSTGRESQL__NAME="$1" -e SCENARIO="$2" \
    -e AUTHENTIK_SECRET_KEY=throwaway -e AUTHENTIK_LOG_LEVEL=warning \
    -e AUTHENTIK_DISABLE_UPDATE_CHECK=true -e AUTHENTIK_ERROR_REPORTING__ENABLED=false \
    -e AUTHENTIK_WEB__BASE_URL=https://auth.beekeepingit.local:8443 \
    -e BEEKEEPINGIT_FEDERATION_STUB_ENABLED=true \
    --entrypoint bash "ghcr.io/goauthentik/server:$version" -c "set -e
python -m lifecycle.wait_for_db >/dev/null
$3"
}

ak authentik main 'python -m lifecycle.migrate >/tmp/migrate.log 2>&1 || { tail -50 /tmp/migrate.log; exit 1; }'

# The empty, migrated database, once per scenario.
failed=0
for scenario in brand-first oobe-ours oobe-brand cache-rows main; do
  db="${scenario//-/_}"
  docker exec "$name-db" createdb -U authentik -T authentik "$db"
  # shellcheck disable=SC2016 # expanded inside the container
  ak "$db" "$scenario" 'ak shell -c "$(cat)"' <"$here/authentik-blueprint-order-test.py" || failed=1
done

# What people see at sign-in, sign-up and sign-out (#981, #856, #816, #980).
docker exec "$name-db" createdb -U authentik -T authentik pages
# shellcheck disable=SC2016 # expanded inside the container
ak pages pages 'ak shell -c "$(cat)"' <"$here/authentik-sign-in-pages-test.py" || failed=1
[ "$failed" = 0 ]
