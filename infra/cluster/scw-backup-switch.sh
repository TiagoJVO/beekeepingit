#!/usr/bin/env bash
# The database backups of an environment (NFR-DR-1, #92), run by the owner against the cluster in the
# current kubectl context. Switching on and restoring are gitops changes
# (docs/operations/backups.md). Everything covers the app's database and Authentik's own; `check` and
# `first-backup` leave Authentik's out where the cluster has none.
#
# Switching on
#   check <folder>                              BEFORE the change: reads only
#   first-backup                                AFTER it: takes a base backup of each and waits
# Restoring
#   restore-check <new folder> <from> <time>    reads only: can the restore work?
#   save <time>                                 keeps what the restore loses, before the databases go
#   gone                                        is the release suspended and nothing left?
#   resume <new folder> <from> <time>           resumes the release, when it says what was checked
#   restored                                    are both databases back?
#   differences <saved folder>                  reads only: who is in another organization now
#   bring-back <saved folder> <organization>... writes those organizations and their members back
set -euo pipefail

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
usage() {
  echo "usage: $0 staging|prod <command>; the commands are listed at the top of the script" >&2
  exit 1
}

env_name="${1:-}" action="${2:-}" folder="${3:-}"
case "$env_name" in staging | prod) ;; *) usage ;; esac
die() {
  echo "error: $1" >&2
  exit 1
}
# shellcheck source=infra/cluster/scw-backup-common.sh
. "$script_dir/scw-backup-common.sh"

namespace="beekeepingit-$env_name"
cluster=beekeepingit-postgres
context="$(kubectl config current-context)"
echo "kubectl context: $context"

# For backup-drill.yml only, on its throwaway cluster: another namespace, store and path in it, no
# Flux, and no 10 minutes to wait.
if [ -n "${BK_BACKUP_NAMESPACE:-}${BK_BACKUP_ENDPOINT:-}${BK_BACKUP_BUCKET:-}${BK_BACKUP_ENV_PATH:-}${BK_BACKUP_NO_FLUX:-}${BK_BACKUP_WAL_MARGIN_SECONDS:-}" ]; then
  [[ "$context" == k3d-* ]] || die "BK_BACKUP_* overrides work on a k3d cluster only, not on '$context'"
  namespace="${BK_BACKUP_NAMESPACE:-$namespace}"
  backup_endpoint="${BK_BACKUP_ENDPOINT:-$backup_endpoint}"
  backup_bucket="${BK_BACKUP_BUCKET:-$backup_bucket}"
  env_name="${BK_BACKUP_ENV_PATH:-$env_name}"
  restore_margin="${BK_BACKUP_WAL_MARGIN_SECONDS:-$restore_margin}"
fi
k() { kubectl -n "$namespace" "$@"; }

# The CNPG Clusters that are backed up, for `check` and `first-backup`.
clusters=("$cluster")
case "$action" in
  check | first-backup)
    own_authentik="$(k get clusters.postgresql.cnpg.io authentik-db --ignore-not-found -o name)"
    [ -z "$own_authentik" ] || clusters+=(authentik-db)
    ;;
esac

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

# The same rules as values.schema.json.
a_folder() {
  [[ "$1" =~ ^[a-z0-9]([a-z0-9-]{0,30}[a-z0-9])?$ ]] || die "'$1' is not a folder name"
}
a_time() {
  [[ "$1" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}(\.[0-9]+)?(Z|[+-][0-9]{2}:[0-9]{2})$ ]] ||
    die "'$1' is not a time like 2026-01-02T03:04:05Z"
}

use_the_clusters_key() {
  S3_ACCESS="$(secret_value ACCESS_KEY_ID)" && S3_SECRET="$(secret_value ACCESS_SECRET_KEY)" &&
    [ -n "$S3_ACCESS" ] && [ -n "$S3_SECRET" ] ||
    die "the Secret beekeepingit-backup-credentials is not in $namespace: run cluster-ops \`up\`"
}

unused() {
  local used
  used="$(stored_in "$1/")"
  [ "$used" = 0 ] || die "the folder '$1' is already used: take the next one"
}

check() {
  a_folder "$folder"
  use_the_clusters_key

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

  unused "$folder"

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

# --- restoring ---------------------------------------------------------------
# Both databases, always: a restore covers both, also when one of them is not there now.
databases=("$cluster" authentik-db)

# psql_on <cluster> [psql arguments]: as superuser in that cluster's database; SQL also on stdin, so
# a call without it says </dev/null, or it would take what the caller types.
psql_on() {
  local of="$1" database=beekeepingit
  shift
  [ "$of" != authentik-db ] || database=authentik
  k exec -i "$of-1" -c postgres -- psql -U postgres -d "$database" -qX -v ON_ERROR_STOP=1 "$@"
}
app_sql() { psql_on "$cluster" "$@"; }
authentik_sql() { psql_on authentik-db "$@"; }
# has_table <psql function> <table>
has_table() { [ "$("$1" -tAc "SELECT to_regclass('$2') IS NOT NULL" </dev/null)" = t ]; }

restore_args() { # <new folder> <from> <time>
  a_folder "$1"
  a_folder "$2"
  a_time "$3"
  [ "$1" != "$2" ] || die "the new folder and the one to restore from must differ"
}

restore_check() {
  local new="$1" from="$2" target="$3" problem
  restore_args "$new" "$from" "$target"
  use_the_clusters_key
  unused "$new"
  problem="$(restore_problem "$from" "$target")" || die "cannot tell whether the restore can work"
  [ -z "$problem" ] || die "$problem"
  echo "ok: both databases can be restored from folder '$from' to $target, into the unused folder '$new'"
}

release_field() {
  kubectl -n flux-system get helmrelease beekeepingit -o "jsonpath=$1"
}

gone() {
  local suspended left
  if [ -z "${BK_BACKUP_NO_FLUX:-}" ]; then
    suspended="$(release_field '{.spec.suspend}')" || die "cannot read the release"
    [ "$suspended" = true ] || die "the release is not suspended: flux suspend hr beekeepingit -n flux-system"
  fi
  left="$(k get clusters.postgresql.cnpg.io "${databases[@]}" --ignore-not-found -o name)" ||
    die "cannot list the databases"
  [ -z "$left" ] || die "still there: $left"
  left="$(k get pods,pvc -l "cnpg.io/cluster in ($cluster,authentik-db)" -o name)" || die "cannot list pods and volumes"
  [ -z "$left" ] || die "still there: $left"
  echo "ok: no database, pod or volume is left"
}

resume() {
  local new="$1" from="$2" target="$3" wanted found
  restore_args "$new" "$from" "$target"
  [ -z "${BK_BACKUP_NO_FLUX:-}" ] || die "there is no Flux to resume"
  gone
  wanted="$from $target $new true"
  found="$(release_field '{.spec.values.global.backups.restore.from} {.spec.values.global.backups.restore.targetTime} {.spec.values.global.backups.folder} {.spec.values.global.backups.enabled}')" ||
    die "cannot read the release"
  [ "$found" = "$wanted" ] ||
    die "the release says 'from targetTime folder enabled' = '$found', not '$wanted'. Resuming could open an empty database"
  flux resume hr beekeepingit -n flux-system
}

cluster_field() { k get clusters.postgresql.cnpg.io "$1" -o "jsonpath=$2"; }

restored() {
  local one path on ready from backup list started
  use_the_clusters_key
  for one in "${databases[@]}"; do
    path=app
    [ "$one" != authentik-db ] || path=authentik
    ready="$(cluster_field "$one" '{.status.conditions[?(@.type=="Ready")].status}')" || die "there is no $one"
    [ "$ready" = True ] || die "$one is not ready"
    from="$(cluster_field "$one" '{.spec.externalClusters[*].plugin.parameters.serverName}')"
    [ -n "$from" ] || die "$one has no restore set any more: the services and sign-in may be open"
    on="$(folder_of "$one")"
    [ -n "$on" ] || die "$one has no backups on"
    list="$(stored_list "$env_name/$path/$on/")" || die "cannot list the backups"
    backup="$(finished_backup "$list" "$env_name/$path/$on" "$(($(date -u +%s) + 3600))")" || die "cannot read the backups"
    [ -n "$backup" ] || die "the $path database has no finished backup in folder '$on' yet"
    echo "ok: $one is ready, restored from '$from', with a backup in '$on' and restore still set"
  done

  echo "newest change in each audit log:"
  local schema
  for schema in identity organizations apiaries activities journeys todos; do
    has_table app_sql "$schema.audit_log" || continue
    app_sql -tA -F ' ' -c "SELECT '  $schema', entity_type, change_type, recorded_at FROM $schema.audit_log ORDER BY recorded_at DESC LIMIT 1" </dev/null
  done
  if has_table authentik_sql authentik_events_event; then
    authentik_sql -tA -F ' ' -c "SELECT '  authentik', action, created FROM authentik_events_event ORDER BY created DESC LIMIT 1" </dev/null
  fi

  if has_table app_sql identity.users && has_table authentik_sql authentik_core_user; then
    local app_accounts authentik_accounts
    app_accounts="$(app_sql -tAc 'SELECT oidc_sub FROM identity.users' </dev/null | LC_ALL=C sort)"
    authentik_accounts="$(authentik_sql -tAc "SELECT attributes->>'upn' FROM authentik_core_user WHERE attributes->>'upn' <> ''" </dev/null | LC_ALL=C sort)"
    echo "accounts in the app's database only (oidc_sub):"
    LC_ALL=C comm -23 <(echo "$app_accounts") <(echo "$authentik_accounts") | sed 's/^/  /'
    echo "accounts in Authentik only:"
    LC_ALL=C comm -13 <(echo "$app_accounts") <(echo "$authentik_accounts") | sed 's/^/  /'
  fi

  started="$(cluster_field "$cluster" '{.metadata.creationTimestamp}')"
  echo "minutes since the restore started: $((($(date -u +%s) - $(date -u -d "$started" +%s)) / 60))"
}

# What bring-back reads: the rows as they were before the databases were deleted.
saved_tables=(identity.users organizations.organizations organizations.memberships)

# Personal data: the owner's files only.
save() {
  local since="$1" dir table schema
  a_time "$since"
  umask 077
  dir="$HOME/beekeepingit-restore/$env_name-$(date -u +%Y%m%dT%H%M%SZ)"
  mkdir -p "$dir"
  for table in "${saved_tables[@]}"; do
    app_sql -c "COPY (SELECT * FROM $table) TO STDOUT WITH (FORMAT csv, HEADER)" </dev/null >"$dir/${table/./-}.csv"
  done
  for schema in identity organizations apiaries activities journeys todos; do
    has_table app_sql "$schema.audit_log" || continue
    app_sql -c "COPY (SELECT * FROM $schema.audit_log WHERE recorded_at >= '$since') TO STDOUT WITH (FORMAT csv, HEADER)" \
      </dev/null >"$dir/$schema-audit.csv"
  done
  if has_table authentik_sql authentik_events_event; then
    authentik_sql -c "COPY (SELECT * FROM authentik_events_event WHERE created >= '$since') TO STDOUT WITH (FORMAT csv, HEADER)" \
      </dev/null >"$dir/authentik-events.csv"
  fi
  echo "saved in: $dir"
  echo "it holds personal data: keep it on this machine only, and delete it when the restore is done"
}

saved_folder() {
  local table
  for table in "${saved_tables[@]}"; do
    [ -f "$1/${table/./-}.csv" ] || die "'$1' is not a folder that save wrote: ${table/./-}.csv is missing"
  done
}

# The saved files go into the database pod and are read with \copy, never typed into psql: a name
# chosen by a user must not become a command.
pod_dir=/dev/shm/beekeepingit-restore
remove_from_pod() { k exec "$cluster-1" -c postgres -- rm -rf "$pod_dir"; }
to_pod() {
  local file name
  trap remove_from_pod EXIT
  k exec "$cluster-1" -c postgres -- sh -c "umask 077; rm -rf $pod_dir; mkdir $pod_dir"
  for file in "$1"/*.csv; do
    name="${file##*/}"
    [[ "$name" =~ ^[a-z-]+\.csv$ ]] || continue
    k exec -i "$cluster-1" -c postgres -- sh -c "umask 077; cat >$pod_dir/$name" <"$file"
  done
}

# load <temp table> <its real table> <file>: psql text.
load() {
  printf 'CREATE TEMP TABLE %s (LIKE %s) ON COMMIT DROP;\n' "$1" "$2"
  printf "\\\\copy %s FROM '%s/%s' WITH (FORMAT csv, HEADER match)\n" "$1" "$pod_dir" "$3"
}
load_saved() {
  load saved_users identity.users identity-users.csv
  load saved_organizations organizations.organizations organizations-organizations.csv
  load saved_memberships organizations.memberships organizations-memberships.csv
}

differences() {
  saved_folder "$1"
  to_pod "$1"
  {
    echo 'BEGIN;'
    load_saved
    cat <<'SQL'
\echo 'Organizations that are not in the restored database:'
SELECT s.id, s.name, s.created_at FROM saved_organizations s
WHERE NOT EXISTS (SELECT 1 FROM organizations.organizations o WHERE o.id = s.id) ORDER BY s.created_at;
\echo 'Accounts whose active organization is not the one it was:'
WITH before AS (SELECT user_id, organization_id FROM saved_memberships WHERE status = 'active'),
now AS (SELECT user_id, organization_id FROM organizations.memberships WHERE status = 'active')
SELECT coalesce(s.email, u.email) AS email, coalesce(s.oidc_sub, u.oidc_sub) AS oidc_sub,
  before.organization_id AS was_in, was.name AS was_in_name,
  now.organization_id AS is_in, i.name AS is_in_name
FROM before FULL JOIN now USING (user_id)
LEFT JOIN saved_users s ON s.id = user_id
LEFT JOIN identity.users u ON u.id = user_id
LEFT JOIN saved_organizations was ON was.id = before.organization_id
LEFT JOIN organizations.organizations i ON i.id = now.organization_id
WHERE before.organization_id IS DISTINCT FROM now.organization_id
ORDER BY was_in_name, email;
ROLLBACK;
SQL
  } | app_sql
}

# Writes back, with the same ids, what the named organizations had when `save` ran and the restored
# database lacks: their row, their members and the accounts of those, and the audit rows of all that.
# Somebody who moved to one of them leaves the other one first (one active organization each). A
# member removed since is left alone: that is redone in the app. One transaction.
bring_back() {
  local dir="$1" id ids="" schema
  shift
  [ $# -gt 0 ] || usage
  for id in "$@"; do
    [[ "$id" =~ ^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$ ]] ||
      die "'$id' is not an organization id"
    ids="$ids${ids:+,}$id"
  done
  saved_folder "$dir"
  to_pod "$dir"
  {
    echo 'BEGIN;'
    load_saved
    printf "CREATE TEMP TABLE named ON COMMIT DROP AS SELECT unnest('{%s}'::uuid[]) AS id;\n" "$ids"
    cat <<'SQL'
DO $$
DECLARE missing text;
BEGIN
  SELECT string_agg(n.id::text, ', ') INTO missing FROM named n
  WHERE NOT EXISTS (SELECT 1 FROM saved_organizations o WHERE o.id = n.id);
  IF missing IS NOT NULL THEN
    RAISE EXCEPTION 'not in the saved rows, nothing was changed: %', missing;
  END IF;
END $$;
-- Missing rows, and rows that were active and are not now.
CREATE TEMP TABLE wanted ON COMMIT DROP AS
SELECT s.* FROM saved_memberships s JOIN named n ON n.id = s.organization_id
WHERE NOT EXISTS (SELECT 1 FROM organizations.memberships m
  WHERE m.organization_id = s.organization_id AND m.user_id = s.user_id
    AND (m.status = 'active' OR s.status <> 'active'));
CREATE TEMP TABLE changed (what text, id uuid) ON COMMIT DROP;

WITH added AS (
  INSERT INTO identity.users
  SELECT * FROM saved_users s
  WHERE s.id IN (SELECT user_id FROM wanted) AND NOT EXISTS (SELECT 1 FROM identity.users u WHERE u.id = s.id)
  RETURNING id)
INSERT INTO changed SELECT 'account', id FROM added;

WITH added AS (
  INSERT INTO organizations.organizations
  SELECT * FROM saved_organizations s
  WHERE s.id IN (SELECT id FROM named)
    AND NOT EXISTS (SELECT 1 FROM organizations.organizations o WHERE o.id = s.id)
  RETURNING id)
INSERT INTO changed SELECT 'organization', id FROM added;

WITH others AS (
  UPDATE organizations.memberships m
  SET status = 'removed',
    updated_at = coalesce((SELECT s.updated_at FROM saved_memberships s WHERE s.id = m.id), clock_timestamp())
  WHERE m.status = 'active' AND EXISTS (SELECT 1 FROM wanted w
    WHERE w.status = 'active' AND w.user_id = m.user_id AND w.organization_id <> m.organization_id)
  RETURNING id, organization_id)
INSERT INTO changed SELECT 'membership of the organization left', id FROM others;

WITH written AS (
  INSERT INTO organizations.memberships
  SELECT * FROM wanted
  ON CONFLICT (organization_id, user_id)
  DO UPDATE SET role = excluded.role, status = excluded.status, updated_at = excluded.updated_at
  RETURNING id)
INSERT INTO changed SELECT 'membership', id FROM written;
SQL
    for schema in identity organizations; do
      [ -f "$dir/$schema-audit.csv" ] || continue
      load "saved_${schema}_audit" "$schema.audit_log" "$schema-audit.csv"
      printf 'INSERT INTO %s.audit_log SELECT * FROM saved_%s_audit a WHERE a.entity_id IN (SELECT id FROM changed) ON CONFLICT (id) DO NOTHING;\n' \
        "$schema" "$schema"
    done
    cat <<'SQL'
\echo 'Written back:'
SELECT what, count(*) FROM changed GROUP BY what ORDER BY what;
\echo 'Organizations of these that are left without an admin (the platform operator can name one):'
SELECT o.id, o.name FROM organizations.organizations o
WHERE o.id IN (SELECT m.organization_id FROM organizations.memberships m JOIN changed c ON c.id = m.id
    UNION SELECT id FROM named)
  AND NOT EXISTS (SELECT 1 FROM organizations.memberships a
    WHERE a.organization_id = o.id AND a.role = 'admin' AND a.status = 'active');
COMMIT;
SQL
  } | app_sql
}

case "$action" in
  check) check ;;
  first-backup) first_backup ;;
  restore-check) restore_check "${3:-}" "${4:-}" "${5:-}" ;;
  save) save "${3:-}" ;;
  gone) gone ;;
  resume) resume "${3:-}" "${4:-}" "${5:-}" ;;
  restored) restored ;;
  differences) differences "${3:-}" ;;
  bring-back) bring_back "${3:-}" "${@:4}" ;;
  *) usage ;;
esac
