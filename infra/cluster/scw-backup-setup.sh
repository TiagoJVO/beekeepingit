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
#   - an IAM application whose key may read and write that bucket, and NOT delete, which it tries;
#   - the GitHub environment secrets BACKUP_ACCESS_KEY and BACKUP_SECRET_KEY, from which
#     cluster-ops `up` makes the cluster's Secret. The key is never shown.
#
# Safe to run again: the expiry and the rights are set again, and no new key is made while both
# secrets exist. To replace the key: delete one secret, run this again, run cluster-ops `up`, and only
# then delete the old key in the console.
#
# Needs scw, gh, curl, jq and openssl: in WSL, `mise exec -- infra/cluster/scw-backup-setup.sh <env>`.
# The owner's key is SCW_ACCESS_KEY/SCW_SECRET_KEY, or else the `scw init` profile. infra/cluster/.env
# is deliberately not read: the key kept there is the cluster's.
set -euo pipefail

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo=TiagoJVO/beekeepingit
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

# 3. Who the cluster is, and what it may do there.
app_id="$(scw iam application list name="$project" -o json | id_of "$project")"
if [ -z "$app_id" ]; then
  echo "creating the IAM application '$project'"
  app_id="$(scw iam application create name="$project" -o json | jq -er .id)"
fi
rules=(
  "rules.0.project-ids.0=$project_id"
  rules.0.permission-set-names.0=ObjectStorageObjectsRead
  rules.0.permission-set-names.1=ObjectStorageObjectsWrite
  rules.0.permission-set-names.2=ObjectStorageBucketsRead
)
policy_id="$(scw iam policy list policy-name="$project" -o json | jq -r --arg name "$project" 'map(select(.name == $name)) | .[0].id // empty')"
if [ -z "$policy_id" ]; then
  scw iam policy create name="$project" application-id="$app_id" "${rules[@]}" -o json >/dev/null
else
  scw iam rule update "$policy_id" "${rules[@]}" -o json >/dev/null
fi

# 4. The key. Assigned first, so that a `gh` that fails stops here, before a key exists.
secrets="$(gh secret list --env "$gate" --repo "$repo" --json name --jq '.[].name')"
if grep -qx BACKUP_ACCESS_KEY <<<"$secrets" && grep -qx BACKUP_SECRET_KEY <<<"$secrets"; then
  echo "the '$gate' environment already holds a backup key — keeping it"
  exit 0
fi
key="$(scw iam api-key create application-id="$app_id" default-project-id="$project_id" description="database backups of $env_name" -o json)"
S3_ACCESS="$(jq -er .access_key <<<"$key")"
S3_SECRET="$(jq -er .secret_key <<<"$key")"
unset key

# A key that could delete, or one that was never tried, is not kept.
stored=""
drop_key() {
  if [ -z "$stored" ]; then
    scw iam api-key delete "$S3_ACCESS" >/dev/null ||
      echo "error: could not delete the new API key; delete it in the console (application '$project')" >&2
  fi
  rm -rf "$work"
}
trap drop_key EXIT

# Try it: it must write and list, and must not delete. A new policy can take 5 minutes to apply.
probe="$backup_bucket/probe/$(openssl rand -hex 8)"
echo probe >"$work/probe"
attempts=0
until status="$(s3_request PUT "$probe" "$work/probe")" && [ "$status" = 200 ]; do
  attempts=$((attempts + 1))
  if [ "$attempts" -ge 40 ]; then
    echo "error: the new key cannot write to '$backup_bucket' (HTTP $status)" >&2
    exit 1
  fi
  sleep "${BK_BACKUP_POLL_SECONDS:-10}"
done
stored_backups probe/ >/dev/null
status="$(s3_request DELETE "$probe")"
if [ "$status" != 403 ]; then
  echo "error: the new key was not refused a delete (HTTP $status) — removing it" >&2
  exit 1
fi
echo "the new key can write and cannot delete"

printf %s "$S3_ACCESS" | gh secret set BACKUP_ACCESS_KEY --env "$gate" --repo "$repo"
printf %s "$S3_SECRET" | gh secret set BACKUP_SECRET_KEY --env "$gate" --repo "$repo"
stored=1

cat <<EOF

Done. The key is in the '$gate' GitHub environment and nowhere else.
Next: run cluster-ops \`up\` for $env_name, which installs the plugin and makes the cluster's Secret. Backups stay off until
gitops turns them on (docs/operations/backups.md).
EOF
