#!/usr/bin/env bash
# Runs the app's sign-in code in two tabs against a real authentik (#1008).
# Needs docker and Flutter. No cluster. Run by hand, not by CI:
#   authentik-two-tabs-test.sh [authentik version, default: the deployed one]
# From WSL with a Windows Flutter:
#   FLUTTER='cmd.exe /c C:\path\to\flutter.bat' authentik-two-tabs-test.sh
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
chart="$here/../helm/beekeepingit"
version="${1:-$(sed -n 's/^appVersion: "\(.*\)"/\1/p' "$chart/charts/authentik/Chart.yaml")}"
: "${version:?no appVersion in the authentik chart}"
read -r -a flutter <<<"${FLUTTER:-flutter}"
port="${PORT:-19000}"
name="authentik-tabs-$$"

cleanup() {
  docker rm -fv "$name-db" "$name" >/dev/null 2>&1 || true
  docker network rm "$name" >/dev/null 2>&1 || true
}
trap cleanup EXIT

docker network create "$name" >/dev/null
docker run -d --name "$name-db" --network "$name" \
  -e POSTGRES_USER=authentik -e POSTGRES_PASSWORD=throwaway -e POSTGRES_DB=authentik \
  postgres:16-alpine >/dev/null
docker run -d --name "$name" --network "$name" -p "127.0.0.1:$port:9000" \
  -e AUTHENTIK_POSTGRESQL__HOST="$name-db" -e AUTHENTIK_POSTGRESQL__PASSWORD=throwaway \
  -e AUTHENTIK_SECRET_KEY=throwaway -e AUTHENTIK_LOG_LEVEL=warning \
  -e AUTHENTIK_DISABLE_UPDATE_CHECK=true -e AUTHENTIK_ERROR_REPORTING__ENABLED=false \
  -e AUTHENTIK_WEB__BASE_URL="http://localhost:$port" \
  --entrypoint bash "ghcr.io/goauthentik/server:$version" -c "set -e
python -m lifecycle.wait_for_db >/dev/null
python -m lifecycle.migrate >/tmp/migrate.log 2>&1 || { tail -50 /tmp/migrate.log; exit 1; }
touch /tmp/migrated
exec ak server" >/dev/null

wait_for() { # <command...>
  for _ in $(seq 180); do
    "$@" >/dev/null 2>&1 && return
    sleep 2
  done
  docker logs --tail 50 "$name"
  return 1
}
wait_for docker exec "$name" test -f /tmp/migrated
seeded="$(docker exec -i "$name" bash -c 'ak shell -c "$(cat)"' <"$here/authentik-two-tabs-seed.py")"
grep -q '^seeded$' <<<"$seeded"
wait_for docker exec "$name" python -c \
  'import urllib.request as u; u.urlopen("http://localhost:9000/application/o/two-tabs/.well-known/openid-configuration")'

echo "authentik $version"
cd "$here/../../client"
"${flutter[@]}" test test/core/auth/two_tabs_authentik_test.dart \
  --dart-define="AUTHENTIK_ISSUER=http://localhost:$port/application/o/two-tabs/"
