#!/usr/bin/env bash
# Behaviour of the cluster scripts around the database backups (NFR-DR-1, D-26, #92):
# scw-backup-setup.sh (project, bucket, expiry, the bucket policy, a key that cannot delete, a key
# that cannot read, the GitHub environment of the watch), the credentials Secret and
# the refusal to start empty over backups in scaleway-up.sh, the plugin in the prerequisites, and
# scw-backup-switch.sh.
#
# Offline: `scw`, `gh`, `curl`, `kubectl`, `helm` and `flux` are stubs that keep a tiny fake cloud
# in a temp dir and log their arguments. The scripts are COPIED there, so a developer's
# infra/cluster/.env is never loaded. `jq` and `yq` are the real ones.
#
# Run by `task repo:scaleway-backup` -> `task repo:lint`.
# Exit codes: 0 = the scripts behave, 1 = a case did not.
set -euo pipefail

repo_root="$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)"
for bin in jq yq openssl; do
  command -v "$bin" >/dev/null 2>&1 || {
    echo "✗ [scaleway-backup-test] '$bin' not found on PATH" >&2
    exit 1
  }
done

tmp="$(mktemp -d)"
trap 'rm -rf "${tmp}"' EXIT

mkdir -p "${tmp}/bin" "${tmp}/cluster" "${tmp}/home/.config/scw"
cp "${repo_root}"/infra/cluster/*.sh "${tmp}/cluster/"
: >"${tmp}/home/.config/scw/config.yaml"

owner_secret=owner-secret-value
key_secret=backup-secret-value
watch_secret=watch-secret-value

# --- the fake cloud ---------------------------------------------------------
# $FAKE/log          one line per call, with its arguments
# $FAKE/projects     project names      $FAKE/bucket-<name>  the bucket exists
# $FAKE/apps         application names  $FAKE/policy-<name>  an IAM policy's rules
# $FAKE/bucket-policy  the bucket's policy  $FAKE/branches    who may use `backup-watch`
# $FAKE/gh-<env>     `NAME=value` per GitHub environment secret, $FAKE/var-<env> per variable
# $FAKE/objects      one `bucket/key` per stored object
# $FAKE/cluster      the Kubernetes cluster exists
# $FAKE/database     the CNPG Cluster exists
# AUTHENTIK_DB=1     Authentik's own CNPG Cluster exists too

cat >"${tmp}/bin/scw" <<'STUB'
#!/usr/bin/env bash
set -euo pipefail
echo "scw $*" >>"$FAKE/log"
value() { # value <key> <args...>: the value of key=value
  local key="$1" arg
  shift
  for arg in "$@"; do case "$arg" in "$key="*) echo "${arg#*=}" ;; esac; done
}
named() { # named <file> <name>: the JSON list of the entries of that name, by substring as Scaleway
  { grep -F -- "$2" "$1" 2>/dev/null || true; } | jq -Rnc '[inputs | {id: ("id-" + .), name: .}]'
}
case "$*" in
  "config get access-key") echo SCWOWNER ;;
  "config get secret-key") echo owner-secret-value ;;
  "version -o json") echo "{\"version\":\"${SCW_VERSION:-2.69.0}\"}" ;;
  "account project list "*) named "$FAKE/projects" "$(value name "$@")" ;;
  "account project create "*)
    value name "$@" >>"$FAKE/projects"
    jq -nc --arg n "$(value name "$@")" '{id: ("id-" + $n), name: $n}' ;;
  "object bucket get "*) [ -e "$FAKE/bucket-$4" ] ;;
  "object bucket create "*)
    [ -z "${BUCKET_TAKEN:-}" ] || { echo "BucketAlreadyExists" >&2; exit 1; }
    : >"$FAKE/bucket-$4" ;;
  "object bucket update "*) [ -e "$FAKE/bucket-$4" ] ;;
  "iam application list "*) named "$FAKE/apps" "$(value name "$@")" ;;
  "iam application create "*)
    value name "$@" >>"$FAKE/apps"
    jq -nc --arg n "$(value name "$@")" '{id: ("id-" + $n), name: $n}' ;;
  "iam policy list "*)
    n="$(value policy-name "$@")"
    if [ -e "$FAKE/policy-$n" ]; then
      jq -nc --arg n "$n" '[{id: ("policy-" + $n), name: $n}]'
    else echo '[]'; fi ;;
  "iam policy create "*)
    [ -z "${IAM_REFUSED:-}" ] || { echo "permission denied" >&2; exit 1; }
    printf '%s\n' "$@" | grep '^rules\.' >"$FAKE/policy-$(value name "$@")"
    echo '{"id":"new"}' ;;
  "iam rule update "*)
    printf '%s\n' "$@" | grep '^rules\.' >"$FAKE/$4"
    echo '{"id":"new"}' ;;
  "iam api-key list -o json")
    if [ -n "${OWNER_IS_APPLICATION:-}" ]; then
      echo '[{"access_key":"SCWOWNER","application_id":"some-app"}]'
    else
      echo '[{"access_key":"SCWOTHER","user_id":"other"},{"access_key":"SCWOWNER","user_id":"owner-user-id"}]'
    fi ;;
  "iam api-key create "*)
    case "$(value application-id "$@")" in
      *-watch) echo '{"access_key":"SCWWATCH","secret_key":"watch-secret-value","expires_at":"2028-02-03T10:00:00Z"}' ;;
      *) echo '{"access_key":"SCWBACKUP","secret_key":"backup-secret-value","expires_at":"2028-02-03T10:00:00Z"}' ;;
    esac ;;
  "iam api-key delete "*) ;;
  "k8s cluster list "*) [ ! -e "$FAKE/cluster" ] || echo cluster-id ;;
  "k8s version list "*) echo 1.34.1 ;;
  "k8s cluster create "*) : >"$FAKE/cluster"; echo cluster-id ;;
  "k8s cluster wait "* | "k8s kubeconfig install "*) ;;
  "k8s pool list "*) echo pool-id ;;
  "k8s cluster delete "*) rm -f "$FAKE/cluster" ;;
  *) echo "unexpected: scw $*" >&2; exit 1 ;;
esac
STUB

# `gh secret set` reads the value from stdin.
cat >"${tmp}/bin/gh" <<'STUB'
#!/usr/bin/env bash
set -euo pipefail
echo "gh $*" >>"$FAKE/log"
env_name=""
args=("$@")
for i in "${!args[@]}"; do
  [ "${args[$i]}" != --env ] || env_name="${args[$((i + 1))]}"
done
[ -z "${GH_DOWN:-}" ] || { echo "gh: not signed in" >&2; exit 1; }
case "$1 $2" in
  "api -X")
    case "$3 $4" in
      "PUT repos/TiagoJVO/beekeepingit/environments/backup-watch") ;;
      "POST repos/TiagoJVO/beekeepingit/environments/backup-watch/deployment-branch-policies")
        for arg in "$@"; do case "$arg" in name=*) echo "${arg#name=}" >>"$FAKE/branches" ;; esac; done ;;
      *) echo "unexpected: gh $*" >&2; exit 1 ;;
    esac ;;
  "api repos/TiagoJVO/beekeepingit/environments/backup-watch/deployment-branch-policies")
    cat "$FAKE/branches" 2>/dev/null || true ;;
  "variable set")
    for i in "${!args[@]}"; do
      [ "${args[$i]}" != --body ] || echo "$3=${args[$((i + 1))]}" >>"$FAKE/var-$env_name"
    done ;;
  "secret list")
    cut -d= -f1 "$FAKE/gh-$env_name" 2>/dev/null || true ;;
  "secret delete")
    sed -i "/^$3=/d" "$FAKE/gh-$env_name" ;;
  "secret set")
    [ "$3" != "${FAIL_SECRET_SET:-}" ] || { echo "gh: HTTP 500" >&2; exit 1; }
    printf '%s=%s\n' "$3" "$(cat)" >>"$FAKE/gh-$env_name" ;;
  *) echo "unexpected: gh $*" >&2; exit 1 ;;
esac
STUB

# S3. The credentials come as a curl config on stdin, never as arguments.
cat >"${tmp}/bin/curl" <<'STUB'
#!/usr/bin/env bash
set -euo pipefail
method=GET url="" out=/dev/stdout body="" config=""
echo "curl $*" >>"$FAKE/argv"
while [ $# -gt 0 ]; do
  case "$1" in
    -X) method="$2"; shift ;;
    -o) out="$2"; shift ;;
    -K) config="$(cat)"; shift ;;
    --data-binary) body="${2#@}"; shift ;;
    -H | -w | --aws-sigv4) shift ;;
    http://* | https://*) url="$1" ;;
  esac
  shift
done
user="${config#*\"}" user="${user%%:*}"
echo "s3 $method $url as $user" >>"$FAKE/log"
[ -z "${S3_DOWN:-}" ] || { echo "curl: (6) Could not resolve host" >&2; exit 6; }
path="${url#https://s3.fr-par.scw.cloud/}" query=""
case "$path" in *\?*) query="${path#*\?}" path="${path%%\?*}" ;; esac
answer() { printf '%s' "$2" >"$out"; printf '%s' "$1"; }
case "$method $query" in
  "PUT lifecycle="*) cp "$body" "$FAKE/lifecycle"; answer 200 "" ;;
  "PUT policy="*)
    [ -z "${POLICY_REFUSED:-}" ] || { answer 400 "<Error><Code>MalformedPolicy</Code></Error>"; exit 0; }
    cp "$body" "$FAKE/bucket-policy"; answer 204 "" ;;
  "GET list-type=2"*)
    [ -z "${S3_REFUSED:-}" ] || { answer 403 "<Error><Code>AccessDenied</Code></Error>"; exit 0; }
    prefix="${query##*prefix=}" prefix="${prefix//%2F//}" count=0
    ! grep -q "^$path/$prefix" "$FAKE/objects" 2>/dev/null || count=1
    answer 200 "<ListBucketResult><KeyCount>$count</KeyCount></ListBucketResult>" ;;
  "GET ")
    case "$user" in
      SCWWATCH) if [ -n "${WATCH_CAN_READ:-}" ]; then answer 200 probe; else answer 403 ""; fi ;;
      *) answer 200 probe ;;
    esac ;;
  "PUT ")
    case "$user" in
      SCWWATCH) if [ -n "${WATCH_CAN_WRITE:-}" ]; then answer 200 ""; else answer 403 ""; fi; exit 0 ;;
      SCWOWNER*) echo "$path" >>"$FAKE/objects"; answer 200 ""; exit 0 ;;
    esac
    # A new policy takes a moment to reach Object Storage.
    left="$(cat "$FAKE/not-yet" 2>/dev/null || echo 0)"
    if [ "$left" -gt 0 ]; then echo $((left - 1)) >"$FAKE/not-yet"; answer 403 ""; else
      echo "$path" >>"$FAKE/objects"; answer 200 ""; fi ;;
  "DELETE ") if [ -n "${KEY_CAN_DELETE:-}" ]; then answer 204 ""; else answer 403 ""; fi ;;
  *) echo "unexpected: curl $method $url" >&2; exit 1 ;;
esac
STUB

cat >"${tmp}/bin/kubectl" <<'STUB'
#!/usr/bin/env bash
set -euo pipefail
echo "kubectl $*" >>"$FAKE/log"
b64() { printf %s "$1" | base64 | tr -d '\n'; }
case "$*" in
  "config current-context") echo fake-context ;;
  cluster-info) ;;
  "create namespace "* | *" create secret generic "*)
    # The values come through process substitution: keep what they held.
    for arg in "$@"; do
      case "$arg" in --from-file=ACCESS_*) f="${arg#--from-file=}"; echo "${f%%=*}=$(cat "${f#*=}")" >>"$FAKE/k8s-secret" ;; esac
    done
    echo "kind: fake" ;;
  *"apply -f -")
    applied="$(cat)"
    case "$applied" in *"kind: Backup"*) printf '%s\n' "$applied" >>"$FAKE/backup" ;; esac ;;
  "apply -f "*) echo "gitops applied" >>"$FAKE/log" ;;
  *" get clusters.postgresql.cnpg.io beekeepingit-postgres --ignore-not-found -o name")
    [ ! -e "$FAKE/database" ] || echo cluster.postgresql.cnpg.io/beekeepingit-postgres ;;
  *" get clusters.postgresql.cnpg.io beekeepingit-postgres -o jsonpath="*) printf %s "${SERVER_NAME:-}" ;;
  *" get clusters.postgresql.cnpg.io authentik-db --ignore-not-found -o name")
    [ -z "${AUTHENTIK_DB:-}" ] || echo cluster.postgresql.cnpg.io/authentik-db ;;
  *" get clusters.postgresql.cnpg.io authentik-db -o jsonpath="*) printf %s "${AUTHENTIK_SERVER_NAME:-}" ;;
  *" get secret beekeepingit-backup-credentials "*)
    [ -z "${NO_SECRET:-}" ] || { echo "Error from server (NotFound)" >&2; exit 1; }
    case "$*" in
      *ACCESS_KEY_ID*) b64 SCWBACKUP ;;
      *ACCESS_SECRET_KEY*) b64 backup-secret-value ;;
    esac ;;
  "-n cnpg-system rollout status deployment/plugin-barman-cloud "*) [ -z "${NO_PLUGIN:-}" ] ;;
  *" get pvc "*cnpg.io/cluster=authentik-db*) printf %s "${AUTHENTIK_VOLUME:-10Gi}" ;;
  *" get pvc "*) printf %s "${VOLUME:-10Gi}" ;;
  *" get pod "*initContainers*) printf %s "${SIDECARS:-bootstrap-controller plugin-barman-cloud}" ;;
  *" wait --for=condition=Ready "*) ;;
  *" get backups.postgresql.cnpg.io "*status.phase*) printf %s "${BACKUP_PHASE:-completed}" ;;
  *" get backups.postgresql.cnpg.io "*status.error*) printf %s "no space left" ;;
  *" get secret beekeepingit-authentik-"*"-o jsonpath="*) ;;
  *" get helmrelease beekeepingit "*) ;;
  *" exec deploy/authentik-worker "*BKI_BLUEPRINT*) echo "BKI_BLUEPRINT=successful" ;;
  *) echo "unexpected: kubectl $*" >&2; exit 1 ;;
esac
STUB

# shellcheck disable=SC2016 # expanded by the stub
printf '#!/usr/bin/env bash\necho "helm $*" >>"$FAKE/log"\n' >"${tmp}/bin/helm"
printf '#!/usr/bin/env bash\n' >"${tmp}/bin/flux"
# The cases share a cluster name; the real lock would run them one by one.
printf '#!/usr/bin/env bash\n' >"${tmp}/bin/flock"
chmod +x "${tmp}"/bin/*

# --- harness ----------------------------------------------------------------
failures=0
cases=0
name=""

fail() {
  printf '✗ [scaleway-backup-test] %s: %s\n' "${name}" "$1" >&2
  failures=$((failures + 1))
}

scenario() {
  name="$1"
  cases=$((cases + 1))
  FAKE="$(mktemp -d "${tmp}/fake.XXXXXX")"
  : >"${FAKE}/log"
  : >"${FAKE}/argv"
  : >"${FAKE}/objects"
}

# run <want: ok|fail> <script> [VAR=value ...] [-- script arguments]
run() {
  local want="$1" script="$2" got=ok
  shift 2
  local vars=()
  while [ $# -gt 0 ] && [ "$1" != -- ]; do
    vars+=("$1")
    shift
  done
  [ $# -eq 0 ] || shift
  env -i PATH="${tmp}/bin:${PATH}" HOME="${tmp}/home" FAKE="${FAKE}" \
    SCW_K8S_CLUSTER_NAME=backup-test BK_BLUEPRINT_WAIT_SECONDS=0 \
    BK_BACKUP_POLL_SECONDS=0 BK_BACKUP_WAIT_SECONDS=5 \
    "${vars[@]}" bash "${tmp}/cluster/${script}" "$@" >"${FAKE}/out" 2>&1 || got=fail
  if [ "${got}" != "${want}" ]; then
    fail "${script} ended '${got}', expected '${want}'; output was:"
    sed 's/^/    /' "${FAKE}/out" >&2
  fi
  local secret
  for secret in "$owner_secret" "$key_secret" "$watch_secret"; do
    if grep -qF "$secret" "${FAKE}/out"; then fail "a secret key was printed"; fi
    if grep -qF "$secret" "${FAKE}/log" "${FAKE}/argv"; then fail "a secret key was passed as an argument"; fi
  done
}
called() { grep -qF -- "$1" "${FAKE}/log" || fail "expected a call with '$1'"; }
not_called() { if grep -qF -- "$1" "${FAKE}/log"; then fail "unexpected call with '$1'"; fi; }
says() { grep -qiF -- "$1" "${FAKE}/out" || fail "output does not mention '$1'"; }
has() { grep -qF -- "$2" "$1" 2>/dev/null || fail "$(basename "$1") does not hold '$2'"; }

# --- the setup script -------------------------------------------------------
setup() { # setup <want> <env> [VAR=value ...]
  local want="$1" environment="$2"
  shift 2
  run "$want" scw-backup-setup.sh "$@" -- "$environment"
}
# rule <who> <jq filter>: the statement of the bucket policy for that principal, filtered.
rule() {
  jq -c --arg who "$1" ".Statement[] | select(.Principal.SCW == \$who) | $2" "${FAKE}/bucket-policy"
}
cluster_app=application_id:id-beekeepingit-backups-staging
watch_app=application_id:id-beekeepingit-backups-staging-watch

scenario "setup for staging creates everything, and the key goes to the gate environment"
setup ok staging
called "account project create name=beekeepingit-backups-staging"
called "object bucket create beekeepingit-backups-staging project-id=id-beekeepingit-backups-staging region=fr-par enable-versioning=true"
called "s3 PUT https://s3.fr-par.scw.cloud/beekeepingit-backups-staging?lifecycle= as SCWOWNER@id-beekeepingit-backups-staging"
has "${FAKE}/lifecycle" "<Expiration><Days>7</Days></Expiration>"
has "${FAKE}/lifecycle" "<NoncurrentVersionExpiration><NoncurrentDays>7</NoncurrentDays></NoncurrentVersionExpiration>"
has "${FAKE}/lifecycle" "<AbortIncompleteMultipartUpload>"
policy="${FAKE}/policy-beekeepingit-backups-staging"
has "$policy" "rules.0.project-ids.0=id-beekeepingit-backups-staging"
for set_name in ObjectStorageObjectsRead ObjectStorageObjectsWrite ObjectStorageBucketsRead; do
  has "$policy" "$set_name"
done
[ "$(grep -c permission-set-names "$policy")" = 3 ] || fail "the key got more than three permission sets"
called "default-project-id=id-beekeepingit-backups-staging"
called "s3 DELETE https://s3.fr-par.scw.cloud/beekeepingit-backups-staging/probe/"
has "${FAKE}/gh-staging-gate" "BACKUP_ACCESS_KEY=SCWBACKUP"
has "${FAKE}/gh-staging-gate" "BACKUP_SECRET_KEY=${key_secret}"
has "${FAKE}/var-backup-watch" "STAGING_CLUSTER_KEY_EXPIRES=2028-02-03"

scenario "setup also makes the watch: a key that only lists, in an environment only main can use"
setup ok staging
watch_policy="${FAKE}/policy-beekeepingit-backups-staging-watch"
has "$watch_policy" "rules.0.permission-set-names.0=ObjectStorageObjectsRead"
[ "$(grep -c permission-set-names "$watch_policy")" = 1 ] || fail "the watch got more than one permission set"
[ "$(grep -c "api-key create .*expires-at=+400d" "${FAKE}/log")" = 2 ] || fail "both keys must end in 400 days"
called "gh api -X PUT repos/TiagoJVO/beekeepingit/environments/backup-watch -F deployment_branch_policy[protected_branches]=false -F deployment_branch_policy[custom_branch_policies]=true"
called "deployment-branch-policies -f name=main -f type=branch"
has "${FAKE}/gh-backup-watch" "STAGING_WATCH_ACCESS_KEY=SCWWATCH"
has "${FAKE}/gh-backup-watch" "STAGING_WATCH_SECRET_KEY=${watch_secret}"
has "${FAKE}/var-backup-watch" "STAGING_WATCH_KEY_EXPIRES=2028-02-03"
# The branch rule is there before the environment holds a key.
rule_at="$(grep -n "name=main" "${FAKE}/log" | cut -d: -f1 | head -1)"
key_at="$(grep -n "secret set STAGING_WATCH" "${FAKE}/log" | cut -d: -f1 | head -1)"
[ "${rule_at:-999}" -lt "${key_at:-0}" ] || fail "a key was stored before the branch rule"
# It was tried: it lists, and neither reads nor writes.
called "s3 GET https://s3.fr-par.scw.cloud/beekeepingit-backups-staging?list-type=2&max-keys=1 as SCWWATCH"
called "s3 GET https://s3.fr-par.scw.cloud/beekeepingit-backups-staging/probe/"
grep -q "s3 PUT .*/probe/.* as SCWWATCH" "${FAKE}/log" || fail "the watch key was not tried with a write"

scenario "the bucket policy: the cluster cannot delete, the watch only lists, the owner keeps all"
setup ok staging
[ "$(jq -r .Version "${FAKE}/bucket-policy")" = 2023-04-17 ] || fail "wrong policy version"
[ "$(jq '.Statement | length' "${FAKE}/bucket-policy")" = 3 ] || fail "expected three statements"
[ "$(rule "$cluster_app" '.Action | sort')" = '["s3:AbortMultipartUpload","s3:GetObject","s3:ListBucket","s3:ListBucketMultipartUploads","s3:ListMultipartUploadParts","s3:PutObject"]' ] ||
  fail "the cluster's actions are '$(rule "$cluster_app" .Action)'"
[ "$(rule "$watch_app" '[.Action, .Resource]')" = '["s3:ListBucket","beekeepingit-backups-staging"]' ] ||
  fail "the watch is '$(rule "$watch_app" .)'"
[ "$(rule user_id:owner-user-id '[.Action, .Resource]')" = '["s3:*",["beekeepingit-backups-staging","beekeepingit-backups-staging/*"]]' ] ||
  fail "the owner is '$(rule user_id:owner-user-id .)'"

scenario "setup for prod keeps 14 days and uses the production gate"
setup ok prod
has "${FAKE}/lifecycle" "<Expiration><Days>14</Days></Expiration>"
has "${FAKE}/lifecycle" "<NoncurrentDays>14</NoncurrentDays>"
has "${FAKE}/gh-production-gate" "BACKUP_SECRET_KEY=${key_secret}"
has "${FAKE}/gh-backup-watch" "PROD_WATCH_SECRET_KEY=${watch_secret}"
has "${FAKE}/var-backup-watch" "PROD_CLUSTER_KEY_EXPIRES=2028-02-03"
called "object bucket create beekeepingit-backups-prod "

scenario "a second run creates nothing, sets the expiry and rights again"
setup ok staging
: >"${FAKE}/log"
setup ok staging
not_called "project create"
not_called "bucket create"
not_called "application create"
not_called "policy create"
not_called "api-key create"
not_called "gh secret set"
not_called "gh variable set"
not_called "-f name=main"
called "?lifecycle="
called "?policy="
called "iam rule update policy-beekeepingit-backups-staging "
called "iam rule update policy-beekeepingit-backups-staging-watch "

scenario "one of the two secrets missing makes a new key"
echo "BACKUP_ACCESS_KEY=old" >"${FAKE}/gh-staging-gate"
echo "STAGING_WATCH_ACCESS_KEY=old" >"${FAKE}/gh-backup-watch"
setup ok staging
[ "$(grep -c "api-key create" "${FAKE}/log")" = 2 ] || fail "expected two new keys"

scenario "a secret that cannot be stored leaves no pair for the next run to keep"
echo "BACKUP_SECRET_KEY=old" >"${FAKE}/gh-staging-gate"
setup fail staging FAIL_SECRET_SET=BACKUP_SECRET_KEY
called "iam api-key delete SCWBACKUP"
if grep -q BACKUP_SECRET_KEY "${FAKE}/gh-staging-gate"; then fail "the old secret was left beside the new one"; fi
setup ok staging
has "${FAKE}/gh-staging-gate" "BACKUP_SECRET_KEY=${key_secret}"

scenario "a key that can delete is removed and never stored"
setup fail staging KEY_CAN_DELETE=1
called "iam api-key delete SCWBACKUP"
[ ! -e "${FAKE}/gh-staging-gate" ] || fail "the key was stored"

for can in WATCH_CAN_READ=1 WATCH_CAN_WRITE=1; do
  scenario "a watch key that can do too much is removed and never stored: $can"
  setup fail staging "$can"
  called "iam api-key delete SCWWATCH"
  not_called "iam api-key delete SCWBACKUP"
  [ ! -e "${FAKE}/gh-backup-watch" ] || fail "the watch key was stored"
done

scenario "a policy that takes a moment is waited for"
echo 2 >"${FAKE}/not-yet"
setup ok staging
has "${FAKE}/gh-staging-gate" "BACKUP_ACCESS_KEY=SCWBACKUP"

scenario "rights that cannot be set stop the setup"
setup fail staging IAM_REFUSED=1
not_called "?policy="
not_called "api-key create"

scenario "a bucket policy that is refused stops the setup before a key exists"
setup fail staging POLICY_REFUSED=1
not_called "api-key create"

scenario "an environment that another branch can use gets no key"
echo other >"${FAKE}/branches"
setup fail staging
not_called "api-key create"
says "other than main"

scenario "an owner's key that is an application's stops before anything is made"
setup fail staging OWNER_IS_APPLICATION=1
not_called "create"

for stops in BUCKET_TAKEN=1 GH_DOWN=1 SCW_VERSION=2.30.0; do
  scenario "setup stops before a key is made: $stops"
  setup fail staging "$stops"
  not_called "api-key create"
done

# --- bring-up ----------------------------------------------------------------
keys=(BACKUP_ACCESS_KEY=SCWBACKUP "BACKUP_SECRET_KEY=${key_secret}")

# gitops <enabled> <folder> [restore from]: the checkout bring-up reads.
gitops() {
  mkdir -p "${FAKE}/gitops/apps/staging" "${FAKE}/gitops/clusters/staging"
  {
    printf 'kind: HelmRelease\nspec:\n  values:\n    global:\n      environment: staging\n'
    if [ "$1" != absent ]; then
      printf '      backups:\n        enabled: %s\n        folder: "%s"\n' "$1" "$2"
      [ -z "${3:-}" ] || printf '        restore:\n          from: "%s"\n          targetTime: "2026-01-02T03:04:05Z"\n' "$3"
    fi
  } >"${FAKE}/gitops/apps/staging/beekeepingit-helmrelease.yaml"
}
up() { # up <want> [VAR=value ...]
  local want="$1"
  shift
  run "$want" scaleway-up.sh BEEKEEPINGIT_GITOPS_DIR="${FAKE}/gitops" "$@"
}
started() { called "gitops applied"; }
refused() {
  not_called "gitops applied"
  says "backups"
}
stored() { echo "beekeepingit-backups-staging/staging/${2:-app}/$1/base/x" >>"${FAKE}/objects"; }

scenario "without a key bring-up installs nothing for backups, and says it cannot see any"
gitops absent 1
up ok
started
not_called "beekeepingit-backup-credentials"
not_called "s3 "
not_called "plugin-barman-cloud"
says "stored backups cannot be seen"

scenario "the credentials become the Secret the chart reads"
gitops false 1
up ok "${keys[@]}"
started
called "create secret generic beekeepingit-backup-credentials"
has "${FAKE}/k8s-secret" "ACCESS_KEY_ID=SCWBACKUP"
has "${FAKE}/k8s-secret" "ACCESS_SECRET_KEY=${key_secret}"

scenario "one credential without the other is an error"
gitops false 1
up fail BACKUP_ACCESS_KEY=SCWBACKUP

scenario "backups on and no restore: no new cluster without confirmation"
gitops true 1
up fail "${keys[@]}"
refused
not_called "k8s cluster create"

scenario "a confirmed empty start in an unused folder goes ahead"
gitops true 2
stored 1
up ok "${keys[@]}" BK_START_EMPTY=backup-test
started

scenario "a used folder is refused even when confirmed"
gitops true 1
stored 1
up fail "${keys[@]}" BK_START_EMPTY=backup-test
refused
says "folder"

scenario "a folder that Authentik's database has used is refused too"
gitops true 1
stored 1 authentik
up fail "${keys[@]}" BK_START_EMPTY=backup-test
not_called "k8s cluster create"
says "folder"

scenario "backups of Authentik's database alone need the confirmation too"
gitops false 1
stored 1 authentik
up fail "${keys[@]}"
not_called "k8s cluster create"
says "start empty"

scenario "backups switched off, but some are stored: confirmation needed"
gitops false 1
stored 1
up fail "${keys[@]}"
not_called "k8s cluster create"
says "start empty"

scenario "a restore into an unused folder needs no confirmation"
gitops true 2 1
stored 1
up ok "${keys[@]}"
started

scenario "a restore into a used folder is refused"
gitops true 2 1
stored 1
stored 2
up fail "${keys[@]}"
not_called "k8s cluster create"

scenario "backups on and no key to look with is refused"
gitops true 1
up fail BK_START_EMPTY=backup-test
not_called "k8s cluster create"
says "BACKUP_ACCESS_KEY"

scenario "a store that cannot be asked is not an empty store"
gitops false 1
up fail "${keys[@]}" S3_DOWN=1
not_called "k8s cluster create"

scenario "a gitops checkout without the release is refused"
mkdir -p "${FAKE}/gitops/apps" "${FAKE}/gitops/clusters/staging"
up fail
not_called "k8s cluster create"

scenario "a running database is not held back"
gitops true 1
: >"${FAKE}/cluster"
: >"${FAKE}/database"
stored 1
up ok "${keys[@]}"
started

scenario "a store that does not answer does not hold a running database back"
gitops false 1
: >"${FAKE}/cluster"
: >"${FAKE}/database"
up ok "${keys[@]}" S3_DOWN=1
started

scenario "a cluster left without its database, and a store that does not answer"
gitops false 1
: >"${FAKE}/cluster"
up fail "${keys[@]}" S3_DOWN=1
refused

scenario "a cluster left without its database is a rebuild too"
gitops true 1
: >"${FAKE}/cluster"
up fail "${keys[@]}"
refused

scenario "without a GitOps bootstrap nothing is deployed, so nothing is asked"
gitops true 1
up ok SKIP_GITOPS_BOOTSTRAP=1

scenario "with a key the plugin is installed after cert-manager, at the version the drill tests"
gitops false 1
up ok "${keys[@]}"
pinned="$(sed -n 's/^ *BARMAN_PLUGIN_CHART_VERSION: *"\(.*\)"/\1/p' "${repo_root}/.github/workflows/backup-drill.yml")"
called "plugin-barman-cloud oci://ghcr.io/cloudnative-pg/charts/plugin-barman-cloud --version ${pinned} --namespace cnpg-system"
certs="$(grep -n "upgrade --install cert-manager" "${FAKE}/log" | cut -d: -f1 | head -1)"
plugin="$(grep -n "upgrade --install plugin-barman-cloud" "${FAKE}/log" | cut -d: -f1 | head -1)"
[ "${certs:-0}" -lt "${plugin:-0}" ] || fail "the plugin was installed before cert-manager"
# --- switching on ------------------------------------------------------------
switch() { # switch <want> [VAR=value ...] -- <arguments>
  local want="$1"
  shift
  run "$want" scw-backup-switch.sh "$@"
}

scenario "check passes on a new folder, a ready plugin and a large enough volume"
switch ok -- staging check 1
called "-n beekeepingit-staging get secret beekeepingit-backup-credentials"
says "ok"

scenario "check refuses a folder that has objects"
stored 3
switch fail -- staging check 3
says "used"

scenario "check refuses a small volume"
switch fail VOLUME=1Gi -- staging check 1
says "10Gi"

scenario "check refuses a folder that Authentik's database has used"
stored 3 authentik
switch fail AUTHENTIK_DB=1 -- staging check 3
says "used"

scenario "check refuses a small volume of Authentik's database"
switch fail AUTHENTIK_DB=1 AUTHENTIK_VOLUME=1Gi -- staging check 1
says "authentik-db"

scenario "check passes with both databases"
switch ok AUTHENTIK_DB=1 -- staging check 1
called "get pvc -l cnpg.io/cluster=authentik-db"

for refused in NO_SECRET=1 NO_PLUGIN=1 S3_DOWN=1; do
  scenario "check refuses: $refused"
  switch fail "$refused" -- staging check 1
done

scenario "check refuses a folder name the chart would refuse"
switch fail -- staging check "A/b"

scenario "first-backup takes one and waits for it"
switch ok SERVER_NAME=2 -- staging first-backup
has "${FAKE}/backup" "name: beekeepingit-postgres-first-2-"
has "${FAKE}/backup" "method: plugin"

scenario "first-backup takes one of each database"
switch ok AUTHENTIK_DB=1 SERVER_NAME=2 AUTHENTIK_SERVER_NAME=2 -- staging first-backup
has "${FAKE}/backup" "name: beekeepingit-postgres-first-2-"
has "${FAKE}/backup" "name: authentik-db-first-2-"
has "${FAKE}/backup" "cluster: { name: authentik-db }"

scenario "first-backup takes none while Authentik's database has no backups on"
switch fail AUTHENTIK_DB=1 SERVER_NAME=2 -- staging first-backup
says "not on"
[ ! -e "${FAKE}/backup" ] || fail "a backup was taken"

scenario "first-backup reports a failed backup"
switch fail SERVER_NAME=2 BACKUP_PHASE=failed -- staging first-backup
says "no space left"

scenario "first-backup waits for the sidecar, and gives up without it"
switch fail SERVER_NAME=2 SIDECARS=bootstrap-controller BK_BACKUP_WAIT_SECONDS=1 -- staging first-backup
[ ! -e "${FAKE}/backup" ] || fail "a backup was taken without the sidecar"

scenario "first-backup needs backups to be on"
switch fail -- staging first-backup
says "not on"

# --- the store's address ------------------------------------------------------
# What the drill overrides, and only when it says so.
cat >"${tmp}/cluster/where.sh" <<'SH'
env_name=staging
. "$(dirname "$0")/scw-backup-common.sh"
echo "$backup_endpoint $backup_bucket $backup_env_path"
S3_ACCESS=a S3_SECRET=b
stored_in 1/
SH
elsewhere=(BK_BACKUP_ENDPOINT=http://store.test BK_BACKUP_BUCKET=drill BK_BACKUP_ENV_PATH=dev)

scenario "the store's address is not taken from the environment by accident"
run ok where.sh "${elsewhere[@]}"
says "https://s3.fr-par.scw.cloud beekeepingit-backups-staging staging"
not_called "store.test"

scenario "the drill overrides the store's address"
run ok where.sh BK_BACKUP_OVERRIDE=1 "${elsewhere[@]}"
says "http://store.test drill dev"
called "s3 GET http://store.test/drill?list-type=2&max-keys=1&prefix=dev%2Fapp%2F1%2F "

scenario "the setup never takes another address"
setup ok staging BK_BACKUP_OVERRIDE=1 "${elsewhere[@]}"
not_called "store.test"

if [ "${failures}" -gt 0 ]; then
  printf '✗ [scaleway-backup-test] %s checks failed (%s cases)\n' "${failures}" "${cases}" >&2
  exit 1
fi
echo "✓ [scaleway-backup-test] ${cases} cases passed"
