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

# Another store, for the backup drill only. BK_BACKUP_OVERRIDE=1 must be set too, so that a real run
# does not take up a variable that was left in the shell.
if [ "${BK_BACKUP_OVERRIDE:-}" = 1 ]; then
  backup_endpoint="${BK_BACKUP_ENDPOINT:-$backup_endpoint}"
  backup_bucket="${BK_BACKUP_BUCKET:-$backup_bucket}"
  backup_env_path="${BK_BACKUP_ENV_PATH:-$backup_env_path}"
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

# empty_start_problem <release file in gitops>: what speaks against creating the database anew, or
# nothing. An empty database that opens to devices tells their users they have no organization, and
# their devices then erase themselves (#990). BK_START_EMPTY=<cluster name> accepts that. Fails when
# it cannot tell. The caller sets env_name and cluster_name.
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
  # shellcheck disable=SC2154 # cluster_name is set by the caller
  if [ -n "$restore" ] || [ "${BK_START_EMPTY:-}" = "$cluster_name" ]; then return 0; fi
  any="$(stored_in "")" || return 1
  if [ "$enabled" = true ] || [ "$any" = 1 ]; then
    echo "the database would start empty although there are backups (on in gitops, or stored in '$backup_bucket'). To restore them, set global.backups.restore first (docs/operations/backups.md). To start empty, confirm with BK_START_EMPTY=$cluster_name (cluster-ops: confirm=$cluster_name)"
  fi
}
