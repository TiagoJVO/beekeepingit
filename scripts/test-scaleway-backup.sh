#!/usr/bin/env bash
# Behaviour of the cluster scripts around the database backups (NFR-DR-1, D-26, #92):
# scw-backup-setup.sh (project, bucket, expiry, the bucket policy, a key that cannot delete, a key
# that cannot read, the GitHub environment of the watch), the credentials Secret and
# the refusal to start empty over backups in scaleway-up.sh, the plugin in the prerequisites, and
# scw-backup-switch.sh, with its restore commands. What the commands that bring organizations back do
# inside a database is backup-drill.yml's to prove.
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
# $FAKE/objects      one `bucket/key [size] [last modified]` per stored object
# $FAKE/body/<bucket/key>  what an object holds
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
  "k8s pool update "*) ;;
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
    param() { tr '&' '\n' <<<"$query" | sed -n "s/^$1=//p" | sed 's|%2F|/|g'; }
    max="$(param max-keys)" max="${max:-${FAKE_PAGE:-1000}}"
    found="$(LC_ALL=C sort "$FAKE/objects" | LC_ALL=C awk -v p="$path/$(param prefix)" -v a="$path/$(param start-after)" 'index($1, p) == 1 && $1 > a')"
    total="$(grep -c . <<<"$found" || true)" count=0 xml=""
    while read -r key size modified; do
      [ -n "$key" ] && [ "$count" -lt "$max" ] || break
      xml+="<Contents><Key>${key#"$path"/}</Key><LastModified>${modified:-2026-01-01T00:00:00.000Z}</LastModified><Size>${size:-1}</Size></Contents>"
      count=$((count + 1))
    done <<<"$found"
    truncated=false
    [ "$total" -le "$count" ] || truncated=true
    answer 200 "<ListBucketResult><KeyCount>$count</KeyCount><IsTruncated>$truncated</IsTruncated>$xml</ListBucketResult>" ;;
  "GET ")
    if [ "$user" = SCWWATCH ]; then
      if [ -n "${WATCH_CAN_READ:-}" ]; then answer 200 probe; else answer 403 ""; fi
    elif [ -e "$FAKE/body/$path" ]; then
      answer 200 "$(cat "$FAKE/body/$path")"
    elif grep -qxF "$path" "$FAKE/objects"; then
      answer 200 probe
    else
      answer 404 ""
    fi ;;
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
  "config current-context") echo "${CONTEXT:-fake-context}" ;;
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
  "get nodes --no-headers") echo "node-1 Ready" ;;
  "get nodes -o name") echo node/node-1 ;;
  "uncordon "*) ;;
  *" rollout status deployment/organizations "* | *" rollout status deployment/beekeepingit-powersync "*) [ -z "${NOT_READY:-}" ] ;;
  *" get cronjob organization-purge -o "* | *" get cronjob beekeepingit-powersync-compact -o "*)
    [ -z "${NO_CRONJOBS:-}" ] || exit 1
    printf %s "${CRON_SUSPEND-false}" ;;
  *" create job "*) [ -z "${JOB_FAILS:-}" ] ;;
  *" get clusters.postgresql.cnpg.io beekeepingit-postgres authentik-db --ignore-not-found -o name")
    printf %s "${LEFT_CLUSTERS:-}" ;;
  *" get pods,pvc -l cnpg.io/cluster in (beekeepingit-postgres,authentik-db) -o name") printf %s "${LEFT_PODS:-}" ;;
  *" get helmrelease beekeepingit -o jsonpath={.spec.suspend}") printf %s "${SUSPENDED-true}" ;;
  *" get helmrelease beekeepingit -o jsonpath="*restore*) printf %s "${RELEASE_VALUES:-}" ;;
  *" get clusters.postgresql.cnpg.io "*conditions*) printf %s "${READY:-True}" ;;
  *" get clusters.postgresql.cnpg.io "*externalClusters*) printf %s "${RESTORE_FROM-1}" ;;
  *" get clusters.postgresql.cnpg.io "*creationTimestamp*) printf %s "${CREATED:-2026-01-02T03:30:00Z}" ;;
  *" get clusters.postgresql.cnpg.io "*recoveryTarget*) printf %s 2026-01-02T03:04:05Z ;;
  # APP_PODS: "name phase", one a line; APP_JOBS: "job/name [condition]".
  *" get pods -l app.kubernetes.io/part-of=beekeepingit,"*)
    while read -r pod phase; do
      [ -n "$pod" ] || continue
      [[ "$*" != *"status.phase!=${phase:-Running}"* ]] || continue
      echo "$pod"
    done <<<"${APP_PODS:-}" ;;
  *" get jobs -l app.kubernetes.io/part-of=beekeepingit,"*) printf %s "${APP_JOBS:-}" ;;
  *" get jobs -l cnpg.io/cluster=beekeepingit-postgres "*) printf %s "${RECOVERY_JOBS:-}" ;;
  *" get jobs -l cnpg.io/cluster=authentik-db "*) ;;
  *" get clusters.postgresql.cnpg.io "*status.phase*) printf %s "${CLUSTER_PHASE:-Setting up primary}" ;;
  *" get cronjobs -l app.kubernetes.io/part-of=beekeepingit,"*) printf '%s\n' cronjob.batch/organization-purge cronjob.batch/beekeepingit-powersync-compact ;;
  *" patch cronjob.batch/"*) ;;
  *" scale deployment -l app.kubernetes.io/part-of=beekeepingit,"* | *" delete deployment -l app.kubernetes.io/part-of=beekeepingit,"*) ;;
  *" exec beekeepingit-postgres-1 -c postgres -- rm -rf "*) [ -z "${RM_FAILS:-}" ] ;;
  *" exec beekeepingit-postgres-1 -c postgres -- sh -c "*) ;;
  *" exec -i beekeepingit-postgres-1 -c postgres -- sh -c "*) cat >/dev/null ;;
  *" exec -i "*" psql "*)
    input="$(cat)"
    echo "-- $*" >>"$FAKE/sql"
    printf '%s\n' "$input" >>"$FAKE/sql"
    if [ -n "${PSQL_FAIL:-}" ] && grep -qF -- "$PSQL_FAIL" <<<"$* $input"; then
      echo "psql: error: it does not answer" >&2
      exit 2
    fi
    case "$*" in
      *to_regclass*) echo "${HAS_TABLE-t}" ;;
      *pg_ls_archive_statusdir*) echo "${WAITING_WAL-0}" ;;
      *last_archived_wal*) echo "${LAST_WAL-000000010000000000000005}" ;;
    esac
    # `save` names each file before the rows that go into it.
    sed -n 's/^\\echo \(beekeepingit-save .*\)/\1/p' <<<"$input" ;;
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
  # replace-certificates.sh, `site`: one site certificate, its issuer and its Secret.
  *" get certificate beekeepingit-gateway-tls -o jsonpath="*issuerRef*) printf %s letsencrypt-prod ;;
  *" get certificate beekeepingit-gateway-tls -o jsonpath="*dnsNames*) printf %s site.test ;;
  *" get certificate beekeepingit-gateway-tls -o jsonpath="*secretName*) printf %s site-tls ;;
  "get clusterissuer letsencrypt-prod -o jsonpath="*privateKeySecretRef*) printf %s account-key ;;
  "get clusterissuer letsencrypt-prod -o jsonpath="*status.acme.uri*) printf %s "${ACCOUNT_URI:-https://acme.test/acct/old}" ;;
  "get clusterissuer letsencrypt-prod -o jsonpath="*Ready*) printf %s True ;;
  "get clusterissuer letsencrypt-prod -o jsonpath="*) printf %s https://acme.test/x ;;
  *" get secret account-key --ignore-not-found "*) printf %s some-uid ;;
  *" get secret account-key -o jsonpath={.data.tls\\.key}") printf %s key | base64 ;;
  "-n cert-manager delete secret account-key"*) ;;
  *" get secret site-tls -o jsonpath={.data.tls\\.crt}") base64 <"$FAKE/tls.crt" | tr -d '\n' ;;
  *" get secret site-tls -o jsonpath={.data.tls\\.key}") base64 <"$FAKE/tls.key" | tr -d '\n' ;;
  *) echo "unexpected: kubectl $*" >&2; exit 1 ;;
esac
STUB

# shellcheck disable=SC2016 # expanded by the stub
printf '#!/usr/bin/env bash\necho "helm $*" >>"$FAKE/log"\n' >"${tmp}/bin/helm"
# shellcheck disable=SC2016 # expanded by the stub
printf '#!/usr/bin/env bash\necho "flux $*" >>"$FAKE/log"\n' >"${tmp}/bin/flux"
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
not_said() { if grep -qiF -- "$1" "${FAKE}/out"; then fail "output mentions '$1'"; fi; }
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

# backup_of <database> <folder> <ended> [status]: a base backup that started with WAL segment 3.
backup_of() {
  local dir="beekeepingit-backups-staging/staging/$1/$2/base/20260102T020000"
  echo "$dir/data.tar.gz 500" >>"${FAKE}/objects"
  echo "$dir/backup.info 200" >>"${FAKE}/objects"
  mkdir -p "${FAKE}/body/$dir"
  printf 'status=%s\nbegin_wal=000000010000000000000003\nend_time=%s\n' "${4:-DONE}" "$3" >"${FAKE}/body/$dir/backup.info"
}
# wal <database> <folder> <segment name> <stored at>
wal() {
  echo "beekeepingit-backups-staging/staging/$1/$2/wals/${3:0:16}/$3.gz 100 $4" >>"${FAKE}/objects"
}
# restorable [database...]: what a restore of folder 1 to 03:04:05 needs, and no more.
restorable() {
  local database
  for database in "${@:-app authentik}"; do
    backup_of "$database" 1 "2026-01-02 02:00:10.000000+00:00"
    wal "$database" 1 000000010000000000000003 2026-01-02T02:00:11.000Z
    wal "$database" 1 000000010000000000000004 2026-01-02T03:00:00.000Z
    wal "$database" 1 000000010000000000000005 2026-01-02T03:14:05.000Z
  done
}
both() { restorable app && restorable authentik; }

scenario "a restore into an unused folder needs no confirmation"
gitops true 2 1
both
up ok "${keys[@]}"
started

scenario "a restore that cannot work is refused before the cluster is made"
gitops true 2 1
restorable app
up fail "${keys[@]}"
not_called "k8s cluster create"
says "authentik"

scenario "a restore that cannot work is not confirmed away"
gitops true 2 1
up fail "${keys[@]}" BK_START_EMPTY=backup-test
not_called "k8s cluster create"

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

# --- restoring ---------------------------------------------------------------
at=2026-01-02T03:04:05Z
restore_check() { # restore_check <want> [VAR=value ...]
  local want="$1"
  shift
  switch "$want" "$@" -- staging restore-check 2 1 "$at"
}

scenario "restore-check passes with WAL up to 10 minutes after the time"
both
restore_check ok
says "ok"

scenario "restore-check reads every page of a listing"
both
restore_check ok FAKE_PAGE=2

scenario "restore-check refuses WAL that ends a second too early"
both
sed -i 's/03:14:05/03:14:04/' "${FAKE}/objects"
restore_check fail
says "10 minutes"

scenario "restore-check refuses a gap in the WAL"
both
sed -i '/authentik\/1\/wals.*000000010000000000000004/d' "${FAKE}/objects"
restore_check fail
says "authentik"

scenario "restore-check counts WAL across the end of a log file and of a timeline"
for database in app authentik; do
  backup_of "$database" 1 "2026-01-02 02:00:10+00:00"
  sed -i 's/^begin_wal=.*/begin_wal=0000000100000000000000FF/' \
    "${FAKE}/body/beekeepingit-backups-staging/staging/$database/1/base/20260102T020000/backup.info"
  wal "$database" 1 0000000100000000000000FF 2026-01-02T02:00:11.000Z
  wal "$database" 1 000000020000000100000000 2026-01-02T03:14:05.000Z
done
restore_check ok

scenario "restore-check needs the WAL the backup started with"
both
sed -i '/app\/1\/wals.*000000010000000000000003/d' "${FAKE}/objects"
restore_check fail

scenario "restore-check accepts a backup that ended just before the time"
both
sed -i 's/^end_time=.*/end_time=2026-01-02 03:04:04.000000+00:00/' \
  "${FAKE}"/body/beekeepingit-backups-staging/staging/*/1/base/*/backup.info
restore_check ok

scenario "restore-check refuses a backup that ended after the time"
both
sed -i 's/^end_time=.*/end_time=2026-01-02 03:04:06.000000+00:00/' \
  "${FAKE}/body/beekeepingit-backups-staging/staging/app/1/base/20260102T020000/backup.info"
restore_check fail
says "base backup"

scenario "restore-check refuses a backup that did not finish"
restorable app
backup_of authentik 1 "2026-01-02 02:00:10+00:00" FAILED
wal authentik 1 000000010000000000000003 2026-01-02T03:14:05.000Z
restore_check fail

scenario "restore-check refuses a backup without its data"
both
sed -i '/app\/1\/base.*data.tar/d' "${FAKE}/objects"
restore_check fail

scenario "restore-check refuses a new folder that is used"
both
stored 2
restore_check fail
says "used"

for refused in S3_DOWN=1 S3_REFUSED=1 NO_SECRET=1; do
  scenario "restore-check refuses: $refused"
  both
  restore_check fail "$refused"
done

scenario "restore-check refuses a time it cannot read, and the same folder twice"
both
switch fail -- staging restore-check 2 1 "2026-01-02 03:04"
switch fail -- staging restore-check 1 1 "$at"

scenario "gone passes with the release suspended and nothing left"
switch ok -- staging gone
called "-n flux-system get helmrelease beekeepingit"

for left in SUSPENDED= LEFT_CLUSTERS=cluster.postgresql.cnpg.io/authentik-db LEFT_PODS=persistentvolumeclaim/authentik-db-1; do
  scenario "gone refuses: $left"
  switch fail "$left" -- staging gone
done

release="1 $at 2 true"
scenario "resume resumes a release that restores what was checked"
switch ok RELEASE_VALUES="$release" -- staging resume 2 1 "$at"
called "flux resume hr beekeepingit -n flux-system"

for wrong in "1 $at 3 true" "9 $at 2 true" "1 2026-01-02T03:00:00Z 2 true" "  2 true" "1 $at 2 false"; do
  scenario "resume refuses a release with: $wrong"
  switch fail RELEASE_VALUES="$wrong" -- staging resume 2 1 "$at"
  not_called "flux resume"
done

scenario "resume refuses while a database is left"
switch fail RELEASE_VALUES="$release" LEFT_PODS=pod/authentik-db-1 -- staging resume 2 1 "$at"
not_called "flux resume"

new_backups() {
  backup_of app 2 "2026-01-02 03:05:00+00:00"
  backup_of authentik 2 "2026-01-02 03:05:00+00:00"
}

scenario "restored passes with both ready, a backup each and restore still set"
new_backups
switch ok SERVER_NAME=2 AUTHENTIK_SERVER_NAME=2 -- staging restored
says "minutes"

for wrong in READY=False RESTORE_FROM= AUTHENTIK_SERVER_NAME=; do
  scenario "restored refuses: $wrong"
  new_backups
  switch fail SERVER_NAME=2 AUTHENTIK_SERVER_NAME=2 "$wrong" -- staging restored
done

scenario "restored refuses without a backup of Authentik's database"
backup_of app 2 "2026-01-02 03:05:00+00:00"
switch fail SERVER_NAME=2 AUTHENTIK_SERVER_NAME=2 -- staging restored
says "authentik"

closed=(RESTORE_FROM=1)
saved_in="${tmp}/home/beekeepingit-restore"
saved_file() { [ -n "$(find "$saved_in" -name "$1" 2>/dev/null)" ]; }
save() { # save <want> [VAR=value ...] [-- arguments]
  local want="$1" vars=()
  shift
  while [ $# -gt 0 ] && [ "$1" != -- ]; do
    vars+=("$1")
    shift
  done
  [ $# -eq 0 ] || shift
  rm -rf "$saved_in"
  switch "$want" "${vars[@]}" -- staging save "$@"
}

scenario "save keeps everything, in one snapshot of each database"
save ok
for file in identity-users organizations-organizations organizations-memberships organizations-invitations \
  organizations-audit identity-audit authentik-events; do
  saved_file "$file.csv" || fail "$file.csv was not saved"
done
has "${FAKE}/sql" "REPEATABLE READ"
if grep -q "recorded_at >=\|created >=" "${FAKE}/sql"; then fail "only a part of the history was saved"; fi

for broken in PSQL_FAIL=organizations.audit_log PSQL_FAIL=authentik-db-1 PSQL_FAIL=identity.users HAS_TABLE= HAS_TABLE=maybe; do
  scenario "save does not say it saved when psql fails: $broken"
  save fail "$broken"
  not_said "saved in:"
  if saved_file '*.csv'; then fail "a part was left as if it were saved"; fi
done

scenario "save can leave out a database that is dead, and says so"
save ok PSQL_FAIL=authentik-db-1 -- without-authentik
says "NOT saved: authentik"
saved_file organizations-memberships.csv || fail "the app's rows were not saved"
save ok PSQL_FAIL=beekeepingit-postgres-1 -- without-app
says "NOT saved: app"
saved_file authentik-events.csv || fail "Authentik's events were not saved"
save fail -- without-everything

scenario "stop and save are not held up by a Job that is over"
save ok $'APP_PODS=pod/identity-migrate-x Failed\npod/todos-migrate-y Succeeded' $'APP_JOBS=job/identity-migrate Failed\njob/todos-migrate Complete'
switch ok $'APP_PODS=pod/identity-migrate-x Failed' $'APP_JOBS=job/identity-migrate FailureTarget Failed' -- staging stop

scenario "a Job that will try again counts as writing"
save fail $'APP_JOBS=job/identity-migrate '
says "job/identity-migrate"
switch fail $'APP_JOBS=job/identity-migrate ' BK_BACKUP_WAIT_SECONDS=1 -- staging stop

scenario "save can leave out a table by name, and says so"
save ok PSQL_FAIL=organizations.invitations -- without-organizations.invitations
says "NOT saved: organizations.invitations"
saved_file organizations-memberships.csv || fail "the memberships were not saved"
if saved_file organizations-invitations.csv; then fail "the table left out was saved"; fi
save ok -- without-organizations.audit_log without-organizations.invitations
says "NOT saved: organizations.audit_log"
save fail -- without-organizations.invitation
save fail PSQL_FAIL=organizations.invitations
says "without-"

scenario "save refuses while the services run"
save fail APP_PODS=pod/identity-x
says "stop"
[ ! -e "${FAKE}/sql" ] || fail "a database was read"

scenario "stop takes the services and PowerSync away"
switch ok -- staging stop
called "deployment -l app.kubernetes.io/part-of=beekeepingit,app.kubernetes.io/name notin (pwa,admin,mailpit)"
called "get cronjobs -l app.kubernetes.io/part-of=beekeepingit,app.kubernetes.io/name notin (pwa,admin,mailpit)"
called 'patch cronjob.batch/organization-purge -p {"spec":{"suspend":true}}'
called 'patch cronjob.batch/beekeepingit-powersync-compact -p {"spec":{"suspend":true}}'

scenario "stop needs the release suspended"
switch fail SUSPENDED= -- staging stop
not_called "deployment -l"
not_called "patch cronjob"

scenario "stop waits until the pods are gone"
switch fail APP_PODS=pod/sync-x BK_BACKUP_WAIT_SECONDS=1 -- staging stop

# A folder as `save` leaves it.
saved() {
  mkdir -p "${FAKE}/saved"
  local file
  for file in identity-users organizations-organizations organizations-memberships organizations-invitations; do
    echo id,name >"${FAKE}/saved/$file.csv"
  done
}
# A paused environment missed its night (#506): the start runs both jobs, and never fails for them.
scale_up() { # scale_up [VAR=value ...]
  : >"${FAKE}/cluster"
  run ok scaleway-scale-up.sh "$@"
}
purge_job="create job organization-purge-start-"
compact_job="create job beekeepingit-powersync-compact-start-"

scenario "scale-up runs the nightly jobs once the release answers, the purge first"
scale_up
called "rollout status deployment/organizations"
called "$purge_job"
called "$compact_job"
[ "$(grep -n "create job" "${FAKE}/log" | head -n 1 | grep -c organization-purge)" = 1 ] || fail "the purge is not first"

for held in NO_CRONJOBS=1 CRON_SUSPEND=true NOT_READY=1; do
  scenario "scale-up starts no nightly job: $held"
  scale_up "$held"
  not_called "create job"
  says "not started"
done

scenario "a nightly job that cannot be created does not fail the start"
scale_up JOB_FAILS=1
called "$compact_job"
says "not started"

organization=01890000-0000-7000-8000-000000000001
scenario "differences, bring-back and close-invitations need what save wrote"
switch fail "${closed[@]}" -- staging differences "${tmp}/nowhere"
switch fail "${closed[@]}" -- staging bring-back "${tmp}/nowhere" "$organization"
switch fail "${closed[@]}" -- staging close-invitations "${tmp}/nowhere"

scenario "bring-back takes only organization ids, and at least one"
saved
switch fail "${closed[@]}" -- staging bring-back "${FAKE}/saved"
switch fail "${closed[@]}" -- staging bring-back "${FAKE}/saved" "x'; DROP TABLE identity.users; --"
[ ! -e "${FAKE}/sql" ] || fail "SQL was run"

scenario "a column name that is not one is not put into SQL"
saved
echo 'id,"x) from pg_user; --"' >"${FAKE}/saved/organizations-organizations.csv"
switch fail "${closed[@]}" -- staging bring-back "${FAKE}/saved" "$organization"
says "column"
[ ! -e "${FAKE}/sql" ] || fail "SQL was run"

for open in RESTORE_FROM= APP_PODS=pod/organizations-x; do
  scenario "nothing is written back into an open environment: $open"
  saved
  switch fail "${closed[@]}" "$open" -- staging bring-back "${FAKE}/saved" "$organization"
  switch fail "${closed[@]}" "$open" -- staging close-invitations "${FAKE}/saved"
  switch fail "${closed[@]}" "$open" -- staging close-invitations all
  [ ! -e "${FAKE}/sql" ] || fail "SQL was run"
done

scenario "each command asks only for the files it reads"
saved
rm "${FAKE}"/saved/organizations-invitations.csv
switch ok "${closed[@]}" -- staging differences "${FAKE}/saved"
switch ok "${closed[@]}" -- staging bring-back "${FAKE}/saved" "$organization"
switch fail "${closed[@]}" -- staging close-invitations "${FAKE}/saved"
says "close-invitations all"

scenario "without the app's rows, only close-invitations all is left"
mkdir -p "${FAKE}/saved"
echo id >"${FAKE}/saved/authentik-events.csv"
switch fail "${closed[@]}" -- staging close-invitations "${FAKE}/saved"
says "close-invitations all"
switch fail "${closed[@]}" -- staging differences "${FAKE}/saved"
says "not saved"

scenario "close-invitations all needs nothing saved"
switch ok "${closed[@]}" -- staging close-invitations all
has "${FAKE}/sql" "status = 'revoked'"

scenario "differences and close-invitations see an organization deleted since the time restored to"
saved
switch ok "${closed[@]}" -- staging differences "${FAKE}/saved"
has "${FAKE}/sql" "NOT EXISTS (SELECT 1 FROM saved_organizations s WHERE s.id = o.id)"
switch ok "${closed[@]}" -- staging close-invitations "${FAKE}/saved"
has "${FAKE}/sql" "NOT EXISTS (SELECT 1 FROM saved_invitations s WHERE s.id = i.id)"

scenario "only the files a command reads go into the pod, and a failed removal is loud"
saved
echo id >"${FAKE}/saved/authentik-events.csv"
echo id >"${FAKE}/saved/apiaries-audit.csv"
switch ok "${closed[@]}" RM_FAILS=1 -- staging bring-back "${FAKE}/saved" "$organization"
called "organizations-memberships.csv"
not_called "authentik-events.csv"
not_called "apiaries-audit.csv"
says "personal data"

scenario "restored says that a restore is still running"
new_backups
switch fail READY=False "RECOVERY_JOBS=beekeepingit-postgres-1-full-recovery " -- staging restored
says "Setting up primary"
says "still running"

scenario "restored says that a restore has failed"
new_backups
switch fail READY=False "RECOVERY_JOBS=beekeepingit-postgres-1-full-recovery True" -- staging restored
says "Setting up primary"
says "If the restore fails"

scenario "restored refuses a database that was made before the time restored to"
new_backups
switch fail SERVER_NAME=2 AUTHENTIK_SERVER_NAME=2 CREATED=2026-01-02T03:00:00Z -- staging restored
says "nothing was restored"

live=(SERVER_NAME=1 AUTHENTIK_SERVER_NAME=1)
scenario "restore-check asks the running databases what they have archived"
both
restore_check ok "${live[@]}"
not_said "not checked"

scenario "restore-check refuses while WAL waits to be archived"
both
restore_check fail "${live[@]}" WAITING_WAL=3
says "archived"

scenario "restore-check refuses when the store lacks the last archived WAL"
both
restore_check fail "${live[@]}" LAST_WAL=000000010000000000000009
says "000000010000000000000009"

scenario "restore-check says when a database could not be asked"
both
restore_check ok "${live[@]}" PSQL_FAIL=pg_ls_archive_statusdir
says "not checked"

for override in BK_BACKUP_NAMESPACE=x BK_BACKUP_ENDPOINT=http://x BK_BACKUP_BUCKET=x BK_BACKUP_ENV_PATH=x \
  BK_BACKUP_NO_FLUX=1 BK_BACKUP_WAL_MARGIN_SECONDS=1; do
  scenario "an override is refused outside k3d: $override"
  switch fail BK_BACKUP_OVERRIDE=1 "$override" -- staging gone
  says "k3d"
  not_called "get pods,pvc"
done

scenario "without the switch no override is taken"
switch fail BK_BACKUP_NAMESPACE=drill BK_BACKUP_NO_FLUX=1 SUSPENDED= -- staging gone
says "not suspended"
not_called "-n drill"

scenario "overrides work on k3d"
switch ok CONTEXT=k3d-x BK_BACKUP_OVERRIDE=1 BK_BACKUP_NAMESPACE=drill BK_BACKUP_NO_FLUX=1 SUSPENDED= -- staging gone
called "-n drill get pods,pvc"
not_called "helmrelease"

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
run ok where.sh CONTEXT=k3d-x BK_BACKUP_OVERRIDE=1 "${elsewhere[@]}"
says "http://store.test drill dev"
called "s3 GET http://store.test/drill?list-type=2&max-keys=1&prefix=dev%2Fapp%2F1%2F "

scenario "the setup never takes another address"
setup ok staging CONTEXT=k3d-x BK_BACKUP_OVERRIDE=1 "${elsewhere[@]}"
not_called "store.test"

scenario "bring-up never takes another address"
gitops false 1
up ok "${keys[@]}" CONTEXT=k3d-x BK_BACKUP_OVERRIDE=1 "${elsewhere[@]}"
not_called "store.test"

scenario "the store's address is not overridden outside k3d"
run fail where.sh BK_BACKUP_OVERRIDE=1 "${elsewhere[@]}"
says "k3d"
not_called "s3 "

# --- certificates --------------------------------------------------------------
scenario "a key that does not come through whole changes nothing and replaces nothing kept"
openssl req -x509 -newkey rsa:2048 -nodes -days 1 -subj /CN=site.test -keyout "${FAKE}/good.key" -out "${FAKE}/tls.crt" 2>/dev/null
: >"${FAKE}/tls.key"
kept="${FAKE}/kept/$(openssl x509 -noout -serial -in "${FAKE}/tls.crt" | cut -d= -f2)"
mkdir -p "$kept"
cp "${FAKE}/good.key" "$kept/tls.key"
cp "${FAKE}/tls.crt" "$kept/tls.crt"
run fail replace-certificates.sh BK_PYTHON=true BK_CERTIFICATE_DIR="${FAKE}/kept" -- drill site
says "do not match"
not_called "delete secret"
not_called "patch certificate"
cmp -s "${FAKE}/good.key" "$kept/tls.key" || fail "the good key was overwritten"

# `site` as far as the look at what the site serves, which nothing answers here: an earlier run of
# the last day renewed, so only the account is left to do.
cat >"${tmp}/bin/acme-python" <<'STUB'
#!/usr/bin/env bash
[ "$1" = -c ] || echo "acme $4" >>"$FAKE/log"
STUB
chmod +x "${tmp}/bin/acme-python"
account_run() { # account_run [VAR=value ...]; the old account recorded when $1 asks
  run fail replace-certificates.sh BK_PYTHON="${tmp}/bin/acme-python" BK_CERTIFICATE_DIR="${FAKE}/kept" \
    BK_CERTIFICATE_WAIT_SECONDS=1 BK_SITE_ADDRESS=127.0.0.1:1 "$@" -- drill site
}
site_after_renewal() {
  openssl req -x509 -newkey rsa:2048 -nodes -days 1 -subj /CN=site.test -keyout "${FAKE}/tls.key" -out "${FAKE}/tls.crt" 2>/dev/null
  mkdir -p "${FAKE}/kept"
  echo 0123 >"${FAKE}/kept/renewing"
}

scenario "the ACME account is deactivated, then its Secret removed"
site_after_renewal
account_run
called "acme deactivate"
called "delete secret account-key"

scenario "a run that stopped after removing the old account does not take the new one for leaked"
site_after_renewal
echo https://acme.test/acct/old >"${FAKE}/kept/old-account"
account_run ACCOUNT_URI=https://acme.test/acct/new
not_called "acme deactivate"
not_called "delete secret"
says "to serve the new certificate"

scenario "a run that stopped before removing the old account only removes it"
site_after_renewal
echo https://acme.test/acct/old >"${FAKE}/kept/old-account"
account_run
not_called "acme deactivate"
called "delete secret account-key"

if [ "${failures}" -gt 0 ]; then
  printf '✗ [scaleway-backup-test] %s checks failed (%s cases)\n' "${failures}" "${cases}" >&2
  exit 1
fi
echo "✓ [scaleway-backup-test] ${cases} cases passed"
