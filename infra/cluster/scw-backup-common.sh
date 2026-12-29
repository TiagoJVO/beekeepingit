#!/usr/bin/env bash
# Sourced (not executed) by scaleway-up.sh, scw-backup-setup.sh and scw-backup-switch.sh: where the
# database backups of an environment are (NFR-DR-1, D-26, #92) and how to ask the store about them.
# The names are the chart's defaults (charts/postgres/values.yaml, `backup`). The app's database
# and Authentik's each have a path of their own in the bucket, and share the folder name.
#
# The caller sets env_name. S3 calls sign with S3_ACCESS and S3_SECRET, which reach curl on stdin,
# never as arguments.

backup_region=fr-par
backup_endpoint="https://s3.fr-par.scw.cloud"
# A bucket per environment, in a Scaleway project of its own with the same name.
# shellcheck disable=SC2154 # env_name is set by the caller
backup_bucket="beekeepingit-backups-$env_name"
backup_paths=(app authentik)
# The first part of every path in the bucket.
backup_env_path="$env_name"

# How long after targetTime the WAL has to reach, so that it holds a commit later than targetTime:
# the heartbeat commits every 5 minutes. Without such a commit a restore fails.
restore_margin=600

# Another store, for backup-drill.yml only, on its throwaway cluster. BK_BACKUP_OVERRIDE=1 is the one
# switch for every override, so that a real run does not take up a variable that was left in the
# shell, and it is refused unless kubectl points at a k3d cluster. The scripts that make real
# Scaleway things drop it.
if [ "${BK_BACKUP_OVERRIDE:-}" = 1 ]; then
  if ! [[ "$(kubectl config current-context 2>/dev/null)" == k3d-* ]]; then
    echo "error: BK_BACKUP_OVERRIDE works on a k3d cluster only" >&2
    exit 1
  fi
  backup_endpoint="${BK_BACKUP_ENDPOINT:-$backup_endpoint}"
  backup_bucket="${BK_BACKUP_BUCKET:-$backup_bucket}"
  backup_env_path="${BK_BACKUP_ENV_PATH:-$backup_env_path}"
  restore_margin="${BK_BACKUP_WAL_MARGIN_SECONDS:-$restore_margin}"
fi

# stored_in <suffix under a database's path>: prints 1 when either database has an object there.
stored_in() {
  local path one
  for path in "${backup_paths[@]}"; do
    one="$(stored_backups "$backup_env_path/$path/$1")" || return 1
    if [ "$one" = 1 ]; then
      echo 1
      return 0
    fi
  done
  echo 0
}

# s3_request <method> <path and query> [file to send]: prints the HTTP status and leaves the answer
# in the file S3_ANSWER. Fails only when the store cannot be reached.
s3_request() {
  local method="$1" path="$2" file="${3:-/dev/null}"
  local headers=(-H "x-amz-content-sha256: $(openssl dgst -sha256 -r "$file" | cut -d' ' -f1)")
  if [ "$file" != /dev/null ]; then
    headers+=(-H "Content-MD5: $(openssl dgst -md5 -binary "$file" | base64)" --data-binary "@$file")
  fi
  printf 'user = "%s:%s"\n' "$S3_ACCESS" "$S3_SECRET" |
    curl -sS -K - --aws-sigv4 "aws:amz:$backup_region:s3" --max-time 60 -X "$method" "${headers[@]}" \
      -o "$S3_ANSWER" -w '%{http_code}' "$backup_endpoint/$path"
}

# stored_backups <prefix>: prints 1 when the bucket holds an object under the prefix, else 0. Fails
# when the store does not say: that is never read as "nothing there".
stored_backups() {
  local prefix="${1//\//%2F}" status count S3_ANSWER
  S3_ANSWER="$(mktemp)"
  status="$(s3_request GET "$backup_bucket?list-type=2&max-keys=1&prefix=$prefix")" || return 1
  count="$(sed -n 's/.*<KeyCount>\([0-9]*\)<\/KeyCount>.*/\1/p' "$S3_ANSWER")"
  rm -f "$S3_ANSWER"
  if [ "$status" != 200 ] || [ -z "$count" ]; then
    echo "error: could not list the bucket '$backup_bucket' (HTTP $status)" >&2
    return 1
  fi
  if [ "$count" = 0 ]; then echo 0; else echo 1; fi
}

# stored_list <prefix>: a line "<key> <size> <last modified>" per object under the prefix. Fails when
# the store does not say.
stored_list() {
  local prefix="${1//\//%2F}" after="" status page S3_ANSWER
  S3_ANSWER="$(mktemp)"
  while :; do
    status="$(s3_request GET "$backup_bucket?list-type=2&prefix=$prefix${after:+&start-after=${after//\//%2F}}")" || return 1
    if [ "$status" != 200 ] || ! grep -q '<ListBucketResult' "$S3_ANSWER"; then
      echo "error: could not list the bucket '$backup_bucket' (HTTP $status)" >&2
      return 1
    fi
    page="$(awk '
      function field(tag) {
        if (!match($0, "<" tag ">[^<]*")) return ""
        return substr($0, RSTART + length(tag) + 2, RLENGTH - length(tag) - 2)
      }
      BEGIN { RS = "<Contents>" }
      NR > 1 { print field("Key"), field("Size"), field("LastModified") }' "$S3_ANSWER")"
    [ -z "$page" ] || printf '%s\n' "$page"
    grep -q '<IsTruncated>true</IsTruncated>' "$S3_ANSWER" || break
    after="$(tail -n 1 <<<"$page" | cut -d' ' -f1)"
    [ -n "$after" ] || return 1
  done
  rm -f "$S3_ANSWER"
}

# finished_backup <list> <prefix> <before, in epoch seconds>: the first WAL segment of the newest base
# backup under the prefix that is complete and ended before that time, or nothing. It reads the
# backup.info, so it also shows that the key can read.
finished_backup() {
  local list="$1" prefix="$2" before="$3" id status ended S3_ANSWER
  S3_ANSWER="$(mktemp)"
  while read -r id; do
    [ -n "$id" ] || continue
    awk -v dir="$prefix/base/$id/data" 'index($1, dir) == 1 && $1 ~ /\.tar/ && $2 > 0 { found = 1 }
      END { exit !found }' <<<"$list" || continue
    status="$(s3_request GET "$backup_bucket/$prefix/base/$id/backup.info")" || return 1
    if [ "$status" != 200 ]; then
      echo "error: could not read $prefix/base/$id/backup.info (HTTP $status)" >&2
      return 1
    fi
    grep -q '^status=DONE' "$S3_ANSWER" || continue
    ended="$(sed -n 's/^end_time=//p' "$S3_ANSWER")"
    [ -n "$ended" ] && ended="$(date -u -d "$ended" +%s)" || return 1
    [ "$ended" -lt "$before" ] || continue
    sed -n 's/^begin_wal=//p' "$S3_ANSWER"
    break
  done < <(sed -n "s|^$prefix/base/\([^/]*\)/backup\.info .*|\1|p" <<<"$list" | sort -r)
  rm -f "$S3_ANSWER"
}

# restore_problem <from> <targetTime> [<app's last WAL> <Authentik's last WAL>]: why a restore of both
# databases from the folder <from> to that time cannot work, or nothing. It needs no cluster. The last
# WAL each running database says it archived, where known, has to be there too: the time a file was
# stored says nothing about the time of what it holds. Fails when the store does not say.
restore_problem() {
  local from="$1" target="$2" last=("${@:3}") i=-1 at need path prefix list begin next n name stored newest
  if ! at="$(date -u -d "$target" +%s 2>/dev/null)" || [ -z "$target" ]; then
    echo "'$target' is not a time to restore to"
    return 0
  fi
  need="$(date -u -d "@$((at + restore_margin))" +%Y-%m-%dT%H:%M:%S)"
  for path in "${backup_paths[@]}"; do
    i=$((i + 1))
    prefix="$backup_env_path/$path/$from"
    list="$(stored_list "$prefix/")" || return 1
    begin="$(finished_backup "$list" "$prefix" "$at")" || return 1
    if [ -z "$begin" ]; then
      echo "the $path database has no finished base backup in folder '$from' that ended before $target"
      return 0
    fi
    # WAL segments in order, from the backup's first one, up to the first one missing. A name is the
    # timeline, the log file and one of its 256 segments, 8 hex digits each.
    next=$((16#${begin:8:8} * 256 + 16#${begin:16:8})) newest=""
    while read -r name stored; do
      n=$((16#${name:8:8} * 256 + 16#${name:16:8}))
      [ "$n" -le "$next" ] || break
      if [ "$n" -eq "$next" ]; then next=$((next + 1)); elif [ -z "$newest" ]; then continue; fi
      if [[ "$stored" > "$newest" ]]; then newest="$stored"; fi
    done < <(sed -nE "s|^$prefix/wals/[0-9A-F]{16}/([0-9A-F]{24})(\.gz)? [0-9]+ (.*)|\1 \3|p" <<<"$list" |
      LC_ALL=C sort -k1.9)
    if [[ "${newest:0:19}" < "$need" ]]; then
      echo "the WAL of the $path database in folder '$from' reaches, without a gap, only ${newest:-nothing}; it has to reach ${need}Z, 10 minutes after $target"
      return 0
    fi
    name="${last[$i]:-}"
    if [ -n "$name" ] && [ $((16#${name:8:8} * 256 + 16#${name:16:8})) -ge "$next" ]; then
      echo "the $path database says it archived the WAL $name, which the store does not have in one unbroken run from the backup on"
      return 0
    fi
  done
}

# empty_start_problem <release file in gitops>: what speaks against creating the database anew, or
# nothing. An empty database that opens to devices tells their users they have no organization, and
# their devices then erase themselves (#990). BK_START_EMPTY=<cluster name> accepts that. A restore
# that cannot work speaks against it too. Fails when it cannot tell. The caller sets env_name and
# cluster_name.
empty_start_problem() {
  local file="$1" enabled folder restore in_folder any
  if [ ! -f "$file" ]; then
    echo "error: '$file' does not exist, so it is unknown whether backups are on" >&2
    return 1
  fi
  enabled="$(yq -r '.spec.values.global.backups.enabled // false' "$file")" || return 1
  folder="$(yq -r '.spec.values.global.backups.folder // "1"' "$file")" || return 1
  restore="$(yq -r '.spec.values.global.backups.restore.from // ""' "$file")" || return 1

  if [ -z "${BACKUP_ACCESS_KEY:-}" ] || [ -z "${BACKUP_SECRET_KEY:-}" ]; then
    if [ "$enabled" = true ] || [ -n "$restore" ]; then
      echo "backups are on in gitops, but BACKUP_ACCESS_KEY and BACKUP_SECRET_KEY are not set (cluster-ops has them)"
    else
      echo "warning: BACKUP_ACCESS_KEY and BACKUP_SECRET_KEY are not set, so stored backups cannot be seen: a new database starts empty without asking" >&2
    fi
    return 0
  fi
  local S3_ACCESS="$BACKUP_ACCESS_KEY" S3_SECRET="$BACKUP_SECRET_KEY"

  # The database writes into `folder`, so it has to be unused, restore or not.
  if [ "$enabled" = true ]; then
    in_folder="$(stored_in "$folder/")" || return 1
    if [ "$in_folder" = 1 ]; then
      echo "the backups folder '$folder' is already used; a new database needs a new global.backups.folder in gitops"
      return 0
    fi
  fi
  if [ -n "$restore" ]; then
    local target
    target="$(yq -r '.spec.values.global.backups.restore.targetTime // ""' "$file")" || return 1
    restore_problem "$restore" "$target"
    return
  fi
  # shellcheck disable=SC2154 # cluster_name is set by the caller
  if [ "${BK_START_EMPTY:-}" = "$cluster_name" ]; then return 0; fi
  any="$(stored_in "")" || return 1
  if [ "$enabled" = true ] || [ "$any" = 1 ]; then
    echo "the database would start empty although there are backups (on in gitops, or stored in '$backup_bucket'). To restore them, set global.backups.restore first (docs/operations/backups.md). To start empty, confirm with BK_START_EMPTY=$cluster_name (cluster-ops: confirm=$cluster_name)"
  fi
}
