#!/usr/bin/env bash
# The two checks around switching the database backups on (NFR-DR-1, #92), run by the owner against
# the cluster in the current kubectl context. The switch itself is a gitops change
# (docs/operations/backups.md).
#
#   scw-backup-switch.sh staging|prod check <folder>   BEFORE the change: reads only
#   scw-backup-switch.sh staging|prod first-backup     AFTER it: takes one base backup and waits
set -euo pipefail

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
usage() {
  echo "usage: $0 staging|prod check <folder> | first-backup" >&2
  exit 1
}

env_name="${1:-}" action="${2:-}" folder="${3:-}"
case "$env_name" in staging | prod) ;; *) usage ;; esac
# shellcheck source=infra/cluster/scw-backup-common.sh
. "$script_dir/scw-backup-common.sh"

namespace="beekeepingit-$env_name"
cluster=beekeepingit-postgres
echo "kubectl context: $(kubectl config current-context)"
k() { kubectl -n "$namespace" "$@"; }

die() {
  echo "error: $1" >&2
  exit 1
}

# poll <command...>: until it succeeds, for BK_BACKUP_WAIT_SECONDS.
poll() {
  local deadline=$((SECONDS + ${BK_BACKUP_WAIT_SECONDS:-1800}))
  until "$@"; do
    [ "$SECONDS" -lt "$deadline" ] || return 1
    sleep "${BK_BACKUP_POLL_SECONDS:-10}"
  done
}

secret_value() {
  k get secret beekeepingit-backup-credentials -o "jsonpath={.data.$1}" | base64 -d
}

check() {
  # The same rule as values.schema.json.
  [[ "$folder" =~ ^[a-z0-9]([a-z0-9-]{0,30}[a-z0-9])?$ ]] || die "'$folder' is not a folder name"

  S3_ACCESS="$(secret_value ACCESS_KEY_ID)" && S3_SECRET="$(secret_value ACCESS_SECRET_KEY)" &&
    [ -n "$S3_ACCESS" ] && [ -n "$S3_SECRET" ] ||
    die "the Secret beekeepingit-backup-credentials is not in $namespace: run cluster-ops \`up\`"

  kubectl -n cnpg-system rollout status deployment/plugin-barman-cloud --timeout=60s ||
    die "the Barman Cloud plugin is not running: run cluster-ops \`up\`"

  # A failing archive keeps the WAL on the volume, which fills 1Gi in about 5 hours.
  local size
  size="$(k get pvc -l "cnpg.io/cluster=$cluster" -o 'jsonpath={.items[0].status.capacity.storage}')"
  if ! [[ "$size" =~ ^([0-9]+)(Gi|Ti)$ ]] ||
    { [ "${BASH_REMATCH[2]}" = Gi ] && [ "${BASH_REMATCH[1]}" -lt 10 ]; }; then
    die "the database volume is '$size'; make it at least 10Gi first"
  fi

  local used
  used="$(stored_backups "$env_name/app/$folder/")"
  [ "$used" = 0 ] || die "the folder '$folder' is already used: take the next one"

  echo "ok: '$folder' is unused, the plugin runs, the Secret is there and the volume is $size"
}

sidecar_present() {
  local names
  names="$(k get pod -l "cnpg.io/cluster=$cluster,cnpg.io/instanceRole=primary" \
    -o 'jsonpath={.items[*].spec.initContainers[*].name}')"
  [[ " $names " == *" plugin-barman-cloud "* ]]
}

phase=""
backup_ended() {
  phase="$(k get backups.postgresql.cnpg.io "$backup" -o 'jsonpath={.status.phase}')"
  [ "$phase" = completed ] || [ "$phase" = failed ]
}

first_backup() {
  local on
  on="$(k get clusters.postgresql.cnpg.io "$cluster" \
    -o 'jsonpath={.spec.plugins[?(@.name=="barman-cloud.cloudnative-pg.io")].parameters.serverName}')"
  [ -n "$on" ] || die "backups are not on: merge the gitops change and wait for Flux"

  # The automatic backup can run before the database has the plugin, and is not retried.
  echo "waiting for the database to restart with the plugin"
  poll sidecar_present || die "the database did not get the backup sidecar"
  k wait --for=condition=Ready pod -l "cnpg.io/cluster=$cluster,cnpg.io/instanceRole=primary" --timeout=600s

  backup="$cluster-first-$on-$(date -u +%Y%m%d%H%M%S)"
  k apply -f - <<YAML
apiVersion: postgresql.cnpg.io/v1
kind: Backup
metadata:
  name: $backup
spec:
  cluster: { name: $cluster }
  method: plugin
  pluginConfiguration: { name: barman-cloud.cloudnative-pg.io }
YAML
  echo "waiting for the backup '$backup'"
  poll backup_ended || die "the backup '$backup' did not end (phase '$phase')"
  [ "$phase" = completed ] ||
    die "the backup '$backup' failed: $(k get backups.postgresql.cnpg.io "$backup" -o 'jsonpath={.status.error}')"
  echo "completed: there is a base backup in folder '$on'"
}

case "$action" in
  check) check ;;
  first-backup) first_backup ;;
  *) usage ;;
esac
