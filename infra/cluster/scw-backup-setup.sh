#!/usr/bin/env bash
# Sets up, once per environment, where the database backups go (NFR-DR-1, D-26, #92). The OWNER
# runs it, with their own Scaleway key and `gh` signed in:
#
#   infra/cluster/scw-backup-setup.sh staging|prod
#
# It creates what is missing of:
#   - the Scaleway project beekeepingit-backups-<env>, apart from the cluster's, with a versioned
#     bucket of the same name;
#   - the bucket's expiry: objects go after 7 days (staging) or 14 (prod), and their old versions as
#     many days later, so that what a leaked key overwrites can still be got back;
#   - an IAM application whose key may read and write that bucket, and NOT delete;
#   - a second one for the watch (backup-watch.yml), whose key may only list the bucket;
#   - the bucket's policy, which holds each of them to that and keeps everything for you;
#   - the GitHub environment secrets BACKUP_ACCESS_KEY and BACKUP_SECRET_KEY, from which
#     cluster-ops `up` makes the cluster's Secret;
#   - the GitHub environment `backup-watch`, which only `main` can use, with the watch's secrets and
#     the date each key ends.
# Both keys end after 400 days. Each is tried before it is stored, and deleted when it can do more
# than it should. No key is ever shown.
#
# Safe to run again: the expiry, the rights and the policy are set again, and no new key is made
# while both its secrets exist. To replace a key: delete one of its secrets, run this again, run
# cluster-ops `up` (the cluster's key), and only then delete the old key in the console.
#
# Needs scw, gh, curl, jq and openssl: in WSL, `mise exec -- infra/cluster/scw-backup-setup.sh <env>`.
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

env_name="${1:-}"
case "$env_name" in
  staging) days=7 gate=staging-gate ;;
  prod) days=14 gate=production-gate ;;
  *)
    echo "usage: $0 staging|prod" >&2
    exit 1
    ;;
esac
# This makes the real store: never another one.
unset BK_BACKUP_OVERRIDE
# shellcheck source=infra/cluster/scw-backup-common.sh
. "$script_dir/scw-backup-common.sh"
project="$backup_bucket"

# jq first: the version check reads with it.
for bin in jq scw gh curl openssl; do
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
app_id="$(application "$project" ObjectStorageObjectsRead ObjectStorageObjectsWrite ObjectStorageBucketsRead)"
watch_app_id="$(application "$project-watch" ObjectStorageObjectsRead)"

# 4. The bucket's policy. IAM cannot narrow a key to less than a whole project's objects, this can.
# What it does not name is refused.
jq -n --arg bucket "$backup_bucket" --arg cluster "$app_id" --arg watch "$watch_app_id" --arg owner "$owner_user" '
  def allow($sid; $who; $actions; $on):
    {Sid: $sid, Effect: "Allow", Principal: {SCW: $who}, Action: $actions, Resource: $on};
  [$bucket, $bucket + "/*"] as $all |
  {Version: "2023-04-17", Id: "database-backups", Statement: [
    allow("cluster"; "application_id:" + $cluster;
      ["s3:ListBucket", "s3:ListBucketMultipartUploads", "s3:GetObject", "s3:PutObject",
       "s3:ListMultipartUploadParts", "s3:AbortMultipartUpload"]; $all),
    allow("watch"; "application_id:" + $watch; "s3:ListBucket"; $bucket),
    allow("owner"; "user_id:" + $owner; "s3:*"; $all)]}' >"$work/policy.json"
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

# A key that can do too much, or one that was never tried, is not kept.
pending=""
drop_key() {
  if [ -n "$pending" ]; then
    scw iam api-key delete "$pending" >/dev/null ||
      echo "error: could not delete the new API key; delete it in the console (project '$project')" >&2
  fi
  rm -rf "$work"
}
trap drop_key EXIT

# new_key <application id> <description>: sets S3_ACCESS, S3_SECRET and key_ends.
new_key() {
  local key
  key="$(scw iam api-key create application-id="$1" default-project-id="$project_id" expires-at=+400d description="$2" -o json)"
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

# The cluster's: it must write and list, and must not delete.
if has_secrets "$gate_secrets" BACKUP_; then
  echo "the '$gate' environment already holds a backup key — keeping it"
else
  new_key "$app_id" "database backups of $env_name"
  probe="$backup_bucket/probe/$(openssl rand -hex 8)"
  if ! answers 200 PUT "$probe" "$work/probe"; then
    echo "error: the new key cannot write to '$backup_bucket' (HTTP $status)" >&2
    exit 1
  fi
  stored_backups probe/ >/dev/null
  status="$(s3_request DELETE "$probe")"
  if [ "$status" != 403 ]; then
    echo "error: the new key was not refused a delete (HTTP $status) — removing it" >&2
    exit 1
  fi
  echo "the new key can write and cannot delete"
  store_key "$gate" BACKUP_ "${upper}_CLUSTER_KEY_EXPIRES" "$gate_secrets"
fi

# The watch's: it must list, and must neither read nor write.
if has_secrets "$watch_secrets" "${upper}_WATCH_"; then
  echo "the '$watch_env' environment already holds a watch key of $env_name — keeping it"
else
  # Something for it to fail to read, written with your key.
  probe="$backup_bucket/probe/$(openssl rand -hex 8)"
  S3_ACCESS="$owner_access@$project_id" S3_SECRET="$owner_secret"
  if ! answers 200 PUT "$probe" "$work/probe"; then
    echo "error: your key cannot write to '$backup_bucket' (HTTP $status)" >&2
    exit 1
  fi
  new_key "$watch_app_id" "backup watch of $env_name"
  if ! answers 200 GET "$backup_bucket?list-type=2&max-keys=1"; then
    echo "error: the watch key cannot list '$backup_bucket' (HTTP $status)" >&2
    exit 1
  fi
  if ! answers 403 GET "$probe"; then
    echo "error: the watch key was not refused a read (HTTP $status) — removing it" >&2
    exit 1
  fi
  if ! answers 403 PUT "$probe" "$work/probe"; then
    echo "error: the watch key was not refused a write (HTTP $status) — removing it" >&2
    exit 1
  fi
  echo "the watch key can list and can neither read nor write"
  store_key "$watch_env" "${upper}_WATCH_" "${upper}_WATCH_KEY_EXPIRES" "$watch_secrets"
fi

cat <<EOF

Done. The cluster's key is in the '$gate' GitHub environment, the watch's in '$watch_env', and nowhere
else. Next: run cluster-ops \`up\` for $env_name, which installs the plugin and makes the cluster's
Secret. Backups stay off until gitops turns them on (docs/operations/backups.md).
EOF
