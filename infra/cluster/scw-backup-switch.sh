#!/usr/bin/env bash
# The two checks around switching the database backups on (NFR-DR-1, #92), run by the owner against
# the cluster in the current kubectl context. The switch itself is a gitops change
# (docs/operations/backups.md). Both cover the app's database and, where the cluster has it,
# Authentik's own.
#
#   scw-backup-switch.sh staging|prod check <folder>   BEFORE the change: reads only
#   scw-backup-switch.sh staging|prod first-backup     AFTER it: takes a base backup of each and waits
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

# The CNPG Clusters that are backed up.
clusters=("$cluster")
own_authentik="$(k get clusters.postgresql.cnpg.io authentik-db --ignore-not-found -o name)"
[ -z "$own_authentik" ] || clusters+=(authentik-db)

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
  local size one sizes=""
  for one in "${clusters[@]}"; do
    size="$(k get pvc -l "cnpg.io/cluster=$one" -o 'jsonpath={.items[0].status.capacity.storage}')"
    if ! [[ "$size" =~ ^([0-9]+)(Gi|Ti)$ ]] ||
      { [ "${BASH_REMATCH[2]}" = Gi ] && [ "${BASH_REMATCH[1]}" -lt 10 ]; }; then
      die "the volume of $one is '$size'; make it at least 10Gi first"
    fi
    sizes="$sizes $one $size"
  done

  local used
  used="$(stored_in "$folder/")"
  [ "$used" = 0 ] || die "the folder '$folder' is already used: take the next one"

  echo "ok: '$folder' is unused, the plugin runs, the Secret is there and the volumes are:$sizes"
}

sidecar_present() {
  local names
  names="$(k get pod -l "cnpg.io/cluster=$1,cnpg.io/instanceRole=primary" \
    -o 'jsonpath={.items[*].spec.initContainers[*].name}')"
  [[ " $names " == *" plugin-barman-cloud "* ]]
}

phase=""
backup_ended() {
  phase="$(k get backups.postgresql.cnpg.io "$backup" -o 'jsonpath={.status.phase}')"
  [ "$phase" = completed ] || [ "$phase" = failed ]
}

# The folder a database writes to, or nothing while its backups are off.
folder_of() {
  k get clusters.postgresql.cnpg.io "$1" \
    -o 'jsonpath={.spec.plugins[?(@.name=="barman-cloud.cloudnative-pg.io")].parameters.serverName}'
}

first_backup() {
  local one on
  # All of them before the first backup: both databases have the switch.
  for one in "${clusters[@]}"; do
    on="$(folder_of "$one")"
    [ -n "$on" ] || die "backups are not on for $one: merge the gitops change and wait for Flux"
  done

  for one in "${clusters[@]}"; do
    take_backup "$one"
  done
}

take_backup() {
  local one="$1" on
  on="$(folder_of "$one")"
  # The automatic backup can run before the database has the plugin, and is not retried.
  echo "waiting for $one to restart with the plugin"
  poll sidecar_present "$one" || die "$one did not get the backup sidecar"
  k wait --for=condition=Ready pod -l "cnpg.io/cluster=$one,cnpg.io/instanceRole=primary" --timeout=600s

  backup="$one-first-$on-$(date -u +%Y%m%d%H%M%S)"
  k apply -f - <<YAML
apiVersion: postgresql.cnpg.io/v1
kind: Backup
metadata:
  name: $backup
spec:
  cluster: { name: $one }
  method: plugin
  pluginConfiguration: { name: barman-cloud.cloudnative-pg.io }
YAML
  echo "waiting for the backup '$backup'"
  poll backup_ended || die "the backup '$backup' did not end (phase '$phase')"
  [ "$phase" = completed ] ||
    die "the backup '$backup' failed: $(k get backups.postgresql.cnpg.io "$backup" -o 'jsonpath={.status.error}')"
  echo "completed: there is a base backup of $one in folder '$on'"
}

case "$action" in
  check) check ;;
  first-backup) first_backup ;;
  *) usage ;;
esac
