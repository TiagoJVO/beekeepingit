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
#   stop                                        takes the services, PowerSync and CronJobs away
#   save [without-app|-authentik|-<table>]...   keeps what the restore loses, before the databases go
#   gone                                        is the release suspended and nothing left?
#   resume <new folder> <from> <time>           resumes the release, when it says what was checked
#   restored                                    are both databases back?
#   differences <saved folder>                  reads only: who is in another organization now
#   close-invitations <saved folder>|all        invitations that are not open any more are closed again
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

# The drill has its own namespace and no Flux (scw-backup-common.sh, BK_BACKUP_OVERRIDE).
no_flux=""
if [ "${BK_BACKUP_OVERRIDE:-}" = 1 ]; then
  namespace="${BK_BACKUP_NAMESPACE:-$namespace}"
  no_flux="${BK_BACKUP_NO_FLUX:-}"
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

# The same rules as values.schema.json.
a_folder() {
  # `probe` is where the setup script tries the keys.
  [[ "$1" =~ ^[a-z0-9]([a-z0-9-]{0,30}[a-z0-9])?$ && "$1" != probe ]] || die "'$1' is not a folder name"
}
a_time() {
  [[ "$1" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}(\.[0-9]+)?(Z|[+-][0-9]{2}:[0-9]{2})$ ]] ||
    die "'$1' is not a time like 2026-01-02T03:04:05Z"
}

# The keys of both databases, as the cluster has them: BACKUP_<DATABASE>_ACCESS_KEY, _SECRET_KEY
# and _SSE_KEY, for use_key.
use_the_clusters_keys() {
  local path pair value
  for path in "${backup_paths[@]}"; do
    for pair in ACCESS_KEY=ACCESS_KEY_ID SECRET_KEY=ACCESS_SECRET_KEY SSE_KEY=SSE_KEY; do
      value="$(k get secret "beekeepingit-backup-$path" -o "jsonpath={.data.${pair#*=}}" | base64 -d)" &&
        [ -n "$value" ] ||
        die "the Secret beekeepingit-backup-$path with ${pair#*=} is not in $namespace: run cluster-ops \`up\`"
      printf -v "BACKUP_${path^^}_${pair%=*}" %s "$value"
    done
  done
}

# owner_copy <database>: the owner's files on this machine hold the cluster's encryption key.
owner_copy() {
  local name="BACKUP_${1^^}_SSE_KEY"
  owner_has_key "$1" "${!name}"
}
no_copy() {
  echo "no file in $backup_key_dir holds the encryption key of the $1 database that the cluster has (docs/operations/backups.md, \"The encryption keys\")"
}
# After a step that only reads, or has been done: the cluster's key may be right and the file old.
warn_owner_copies() {
  local path
  for path in "${backup_paths[@]}"; do
    owner_copy "$path" || echo "warning: $(no_copy "$path")" >&2
  done
}

unused() {
  local used
  used="$(stored_in "$1/")"
  [ "$used" = 0 ] || die "the folder '$1' is already used: take the next one"
}

check() {
  a_folder "$folder"
  use_the_clusters_keys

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

  local path
  for path in "${backup_paths[@]}"; do
    owner_copy "$path" || die "$(no_copy "$path")"
  done

  echo "ok: '$folder' is unused, the plugin runs, the Secrets are there, the owner's files hold their keys and the volumes are:$sizes"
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

  use_the_clusters_keys
  for one in "${clusters[@]}"; do
    take_backup "$one"
  done
  warn_owner_copies
}

# A backup counts only when the store holds it encrypted with the key in the Secret.
must_be_encrypted() { # <cluster> <folder>
  local path=app problem
  [ "$1" != authentik-db ] || path=authentik
  problem="$(backup_problem "$path" "$2")" || die "cannot read the backups"
  [ -z "$problem" ] || die "$problem"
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
  must_be_encrypted "$one" "$on"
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
# Stops when the database cannot be asked: that is never "no such table".
has_table() {
  local answer
  answer="$("$1" -tAc "SELECT to_regclass('$2') IS NOT NULL" </dev/null)" || die "could not ask whether there is a table $2"
  case "$answer" in
    t) return 0 ;;
    f) return 1 ;;
    *) die "could not ask whether there is a table $2 (answer '$answer')" ;;
  esac
}

restore_args() { # <new folder> <from> <time>
  a_folder "$1"
  a_folder "$2"
  a_time "$3"
  [ "$1" != "$2" ] || die "the new folder and the one to restore from must differ"
}

# last_archived <cluster> <folder>: the last WAL segment a running database that writes into the folder
# says it archived, or nothing when that cannot be asked. Stops while WAL waits to be archived: the
# store would hold less than the database has.
last_archived() {
  local on waiting last
  on="$(folder_of "$1" 2>/dev/null)" && [ "$on" = "$2" ] || return 0
  waiting="$(psql_on "$1" -tAc "SELECT count(*) FROM pg_ls_archive_statusdir() WHERE name LIKE '%.ready' AND modification < now() - interval '2 minutes'" </dev/null 2>/dev/null)" || return 0
  last="$(psql_on "$1" -tAc 'SELECT last_archived_wal FROM pg_stat_archiver' </dev/null 2>/dev/null)" || return 0
  [ "$waiting" = 0 ] || die "$1 has $waiting WAL files that were not archived for over 2 minutes: fix the archive first"
  [[ ! "$last" =~ ^[0-9A-F]{24} ]] || echo "${last:0:24}"
}

restore_check() {
  local new="$1" from="$2" target="$3" problem
  restore_args "$new" "$from" "$target"
  use_the_clusters_keys
  unused "$new"
  local one last=()
  for one in "${databases[@]}"; do
    last+=("$(last_archived "$one" "$from")") || exit 1
    [ -n "${last[-1]}" ] ||
      echo "not checked: what $one has archived (it does not answer, or does not write into folder '$from')"
  done
  problem="$(restore_problem "$from" "$target" "${last[@]}")" || die "cannot tell whether the restore can work"
  [ -z "$problem" ] || die "$problem"
  warn_owner_copies
  echo "ok: both databases can be restored from folder '$from' to $target, into the unused folder '$new'"
}

release_field() {
  kubectl -n flux-system get helmrelease beekeepingit -o "jsonpath=$1"
}

release_suspended() {
  local suspended
  [ -z "$no_flux" ] || return 0
  suspended="$(release_field '{.spec.suspend}')" || die "cannot read the release"
  [ "$suspended" = true ] || die "the release is not suspended: flux suspend hr beekeepingit -n flux-system"
}

# What the chart itself takes away while `restore` is set: the services, sync among them, and
# PowerSync. Their Jobs write too, so their pods count.
writers='app.kubernetes.io/part-of=beekeepingit,app.kubernetes.io/name notin (pwa,admin,mailpit)'
writer_pods='app.kubernetes.io/part-of=beekeepingit,app.kubernetes.io/name notin (pwa,admin,mailpit,postgres,authentik-db)'
# A Job that is over leaves its pods behind. One between two tries has none, and would start another.
writing() {
  local pods jobs
  pods="$(k get pods -l "$writer_pods" --field-selector=status.phase!=Succeeded,status.phase!=Failed -o name)" &&
    jobs="$(k get jobs -l "$writer_pods" -o 'jsonpath={range .items[*]}job/{.metadata.name} {.status.conditions[?(@.status=="True")].type}{"\n"}{end}')" ||
    return 1
  printf '%s\n' "$pods" "$jobs" | sed -E '/ (.* )?(Complete|Failed)( |$)/d; s/ +$//; /^$/d'
}
nothing_writes() { local pods; pods="$(writing)" && [ -z "$pods" ]; }
refuse_while_services_run() {
  local pods
  pods="$(writing)" || die "cannot list the pods"
  [ -z "$pods" ] || die "the services still run, so what they take now would be lost. Run \`stop\` first (${pods//$'\n'/ })"
}

stop() {
  local cronjobs cronjob
  release_suspended
  # First, so that no nightly job starts meanwhile (#506). The chart's `suspend: false` gives them
  # back when the release is applied again.
  cronjobs="$(k get cronjobs -l "$writers" -o name)" || die "cannot list the CronJobs"
  for cronjob in $cronjobs; do k patch "$cronjob" -p '{"spec":{"suspend":true}}'; done
  k scale deployment -l "$writers" --replicas=0
  poll nothing_writes || die "pods are still there: $(writing)"
  echo "ok: the services and PowerSync have no pods. Removing \`restore\` from gitops gives them back"
}

gone() {
  local left
  release_suspended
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
  [ -z "$no_flux" ] || die "there is no Flux to resume"
  gone
  wanted="$from $target $new true"
  found="$(release_field '{.spec.values.global.backups.restore.from} {.spec.values.global.backups.restore.targetTime} {.spec.values.global.backups.folder} {.spec.values.global.backups.enabled}')" ||
    die "cannot read the release"
  [ "$found" = "$wanted" ] ||
    die "the release says 'from targetTime folder enabled' = '$found', not '$wanted'. Resuming could open an empty database"
  flux resume hr beekeepingit -n flux-system
}

cluster_field() { k get clusters.postgresql.cnpg.io "$1" -o "jsonpath=$2"; }

# Says which it is: a restore that still runs, or one that is over and failed.
not_ready() {
  local jobs failed
  jobs="$(k get jobs -l "cnpg.io/cluster=$1" -o 'jsonpath={range .items[*]}{.metadata.name} {.status.conditions[?(@.type=="Failed")].status}{"\n"}{end}')" ||
    die "$1 is not ready, and its Jobs cannot be listed"
  echo "$1: phase '$(cluster_field "$1" '{.status.phase}')', reason '$(cluster_field "$1" '{.status.phaseReason}')'"
  failed="$(grep -E 'recovery[^ ]* True' <<<"$jobs" || true)"
  [ -z "$failed" ] ||
    die "the restore of $1 has FAILED (Job ${failed% True}) and is not tried again: follow \"If the restore fails\" in docs/operations/backups.md"
  die "$1 is not ready, and no recovery Job of it has failed: the restore is still running. Run this again"
}

restored() {
  local one path on ready from backup list started made target
  local S3_ACCESS S3_SECRET S3_SSE_KEY
  use_the_clusters_keys
  for one in "${databases[@]}"; do
    path=app
    [ "$one" != authentik-db ] || path=authentik
    ready="$(cluster_field "$one" '{.status.conditions[?(@.type=="Ready")].status}')" || die "there is no $one"
    [ "$ready" = True ] || not_ready "$one"
    from="$(cluster_field "$one" '{.spec.externalClusters[*].plugin.parameters.serverName}')"
    [ -n "$from" ] || die "$one has no restore set any more: the services and sign-in may be open"
    # A database that was there all along keeps its data when the release gets `restore`.
    made="$(cluster_field "$one" '{.metadata.creationTimestamp}')"
    target="$(cluster_field "$one" '{.spec.bootstrap.recovery.recoveryTarget.targetTime}')"
    [ -n "$target" ] && [ "$(date -u -d "$made" +%s)" -gt "$(date -u -d "$target" +%s)" ] ||
      die "$one was made at $made, not after the time to restore to ($target): nothing was restored into it"
    on="$(folder_of "$one")"
    [ -n "$on" ] || die "$one has no backups on"
    use_key "$path"
    list="$(stored_list "$backup_env_path/$path/$on/")" || die "cannot list the backups"
    backup="$(finished_backup "$list" "$backup_env_path/$path/$on" "$(($(date -u +%s) + 3600))")" || die "cannot read the backups"
    [ -n "$backup" ] || die "the $path database has no finished backup in folder '$on' yet"
    must_be_encrypted "$one" "$on"
    echo "ok: $one is ready, restored from '$from', with a backup in '$on' and restore still set"
  done

  warn_owner_copies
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

# What bring-back and close-invitations read: the rows as they were before the databases were deleted.
saved_tables=(identity.users organizations.organizations organizations.memberships organizations.invitations)

# snapshot <psql function> <folder> <file>=<query>...: the rows of every query, from one moment, each in
# its file.
snapshot() {
  local run="$1" dir="$2" mark one
  shift 2
  mark="beekeepingit-save $(openssl rand -hex 16)"
  {
    echo 'BEGIN ISOLATION LEVEL REPEATABLE READ READ ONLY;'
    for one in "$@"; do
      printf '\\echo %s %s\n' "$mark" "${one%%=*}"
      printf 'COPY (%s) TO STDOUT WITH (FORMAT csv, HEADER);\n' "${one#*=}"
    done
    echo 'COMMIT;'
  } | "$run" >"$dir/all" ||
    die "could not read the database: nothing was saved. Where one table is the cause (see above), leave it out: save without-<table>"
  awk -v mark="$mark " -v dir="$dir" 'index($0, mark) == 1 { out = dir "/" substr($0, length(mark) + 1); printf "" >out; next }
    { print >out }' "$dir/all"
  rm "$dir/all"
}

audited=(identity organizations apiaries activities journeys todos)
left_out() { [[ " ${left[*]} " == *" without-$1 "* ]]; }

# Personal data: the owner's files only. All of the history, not from a time on: a second try may go
# further back.
save() {
  local left=("$@") dir table schema one files=()
  local known=" app authentik ${saved_tables[*]} ${audited[*]/%/.audit_log} "
  for one in "$@"; do
    [[ "$one" == without-* && "$known" == *" ${one#without-} "* ]] ||
      die "'$one' cannot be left out. Name without-app, without-authentik or without-<table>, a table being one of:${known# app authentik}"
  done
  refuse_while_services_run
  umask 077
  dir="$HOME/beekeepingit-restore/$env_name-$(date -u +%Y%m%dT%H%M%SZ)"
  mkdir -p "$dir.part"
  # shellcheck disable=SC2064 # the folder of this run
  trap "rm -rf '$dir.part'" EXIT

  if ! left_out app; then
    for table in "${saved_tables[@]}"; do
      left_out "$table" || files+=("${table/./-}.csv=SELECT * FROM $table")
    done
    for schema in "${audited[@]}"; do
      if ! left_out "$schema.audit_log" && has_table app_sql "$schema.audit_log"; then
        files+=("$schema-audit.csv=SELECT * FROM $schema.audit_log")
      fi
    done
    snapshot app_sql "$dir.part" "${files[@]}"
  fi
  if ! left_out authentik; then
    has_table authentik_sql authentik_events_event || die "Authentik's database has no table of events: nothing was saved"
    snapshot authentik_sql "$dir.part" "authentik-events.csv=SELECT * FROM authentik_events_event"
  fi

  mv "$dir.part" "$dir"
  for one in "$@"; do echo "NOT saved: ${one#without-}. What it loses cannot be looked at later."; done
  echo "saved in: $dir"
  echo "it holds personal data: keep it on this machine only, and delete it when the restore is done"
}

# saved_folder <folder> <what to say when a file is not there> <file>...: each command asks only for
# what it reads.
saved_folder() {
  local dir="$1" without="$2" file
  shift 2
  [ -d "$dir" ] || die "there is no folder '$dir'"
  for file in "$@"; do
    [ -f "$dir/$file" ] || die "$file was not saved in '$dir'. $without"
  done
}

# A column name from a file goes into SQL only when it can be nothing else.
checked_columns() { # <folder> <file>...
  local dir="$1" file
  shift
  for file in "$@"; do
    [[ "$(head -n 1 "$dir/$file" | tr -d '\r')" =~ ^[a-z_][a-z0-9_]*(,[a-z_][a-z0-9_]*)*$ ]] ||
      die "$file: the first line has a column name that is not one"
  done
}

# Writing back is for the closed environment only: after it opens, admins change things, and this
# would undo them.
refuse_while_open() {
  local from
  from="$(cluster_field "$cluster" '{.spec.externalClusters[*].plugin.parameters.serverName}')" || die "there is no $cluster"
  [ -n "$from" ] || die "$cluster has no restore set, so the environment is open: nothing is written back into it"
  refuse_while_services_run
}

# The saved files go into the database pod and are read with \copy, never typed into psql: a name
# chosen by a user must not become a command.
pod_dir=/dev/shm/beekeepingit-restore
remove_from_pod() {
  k exec "$cluster-1" -c postgres -- rm -rf "$pod_dir" ||
    echo "WARNING: personal data is left in the pod. Remove it: kubectl -n $namespace exec $cluster-1 -c postgres -- rm -rf $pod_dir" >&2
}
to_pod() { # <folder> <file>...: these files only
  local dir="$1" name
  shift
  trap remove_from_pod EXIT
  k exec "$cluster-1" -c postgres -- sh -c "umask 077; rm -rf $pod_dir; mkdir $pod_dir"
  for name in "$@"; do
    k exec -i "$cluster-1" -c postgres -- sh -c "umask 077; cat >$pod_dir/$name" <"$dir/$name"
  done
}

# A migration since the time restored to leaves a saved file with columns this database lacks. So a
# file is read as text, and the columns both have are copied into a table shaped like the real one.
take_function() {
  cat <<'SQL'
CREATE FUNCTION pg_temp.take(raw regclass, typed regclass) RETURNS void LANGUAGE plpgsql AS $$
DECLARE cols text; vals text; dropped text;
BEGIN
  SELECT string_agg(quote_ident(t.attname), ', ' ORDER BY t.attnum),
    string_agg(format('%I::%s', t.attname, format_type(t.atttypid, t.atttypmod)), ', ' ORDER BY t.attnum)
  INTO cols, vals
  FROM pg_attribute t JOIN pg_attribute r ON r.attrelid = raw AND r.attname = t.attname AND r.attnum > 0
  WHERE t.attrelid = typed AND t.attnum > 0 AND NOT t.attisdropped;
  SELECT string_agg(r.attname, ', ') INTO dropped FROM pg_attribute r
  WHERE r.attrelid = raw AND r.attnum > 0 AND NOT EXISTS (SELECT 1 FROM pg_attribute t
    WHERE t.attrelid = typed AND t.attname = r.attname AND NOT t.attisdropped);
  IF dropped IS NOT NULL THEN
    RAISE WARNING 'columns that are not in this database, left out of %: %', typed, dropped;
  END IF;
  EXECUTE format('INSERT INTO %s (%s) SELECT %s FROM %s', typed, cols, vals, raw);
END $$;
SQL
}
# load <folder> <temp table> <its real table> <file>: psql text. The columns were checked before.
load() {
  local header
  header="$(head -n 1 "$1/$4" | tr -d '\r')"
  printf 'CREATE TEMP TABLE raw_%s ("%s" text) ON COMMIT DROP;\n' "$2" "${header//,/\" text, \"}"
  printf "\\\\copy raw_%s FROM '%s/%s' WITH (FORMAT csv, HEADER match)\n" "$2" "$pod_dir" "$4"
  printf 'CREATE TEMP TABLE %s (LIKE %s INCLUDING DEFAULTS) ON COMMIT DROP;\n' "$2" "$3"
  printf "DO \$do\$ BEGIN PERFORM pg_temp.take('raw_%s', '%s'); END \$do\$;\n" "$2" "$2"
}
compared_files=(identity-users.csv organizations-organizations.csv organizations-memberships.csv)
not_comparable="Without it, differences and bring-back are not possible"
load_compared() { # <folder>
  take_function
  load "$1" saved_users identity.users identity-users.csv
  load "$1" saved_organizations organizations.organizations organizations-organizations.csv
  load "$1" saved_memberships organizations.memberships organizations-memberships.csv
}

differences() {
  saved_folder "$1" "$not_comparable" "${compared_files[@]}"
  checked_columns "$1" "${compared_files[@]}"
  to_pod "$1" "${compared_files[@]}"
  {
    echo 'BEGIN;'
    load_compared "$1"
    cat <<'SQL'
\echo 'Organizations that are not in the restored database:'
SELECT s.id, s.name, s.created_at FROM saved_organizations s
WHERE NOT EXISTS (SELECT 1 FROM organizations.organizations o WHERE o.id = s.id) ORDER BY s.created_at;
\echo 'Organizations that are back and had been deleted when `save` ran:'
SELECT o.id, o.name FROM organizations.organizations o
WHERE NOT EXISTS (SELECT 1 FROM saved_organizations s WHERE s.id = o.id) ORDER BY o.name;
\echo 'Members who are not as they were when `save` ran (restored: what this database says; saved: then):'
SELECT coalesce(s.email, u.email) AS email, coalesce(s.oidc_sub, u.oidc_sub) AS oidc_sub,
  organization_id, coalesce(so.name, o.name) AS organization,
  coalesce(r.role || ' ' || r.status, 'no row') AS restored, coalesce(m.role || ' ' || m.status, 'no row') AS saved
FROM organizations.memberships r FULL JOIN saved_memberships m USING (organization_id, user_id)
LEFT JOIN saved_users s ON s.id = user_id
LEFT JOIN identity.users u ON u.id = user_id
LEFT JOIN saved_organizations so ON so.id = organization_id
LEFT JOIN organizations.organizations o ON o.id = organization_id
WHERE (r.role, r.status) IS DISTINCT FROM (m.role, m.status)
ORDER BY organization, email;
ROLLBACK;
SQL
  } | app_sql
}

# The service accepts any pending invitation at the next sign-in, so one that was revoked or used since
# the time restored to, or deleted with its organization (#506), would let its person (back) in. This only takes access away. `all`: with nothing
# saved, every pending one is revoked. The history is as the service's own revoke leaves it, with
# nobody as the actor.
close_invitations() {
  local from="$1"
  [ -n "$from" ] || usage
  if [ "$from" != all ]; then
    saved_folder "$from" "That counts as nothing saved for the invitations: use close-invitations all" \
      organizations-invitations.csv
    checked_columns "$from" organizations-invitations.csv
  fi
  refuse_while_open
  [ "$from" = all ] || to_pod "$from" organizations-invitations.csv
  {
    echo 'BEGIN;'
    echo 'CREATE TEMP TABLE closed (id uuid, organization_id uuid, email text, status text) ON COMMIT DROP;'
    if [ "$from" = all ]; then
      cat <<'SQL'
WITH c AS (
  UPDATE organizations.invitations SET status = 'revoked', updated_at = now() WHERE status = 'pending'
  RETURNING id, organization_id, email, status)
INSERT INTO closed SELECT * FROM c;
SQL
    else
      take_function
      load "$from" saved_invitations organizations.invitations organizations-invitations.csv
      cat <<'SQL'
WITH c AS (
  UPDATE organizations.invitations i SET status = s.status, updated_at = s.updated_at
  FROM saved_invitations s WHERE s.id = i.id AND i.status = 'pending' AND s.status <> 'pending'
  RETURNING i.id, i.organization_id, i.email, i.status)
INSERT INTO closed SELECT * FROM c;
WITH c AS (
  UPDATE organizations.invitations i SET status = 'revoked', updated_at = now()
  WHERE i.status = 'pending' AND NOT EXISTS (SELECT 1 FROM saved_invitations s WHERE s.id = i.id)
  RETURNING i.id, i.organization_id, i.email, i.status)
INSERT INTO closed SELECT * FROM c;
SQL
    fi
    cat <<'SQL'
INSERT INTO organizations.audit_log
  (id, organization_id, entity_type, entity_id, change_type, occurred_at, changed_fields, change)
SELECT gen_random_uuid(), organization_id, 'invitation', id, 'update', now(), ARRAY['status'],
  jsonb_build_object('status', jsonb_build_object('from', 'pending', 'to', status))
FROM closed;
\echo 'Invitations closed:'
SELECT c.email, o.name AS organization, c.status FROM closed c
LEFT JOIN organizations.organizations o ON o.id = c.organization_id ORDER BY o.name, c.email;
COMMIT;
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
  saved_folder "$dir" "$not_comparable" "${compared_files[@]}"
  local files=("${compared_files[@]}")
  for schema in identity organizations; do
    [ ! -f "$dir/$schema-audit.csv" ] || files+=("$schema-audit.csv")
  done
  checked_columns "$dir" "${files[@]}"
  refuse_while_open
  to_pod "$dir" "${files[@]}"
  {
    echo 'BEGIN;'
    load_compared "$dir"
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
      load "$dir" "saved_${schema}_audit" "$schema.audit_log" "$schema-audit.csv"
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
  stop) stop ;;
  save) save "${@:3}" ;;
  gone) gone ;;
  resume) resume "${3:-}" "${4:-}" "${5:-}" ;;
  restored) restored ;;
  differences) differences "${3:-}" ;;
  close-invitations) close_invitations "${3:-}" ;;
  bring-back) bring_back "${3:-}" "${@:4}" ;;
  *) usage ;;
esac
