#!/usr/bin/env bash
# Verify that every role the chart declares can really connect to its database, and that it holds
# its own CONNECT grant rather than relying on PUBLIC's (#890, D-6). Run by cnpg-operator.yml.
#
#   infra/ci/cnpg-connect-probe.sh <namespace> <public|restricted>
#
# The second argument says what PUBLIC must hold on the application database: `public` for one
# created by an operator before 1.31, `restricted` for one created by 1.31 or later. It is checked
# so that a pass cannot come from testing the wrong kind of database.
set -euo pipefail

ns="${1:?usage: $0 <namespace> <public|restricted>}"
want_public="${2:?usage: $0 <namespace> <public|restricted>}"
cluster=beekeepingit-postgres
app_db=beekeepingit
failed=0

pod="$(kubectl -n "$ns" get pod -l "cnpg.io/cluster=$cluster,cnpg.io/instanceRole=primary" \
  -o jsonpath='{.items[0].metadata.name}')"

admin_sql() {
  kubectl -n "$ns" exec "$pod" -c postgres -- psql -U postgres -d postgres -tAX -v ON_ERROR_STOP=1 -c "$1"
}

# 1 when `grantee` (a pg_roles name, or PUBLIC) is named in the database's own ACL. A NULL ACL
# means the built-in default, which includes CONNECT for PUBLIC.
holds_connect() {
  local db="$1" grantee="$2" oid="0"
  if [ "$grantee" != PUBLIC ]; then oid="'$grantee'::regrole"; fi
  admin_sql "SELECT count(*) FROM pg_database d,
               aclexplode(coalesce(d.datacl, acldefault('d', d.datdba))) a
             WHERE d.datname = '$db' AND a.grantee = $oid AND a.privilege_type = 'CONNECT'"
}

public_now=restricted
if [ "$(holds_connect "$app_db" PUBLIC)" != 0 ]; then public_now=public; fi
echo "$ns: $app_db is '$public_now' for PUBLIC"
if [ "$public_now" != "$want_public" ]; then
  echo "::error::$ns: expected $app_db to be '$want_public' for PUBLIC, it is '$public_now'"
  exit 1
fi

check() {
  local role="$1" secret="$2" db="$3" password out
  password="$(kubectl -n "$ns" get secret "$secret" -o jsonpath='{.data.password}' | base64 -d)"
  # Over TCP with the password, the way the workloads connect. The local socket would be `peer`.
  if ! out="$(kubectl -n "$ns" exec "$pod" -c postgres -- env PGPASSWORD="$password" \
    psql -h "$cluster-rw" -U "$role" -d "$db" -tAX -c 'SELECT current_user' 2>&1)"; then
    echo "::error::$ns: $role cannot connect to $db: $out"
    failed=1
  elif [ "$(holds_connect "$db" "$role")" = 0 ]; then
    echo "::error::$ns: $role connects to $db only through PUBLIC, it has no CONNECT grant"
    failed=1
  else
    echo "ok: $role -> $db"
  fi
}

# From the live Cluster, so a role added to the chart is covered without editing this file. The
# database owner has no passwordSecret here and needs no grant.
roles="$(kubectl -n "$ns" get cluster.postgresql.cnpg.io "$cluster" \
  -o jsonpath='{range .spec.managed.roles[?(@.passwordSecret.name)]}{.name}{" "}{.passwordSecret.name}{"\n"}{end}')"
if [ -z "$roles" ]; then
  echo "::error::$ns: no managed role found, nothing was checked"
  exit 1
fi
while read -r role secret <&3; do
  check "$role" "$secret" "$app_db"
  if [ "$role" = powersync ]; then check "$role" "$secret" powersync_storage; fi
done 3<<<"$roles"

exit "$failed"
