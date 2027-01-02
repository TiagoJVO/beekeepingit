#!/usr/bin/env bash
# Sets up, once per environment, where the database backups go (NFR-DR-1, NFR-SEC-1, D-26, #92,
# #1035). The OWNER runs it, with their own Scaleway key and `gh` signed in:
#
#   infra/cluster/scw-backup-setup.sh staging|prod
#   infra/cluster/scw-backup-setup.sh staging|prod key-check <folder>
#
# It creates what is missing of:
#   - the Scaleway project beekeepingit-backups-<env>, apart from the cluster's, with a versioned
#     bucket of the same name;
#   - the bucket's expiry: objects go after 7 days (staging) or 14 (prod), and their old versions as
#     many days later, so that what a leaked key overwrites can still be got back;
#   - an IAM application per database (-app, -authentik), whose key may list the bucket, read and
#     write that database's path, and NOT delete;
#   - a third one for the watch (backup-watch.yml), whose key may only list the bucket;
#   - the bucket's policy, which holds each of them to that and keeps everything for you;
#   - the GitHub environment secrets BACKUP_{APP,AUTHENTIK}_{ACCESS_KEY,SECRET_KEY}, from which
#     cluster-ops `up` makes the cluster's Secrets;
#   - an encryption key per database (SSE-C: Scaleway encrypts with it and does not keep it), as the
#     GitHub secrets BACKUP_{APP,AUTHENTIK}_SSE_KEY, and first as a file of yours in
#     ~/beekeepingit-backup-keys/. WITHOUT THAT KEY THE BACKUPS CANNOT BE READ BY ANYBODY;
#   - the GitHub environment `backup-watch`, which only `main` can use, with the watch's secrets and
#     the date each key ends.
# The storage keys end after 360 days: the organization refuses a key of more than a year. Each key
# is tried before it is stored; a storage key that can do more than it should is deleted. What the
# keys are tried with is deleted again. No key is ever shown. It asks before it does what could
# leave backups that nobody can read: which file to store, or whether to make a new key while the
# store holds files. A secret that is there is held against your files: one of them has to open the
# newest backup.
#
# Safe to run again: the expiry, the rights and the policy are set again, and no new key is made
# while its secrets exist. To replace a storage key: delete one of its secrets, run this again, run
# cluster-ops `up`, and only then delete the old key in the console. An encryption key is replaced
# only after a leak or a lost copy (docs/operations/backups.md, "After a leak").
#
# `key-check` changes nothing: it reads the newest backup of each database in the folder with the
# keys in your files.
#
# Needs scw, gh, curl, jq, openssl and python3: in WSL, `mise exec -- infra/cluster/scw-backup-setup.sh <env>`.
# The owner's key is SCW_ACCESS_KEY/SCW_SECRET_KEY, or else the `scw init` profile. infra/cluster/.env
# is deliberately not read: the key kept there is the cluster's.
set -euo pipefail
# Also inside $( ): a call that fails there stops the script.
shopt -s inherit_errexit

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo=TiagoJVO/beekeepingit
watch_env=backup-watch
# The version the commands below were written against (mise.toml).
scw_needed=2.69.0

usage() {
  echo "usage: $0 staging|prod [key-check <folder>]" >&2
  exit 1
}
die() {
  echo "error: $1" >&2
  exit 1
}

env_name="${1:-}" action="${2:-}" folder="${3:-}"
case "$env_name" in
  staging) days=7 gate=staging-gate ;;
  prod) days=14 gate=production-gate ;;
  *) usage ;;
esac
case "$action" in
  "") ;;
  key-check)
    [[ "$folder" =~ ^[a-z0-9]([a-z0-9-]{0,30}[a-z0-9])?$ && "$folder" != probe ]] ||
      die "'$folder' is not a folder name"
    ;;
  *) usage ;;
esac
# This makes the real store: never another one.
unset BK_BACKUP_OVERRIDE
# shellcheck source=infra/cluster/scw-backup-common.sh
. "$script_dir/scw-backup-common.sh"
project="$backup_bucket"

# jq first: the version check reads with it.
for bin in jq scw gh curl openssl python3; do
  command -v "$bin" >/dev/null 2>&1 || {
    echo "error: '$bin' not found on PATH (run this in WSL with 'mise exec --')" >&2
    exit 1
  }
done
scw_version="$(scw version -o json | jq -r .version)"
if [ "$(printf '%s\n' "$scw_needed" "$scw_version" | sort -V | head -1)" != "$scw_needed" ]; then
  echo "error: scw $scw_version is older than $scw_needed (run this with 'mise exec --')" >&2
  exit 1
fi

owner_access="${SCW_ACCESS_KEY:-$(scw config get access-key)}"
owner_secret="${SCW_SECRET_KEY:-$(scw config get secret-key)}"

# id_of <name>: the id of the entry of exactly that name in the JSON list on stdin, or nothing.
id_of() { jq -r --arg name "$1" 'map(select(.name == $name)) | .[0].id // empty'; }

# opening_file <database> <object>: the first of your files of that database, the last by name first,
# whose key the object is stored with, or nothing. Fails when the store cannot be asked.
opening_file() {
  local file problem
  while read -r file; do
    if [ -z "$file" ] || ! is_sse_key "$(file_key "$file")"; then continue; fi
    problem="$(S3_SSE_KEY="$(file_key "$file")" encryption_problem "$backup_bucket/$2")" || return 1
    if [ -z "$problem" ]; then
      echo "$file"
      return 0
    fi
  done < <(find "$backup_key_dir" -name "$env_name-$1-*.key" 2>/dev/null | LC_ALL=C sort -r)
}

# key_check: does a file of yours open the newest base backup of each database in the folder?
key_check() {
  local project_id path prefix list object opened failed="" S3_ACCESS S3_SECRET S3_SSE_KEY
  project_id="$(scw account project list name="$project" -o json | id_of "$project")"
  [ -n "$project_id" ] || die "there is no Scaleway project '$project'"
  S3_ACCESS="$owner_access@$project_id" S3_SECRET="$owner_secret"
  for path in "${backup_paths[@]}"; do
    prefix="$backup_env_path/$path/$folder"
    list="$(stored_list "$prefix/")" || return 1
    object="$(newest_info "$list" "$prefix")"
    if [ -z "$object" ]; then
      echo "error: there is no backup of the $path database in folder '$folder'" >&2
      failed=1
      continue
    fi
    opened="$(opening_file "$path" "$object")" || return 1
    if [ -n "$opened" ]; then
      echo "ok: $opened opens $object"
    else
      echo "error: no file of the $path database in $backup_key_dir opens $object" >&2
      failed=1
    fi
  done
  [ -z "$failed" ]
}
if [ "$action" = key-check ]; then
  key_check
  exit
fi

# The bucket policy names you, so your key must be a user's. Looked up first: nothing is made yet.
owner_user="$(scw iam api-key list -o json |
  OWNER_KEY="$owner_access" jq -r 'map(select(.access_key == env.OWNER_KEY)) | .[0].user_id // empty')"
if [ -z "$owner_user" ]; then
  echo "error: your Scaleway key must be a user's API key, not an application's" >&2
  exit 1
fi

# 1. The project and the bucket.
project_id="$(scw account project list name="$project" -o json | id_of "$project")"
if [ -z "$project_id" ]; then
  echo "creating the Scaleway project '$project'"
  project_id="$(scw account project create name="$project" -o json | jq -er .id)"
fi
echo "looking for the bucket (an error that it does not exist is expected the first time)"
if ! scw object bucket get "$backup_bucket" project-id="$project_id" region="$backup_region" >/dev/null; then
  echo "creating the bucket '$backup_bucket'"
  # Bucket names are shared by all of Scaleway's users: if this one is taken, set
  # postgres.backup.bucket in gitops and change backup_bucket in scw-backup-common.sh.
  scw object bucket create "$backup_bucket" project-id="$project_id" region="$backup_region" enable-versioning=true >/dev/null
fi
scw object bucket update "$backup_bucket" project-id="$project_id" region="$backup_region" enable-versioning=true >/dev/null

# 2. The expiry. The `scw` CLI cannot set it, so S3 does; `@project` picks the project.
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
export S3_ANSWER="$work/answer"
cat >"$work/lifecycle.xml" <<XML
<LifecycleConfiguration><Rule><ID>expire-backups</ID><Filter><Prefix></Prefix></Filter><Status>Enabled</Status><Expiration><Days>$days</Days></Expiration><NoncurrentVersionExpiration><NoncurrentDays>$days</NoncurrentDays></NoncurrentVersionExpiration><AbortIncompleteMultipartUpload><DaysAfterInitiation>1</DaysAfterInitiation></AbortIncompleteMultipartUpload></Rule></LifecycleConfiguration>
XML
S3_ACCESS="$owner_access@$project_id" S3_SECRET="$owner_secret"
status="$(s3_request PUT "$backup_bucket?lifecycle=" "$work/lifecycle.xml")"
if [ "$status" != 200 ]; then
  echo "error: could not set the expiry of '$backup_bucket' (HTTP $status):" >&2
  cat "$S3_ANSWER" >&2
  exit 1
fi
echo "objects in '$backup_bucket' expire after $days days, their old versions $days days later"

# 3. Who the cluster and the watch are, and what each may do in the project.

# application <name> <permission set>...: makes what is missing and sets the rights; prints the id.
application() {
  local name="$1" id policy_id rules i=0 set_name
  shift
  id="$(scw iam application list name="$name" -o json | id_of "$name")"
  if [ -z "$id" ]; then
    echo "creating the IAM application '$name'" >&2
    id="$(scw iam application create name="$name" -o json | jq -er .id)"
  fi
  rules=("rules.0.project-ids.0=$project_id")
  for set_name in "$@"; do
    rules+=("rules.0.permission-set-names.$i=$set_name")
    i=$((i + 1))
  done
  policy_id="$(scw iam policy list policy-name="$name" -o json | jq -r --arg name "$name" 'map(select(.name == $name)) | .[0].id // empty')"
  if [ -z "$policy_id" ]; then
    scw iam policy create name="$name" application-id="$id" "${rules[@]}" -o json >/dev/null
  else
    scw iam rule update "$policy_id" "${rules[@]}" -o json >/dev/null
  fi
  echo "$id"
}
app_rights=(ObjectStorageObjectsRead ObjectStorageObjectsWrite ObjectStorageBucketsRead)
app_id="$(application "$project-app" "${app_rights[@]}")"
authentik_id="$(application "$project-authentik" "${app_rights[@]}")"
watch_app_id="$(application "$project-watch" ObjectStorageObjectsRead)"

# 4. The bucket's policy. IAM cannot narrow a key to less than a whole project's objects, this can.
# What it does not name is refused. Listing has no prefix condition: a HeadBucket, which every
# backup command makes, carries no prefix.
jq -n --arg bucket "$backup_bucket" --arg env "$backup_env_path" --arg app "$app_id" \
  --arg authentik "$authentik_id" --arg watch "$watch_app_id" --arg owner "$owner_user" '
  def allow($sid; $who; $actions; $on):
    {Sid: $sid, Effect: "Allow", Principal: {SCW: $who}, Action: $actions, Resource: $on};
  def database($name; $id):
    allow($name + "-list"; "application_id:" + $id; ["s3:ListBucket"]; $bucket),
    allow($name + "-files"; "application_id:" + $id;
      ["s3:GetObject", "s3:PutObject", "s3:ListMultipartUploadParts", "s3:AbortMultipartUpload"];
      $bucket + "/" + $env + "/" + $name + "/*");
  {Version: "2023-04-17", Id: "database-backups", Statement: [
    database("app"; $app),
    database("authentik"; $authentik),
    allow("watch"; "application_id:" + $watch; "s3:ListBucket"; $bucket),
    allow("owner"; "user_id:" + $owner; "s3:*"; [$bucket, $bucket + "/*"])]}' >"$work/policy.json"
status="$(s3_request PUT "$backup_bucket?policy=" "$work/policy.json")"
if [ "$status" != 200 ] && [ "$status" != 204 ]; then
  echo "error: could not set the policy of '$backup_bucket' (HTTP $status)" >&2
  exit 1
fi
echo "the bucket policy is set"

# 5. The GitHub environment of the watch. Its branch rule comes before it holds a key.
env_api="repos/$repo/environments/$watch_env"
gh api -X PUT "$env_api" -F 'deployment_branch_policy[protected_branches]=false' \
  -F 'deployment_branch_policy[custom_branch_policies]=true' >/dev/null
branches="$(gh api "$env_api/deployment-branch-policies" --jq '.branch_policies[].name')"
if grep -qvx -e main -e '' <<<"$branches"; then
  echo "error: the '$watch_env' environment lets branches other than main use it; remove them in the repository settings" >&2
  exit 1
fi
if ! grep -qx main <<<"$branches"; then
  gh api -X POST "$env_api/deployment-branch-policies" -f name=main -f type=branch >/dev/null
fi

# 6. The keys. Listed first, so that a `gh` that fails stops here, before a key exists.
gate_secrets="$(gh secret list --env "$gate" --repo "$repo" --json name --jq '.[].name')"
watch_secrets="$(gh secret list --env "$watch_env" --repo "$repo" --json name --jq '.[].name')"

# A key that can do too much, or one that was never tried, is not kept. What the keys are tried with
# goes too, also after a failure: a file left under a database's path would read as a backup.
pending=""
probes=()
cleanup() {
  local one status retries=5
  if [ -n "$pending" ]; then
    scw iam api-key delete "$pending" >/dev/null ||
      echo "error: could not delete the new API key; delete it in the console (project '$project')" >&2
  fi
  export S3_ANSWER="$work/answer"
  for one in "${probes[@]}"; do
    # A connection can fail for a moment. The tries again are shared, so that a store that stays
    # away does not hold the end up for every file.
    until status="$(S3_ACCESS="$owner_access@$project_id" S3_SECRET="$owner_secret" s3_request DELETE "$one")" &&
      [ "$status" = 204 ]; do
      if [ "$retries" = 0 ]; then
        echo "error: could not delete '$one' (HTTP $status). If it is there, delete it in the console: until it expires, a new database will think there are backups" >&2
        break
      fi
      retries=$((retries - 1))
      sleep "${BK_BACKUP_POLL_SECONDS:-10}"
    done
  done
  rm -rf "$work"
}
trap cleanup EXIT

# probe_in <database>: sets `probe` to a new name under its path, and has it deleted at the end.
probe_in() {
  probe="$backup_bucket/$backup_env_path/$1/probe/$(openssl rand -hex 8)"
  probes+=("$probe")
}
as_owner() { S3_ACCESS="$owner_access@$project_id" S3_SECRET="$owner_secret" S3_SSE_KEY=""; }

# new_key <application id> <description>: sets S3_ACCESS, S3_SECRET and key_ends.
new_key() {
  local key
  key="$(scw iam api-key create application-id="$1" default-project-id="$project_id" expires-at=+360d description="$2" -o json)"
  S3_ACCESS="$(jq -er .access_key <<<"$key")"
  pending="$S3_ACCESS"
  S3_SECRET="$(jq -er .secret_key <<<"$key")"
  key_ends="$(jq -er '.expires_at[0:10]' <<<"$key")"
}

# answers <status> <s3_request arguments>: waits for that status. A new policy can take 5 minutes to
# apply. Leaves the last status in `status`.
answers() {
  local want="$1" attempts=0
  shift
  until status="$(s3_request "$@")" && [ "$status" = "$want" ]; do
    attempts=$((attempts + 1))
    [ "$attempts" -lt 40 ] || return 1
    sleep "${BK_BACKUP_POLL_SECONDS:-10}"
  done
}

# store_key <environment> <secret name's start> <variable of the end date> <the secrets there now>
store_key() {
  local one
  # Both go before either is written: a run that stops halfway must not leave the halves of two
  # keys, which the next run would keep.
  for one in "${2}ACCESS_KEY" "${2}SECRET_KEY"; do
    if grep -qx "$one" <<<"$4"; then gh secret delete "$one" --env "$1" --repo "$repo"; fi
  done
  # The date first: a secret stored without it would be kept by the next run.
  gh variable set "$3" --env "$watch_env" --repo "$repo" --body "$key_ends"
  printf %s "$S3_ACCESS" | gh secret set "${2}ACCESS_KEY" --env "$1" --repo "$repo"
  printf %s "$S3_SECRET" | gh secret set "${2}SECRET_KEY" --env "$1" --repo "$repo"
  pending=""
}

# has_secrets <list> <secret name's start>
has_secrets() { grep -qx "${2}ACCESS_KEY" <<<"$1" && grep -qx "${2}SECRET_KEY" <<<"$1"; }

upper="$(tr '[:lower:]' '[:upper:]' <<<"$env_name")"
echo probe >"$work/probe"

# must_refuse <what> <s3_request arguments>: waits for the refusal. Until the bucket policy applies,
# the key's IAM rights let it read, write and copy in the whole project.
must_refuse() {
  local what="$1"
  shift
  answers 403 "$@" || die "the new key was not refused $what (HTTP $status) — removing it"
}

# A database's: it must write and list its own path, must not delete, and must neither read, write
# nor copy the other database's.
storage_key() { # <database> <application id> <the other database>
  local name="BACKUP_${1^^}_" theirs mine
  if has_secrets "$gate_secrets" "$name"; then
    echo "the '$gate' environment already holds a storage key of the $1 database — keeping it"
    return
  fi
  # A file of yours in the other path, for it to fail to read and to copy.
  as_owner
  probe_in "$3"
  theirs="$probe"
  answers 200 PUT "$theirs" "$work/probe" || die "your key cannot write to '$backup_bucket' (HTTP $status)"
  new_key "$2" "database backups of $env_name, $1"
  probe_in "$1"
  mine="$probe"
  answers 200 PUT "$mine" "$work/probe" || die "the new key cannot write to '$backup_bucket' (HTTP $status)"
  stored_backups "$backup_env_path/$1/probe/" >/dev/null
  # A name that is not there, in its own path: a key that may read and list is told so (404). A
  # store that answers 403 there would make the watch key's 403 below prove nothing.
  probe_in "$1"
  answers 404 GET "$probe" ||
    die "the new key was not told that a name in its own path is not there (HTTP $status, not 404), so a refused read proves nothing — removing it"
  # One try: its IAM rights hold no delete, with or without the policy.
  status="$(s3_request DELETE "$mine")"
  [ "$status" = 403 ] || die "the new key was not refused a delete (HTTP $status) — removing it"
  must_refuse "a read in the other path" GET "$theirs"
  probe_in "$1"
  S3_COPY_SOURCE="$theirs" must_refuse "a copy from the other path" PUT "$probe"
  probe_in "$3"
  must_refuse "a write in the other path" PUT "$probe" "$work/probe"
  echo "the new $1 key can write its own path, and cannot delete or reach the other one"
  store_key "$gate" "$name" "${upper}_${1^^}_KEY_EXPIRES" "$gate_secrets"
}
storage_key app "$app_id" authentik
storage_key authentik "$authentik_id" app

# The watch's: it must list, and must neither read nor write.
if has_secrets "$watch_secrets" "${upper}_WATCH_"; then
  echo "the '$watch_env' environment already holds a watch key of $env_name — keeping it"
else
  # An encrypted file for it to fail to read, under a key that is kept nowhere.
  as_owner
  S3_SSE_KEY="$(openssl rand -base64 32)"
  probe_in app
  sealed="$probe"
  answers 200 PUT "$sealed" "$work/probe" || die "your key cannot write to '$backup_bucket' (HTTP $status)"
  S3_SSE_KEY=""
  new_key "$watch_app_id" "backup watch of $env_name"
  answers 200 GET "$backup_bucket?list-type=2&max-keys=1" ||
    die "the watch key cannot list '$backup_bucket' (HTTP $status)"
  # A name that is not there: a key that may read is told so (404). The store can refuse an
  # encrypted file for the missing key alone (400), so that file does not show it.
  probe_in app
  answers 403 GET "$probe" || die "the watch key was not refused a read (HTTP $status) — removing it"
  status="$(s3_request GET "$sealed")"
  [ "$status" = 403 ] || [ "$status" = 400 ] ||
    die "the watch key was not refused a read (HTTP $status) — removing it"
  answers 403 PUT "$probe" "$work/probe" ||
    die "the watch key was not refused a write (HTTP $status) — removing it"
  echo "the watch key can list and can neither read nor write"
  store_key "$watch_env" "${upper}_WATCH_" "${upper}_WATCH_KEY_EXPIRES" "$watch_secrets"
fi

# 7. The encryption keys. A file of yours first, then the secret, from that file.
stamp="$(date -u +%Y%m%dT%H%M%SZ)"

# kept_key <database> <valid files>: the secret is there and cannot be read back. Is your copy of it?
kept_key() {
  local database="$1" name="BACKUP_${1^^}_SSE_KEY" list object opened recover answer
  shift
  local to="$backup_key_dir/$env_name-$database-$stamp.key"
  recover="Put your copy from the password manager back as $to, or get it from the
cluster (in a shell with its kubeconfig):
  (umask 077; mkdir -p $backup_key_dir; kubectl -n beekeepingit-$env_name get secret beekeepingit-backup-$database -o jsonpath='{.data.SSE_KEY}' | base64 -d >$to.tmp && [ -s $to.tmp ] && mv $to.tmp $to)"
  [ $# -gt 0 ] || die "the '$gate' environment holds $name, and this machine has no copy of it, which GitHub cannot show.
$recover
Where neither has it, replace the key (docs/operations/backups.md, \"Replace the encryption keys\")."
  as_owner
  list="$(stored_list "$backup_env_path/$database/")"
  # The newest base backup of any folder.
  object="$(sed -nE "s|^($backup_env_path/$database/[^/]+/base/[^/]+/backup\.info) [0-9]+ (.*)|\2 \1|p" <<<"$list" |
    LC_ALL=C sort | tail -n 1 | cut -d' ' -f2)"
  if [ -z "$object" ]; then
    echo "the '$gate' environment already holds $name — keeping it. There is no backup yet, so your copy was NOT compared with it: \`scw-backup-switch.sh $env_name check <folder>\` does that"
    return
  fi
  opened="$(opening_file "$database" "$object")"
  if [ -n "$opened" ]; then
    echo "the '$gate' environment already holds $name — keeping it ($opened opens $object)"
    return
  fi
  # Not a reason to stop for good: after a lost copy, no file opens what was written before.
  echo "your copy of $name was NOT proven: none of your files opens the newest backup, '$object'. Either the key was replaced and there is no backup with the new one yet, and the old file is lost; or the secret holds a key you have no file of."
  echo "Type 'keep' only if the key was replaced and the old file is lost."
  read -r answer || answer=""
  [ "$answer" = keep ] || die "put the right file back and run this again.
$recover"
  echo "the '$gate' environment already holds $name — keeping it, NOT proven"
}

encryption_key() { # <database> <the other database>
  local name="BACKUP_${1^^}_SSE_KEY" files valid=() one file="" answer list others problem
  shopt -s nullglob
  files=("$backup_key_dir/$env_name-$1-"*.key)
  shopt -u nullglob
  for one in "${files[@]}"; do
    ! is_sse_key "$(file_key "$one")" || valid+=("$one")
  done

  if grep -qx "$name" <<<"$gate_secrets"; then
    kept_key "$1" "${valid[@]}"
    return
  fi
  if [ "${#files[@]}" != 0 ]; then
    echo "'$gate' has no $name, and you have:"
    printf '  %s\n' "${files[@]##*/}"
    echo "Type 'use' to store the key of one of them, or 'new' to make another one (the files stay)."
    read -r answer || answer=""
    case "$answer" in
      use)
        file="${files[0]}"
        if [ "${#files[@]}" != 1 ]; then
          echo "Which one? Type its name."
          read -r answer || answer=""
          file=""
          for one in "${files[@]}"; do
            [ "${one##*/}" != "$answer" ] || file="$one"
          done
          [ -n "$file" ] || die "'$answer' is not one of them: nothing was stored"
        fi
        ;;
      new) ;;
      *) die "nothing was stored" ;;
    esac
  else
    # Files in the store are there for a key that was made before: a new one opens none of them.
    as_owner
    list="$(stored_list "$backup_env_path/$1/")"
    others="$(cut -d' ' -f1 <<<"$list" | grep -v "^$backup_env_path/$1/probe/" || true)"
    if [ -n "$others" ]; then
      echo "the store already holds files of the $1 database, and there is no $name and no file of yours. A new key does not open them. Put the old file back as $backup_key_dir/$env_name-$1-$stamp.key, run this again and answer 'use'; or type 'new' to make a new key all the same."
      read -r answer || answer=""
      [ "$answer" = new ] || die "nothing was stored"
    fi
  fi
  if [ -z "$file" ]; then
    file="$backup_key_dir/$env_name-$1-$stamp.key"
    (umask 077 && mkdir -p "$backup_key_dir" && set -C && openssl rand -base64 32 | tr -d '\n' >"$file") ||
      die "could not write '$file'"
    echo "a new encryption key of the $1 database is in $file"
  fi

  as_owner
  S3_SSE_KEY="$(file_key "$file")"
  is_sse_key "$S3_SSE_KEY" || die "'$file' does not hold a key: 32 bytes in base64"
  ! owner_has_key "$2" "$S3_SSE_KEY" ||
    die "'$file' holds the same key as a file of the $2 database: each database has its own"
  probe_in "$1"
  answers 200 PUT "$probe" "$work/probe" ||
    die "the store does not take a file encrypted with the key (HTTP $status)"
  problem="$(encryption_problem "$probe")"
  [ -z "$problem" ] || die "$problem"
  file_key "$file" | gh secret set "$name" --env "$gate" --repo "$repo"
  S3_SSE_KEY=""
}
encryption_key app authentik
encryption_key authentik app

cat <<EOF

Done. The keys are in the '$gate' and '$watch_env' GitHub environments, and the encryption keys also
in $backup_key_dir.
COPY THOSE FILES TO YOUR PASSWORD MANAGER NOW. Without them, after GitHub and the cluster are gone,
nobody can read the backups.
Next: run cluster-ops \`up\` for $env_name, which installs the plugin and makes the cluster's Secrets.
Backups stay off until gitops turns them on (docs/operations/backups.md).
EOF
