#!/usr/bin/env bash
# Back up the app database and Authentik's, restore them, switch backups off and on again, on a
# throwaway k3d cluster with an object store inside it (NFR-DR-1, #92). The store speaks TLS, as
# encryption with our own keys (SSE-C) needs, and each database has a storage key and an encryption
# key of its own, which reach nothing of the other's (NFR-SEC-1, #1035). Each restore into the next
# folder reads with the key it was written with; the last one, after the keys changed, reads and
# writes with the new ones. On the way it replaces the
# databases' certificates (#1103), tries the restore commands of infra/cluster/scw-backup-switch.sh,
# has the watch read the store (#1024), gets overwritten files back with the runbook's own commands,
# and measures how old the newest stored data is and how long a restore takes. Run by
# backup-drill.yml after infra/cluster/up.sh. It needs rclone, jq, python3 and openssl.
#
# The postgres chart is installed with its network policies and the authentik chart, which holds
# Secrets and ConfigMaps only: no Authentik runs here, pods with its labels stand in for it (that it
# runs on this database is helm-e2e.yml's). A failure names the step.
set -Eeuo pipefail

: "${CERT_MANAGER_VERSION:?}" "${BARMAN_PLUGIN_CHART_VERSION:?}"

# It deletes a namespace and a database, so it refuses any cluster but a local one.
context="$(kubectl config current-context)"
case "$context" in
  k3d-*) ;;
  *) echo "error: '$context' is not a k3d cluster" >&2 && exit 1 ;;
esac

ns=backup-drill
store_ns=backup-drill-store
release=beekeepingit
cluster=beekeepingit-postgres
# Authentik's own database, on by environments/dev.yaml.
ak=authentik-db
clusters=("$cluster" "$ak")
# The digest services/shared/objectstore/store_test.go uses; it holds the server and `mc` (ADR-0012).
store_image=cgr.dev/chainguard/minio@sha256:c993248207127cc1e7d551822093bfc1c23b11b23fa27dea9b97544de95571b7
store_password="$(openssl rand -hex 16)"
# Each database's storage key (the user drill-<database>) and its encryption keys: `a` from the
# start, `b` after they are replaced. Made here, for this throwaway cluster only.
declare -A user_password=() sse_a=() sse_b=()
for database in app authentik; do
  user_password[$database]="$(openssl rand -hex 16)"
  sse_a[$database]="$(openssl rand -base64 32)"
  sse_b[$database]="$(openssl rand -base64 32)"
done
# The name the chart would give the bucket of this environment, so that the runbook's paths fit.
bucket=beekeepingit-backups-dev

step_name="setup"
step() {
  if [ "$step_name" != setup ]; then echo "::endgroup::"; fi
  step_name="$1"
  echo "::group::$step_name"
  echo "=== $(date -u +%H:%M:%S) $step_name"
}
fail() {
  echo "::endgroup::"
  echo "::error::step '$step_name': $1"
  exit 1
}
trap 'fail "command failed at line $LINENO: $BASH_COMMAND"' ERR

node=""
saved_home="$(mktemp -d)"
store_ca="$saved_home/store-ca.crt"
# The owner's copies of the encryption keys, where the switch commands look for them.
(
  umask 077
  mkdir "$saved_home/beekeepingit-backup-keys"
  for database in app authentik; do
    printf %s "${sse_a[$database]}" >"$saved_home/beekeepingit-backup-keys/staging-$database-a.key"
    printf %s "${sse_b[$database]}" >"$saved_home/beekeepingit-backup-keys/staging-$database-b.key"
  done
)
cleanup() {
  [ -z "$node" ] || k uncordon "$node" >/dev/null 2>&1 || true
  rm -rf "$saved_home"
}
trap cleanup EXIT

k() { kubectl --context "$context" "$@"; }

# retry <seconds> <command...>: until the command succeeds.
retry() {
  local deadline=$((SECONDS + $1))
  shift
  until "$@"; do
    if [ "$SECONDS" -ge "$deadline" ]; then return 1; fi
    sleep 5
  done
}

# As superuser, in the database of one Cluster.
sql_on() {
  local of="$1" database=beekeepingit
  [ "$of" != "$ak" ] || database=authentik
  k -n "$ns" exec "$of-1" -c postgres -- \
    psql -U postgres -d "$database" -qtAX -v ON_ERROR_STOP=1 -c "$2"
}
sql() { sql_on "$cluster" "$1"; }
sql_is() { [ "$(sql_on "$1" "$2" 2>/dev/null)" = "$3" ]; }
# The same statement in both databases.
sql_both() {
  local of
  for of in "${clusters[@]}"; do sql_on "$of" "$1"; done
}
now_utc() { sql "SELECT to_char(clock_timestamp() AT TIME ZONE 'UTC', 'YYYY-MM-DD\"T\"HH24:MI:SS.US\"Z\"')"; }
markers() { sql_on "$1" "SELECT string_agg(note, ',' ORDER BY id) FROM public.drill_marker"; }
assert_markers() {
  local of got
  for of in "${clusters[@]}"; do
    got="$(markers "$of")"
    [ "$got" = "$1" ] || fail "$of: expected '$1', got '$got'"
  done
}
current_wal() { sql_on "$1" "SELECT pg_walfile_name(pg_current_wal_lsn())"; }
archived() { sql_is "$1" "SELECT last_archived_wal >= '$2' FROM pg_stat_archiver" t; }
# Ends the current WAL file of both databases and waits until the store has it. `shipped` keeps
# which one of each it was.
declare -A shipped
ship_wal() {
  local of segment
  for of in "${clusters[@]}"; do
    segment="$(current_wal "$of")"
    sql_on "$of" "SELECT pg_switch_wal()" >/dev/null
    retry "$1" archived "$of" "$segment" || fail "$of: WAL $segment was never archived"
    shipped[$of]="$segment"
  done
}

sidecar() {
  local names
  names="$(k -n "$ns" get pod "$1-1" \
    -o jsonpath='{.spec.initContainers[*].name} {.spec.containers[*].name}' 2>/dev/null)" || return 1
  case " $names " in
    *" plugin-barman-cloud "*) [ "$2" = present ] ;;
    *) [ "$2" = absent ] ;;
  esac
}
sidecars() {
  local of
  for of in "${clusters[@]}"; do sidecar "$of" "$1" || return 1; done
}

wait_ready() {
  local of
  for of in "${clusters[@]}"; do
    k -n "$ns" wait --for=condition=Ready "cluster.postgresql.cnpg.io/$of" --timeout=900s
    k -n "$ns" wait --for=condition=Ready "pod/$of-1" --timeout=300s
    retry 120 sql_is "$of" 'SELECT 1' 1
  done
}

# Deletes the databases while the release stays, as with a suspended Flux.
delete_databases() {
  local of
  for of in "${clusters[@]}"; do
    k -n "$ns" delete cluster.postgresql.cnpg.io "$of" --timeout=300s
    k -n "$ns" wait --for=delete "pod/$of-1" "pvc/$of-1" --timeout=300s
  done
}

# The postgres and authentik charts. Arguments are added to the helm command. `--force-conflicts`, as
# Flux applies a release: it takes back a field that `stop` patched.
install() {
  local chart off=()
  for chart in mailpit minio gateway powersync services pwa admin; do
    off+=(--set "$chart.enabled=false")
  done
  helm --kube-context "$context" upgrade --install "$release" infra/helm/beekeepingit \
    -f infra/helm/beekeepingit/environments/dev.yaml \
    --set "global.namespace=$ns" "${off[@]}" \
    --set "postgres.backup.bucket=$bucket" \
    --set "postgres.backup.endpointURL=https://minio.$store_ns:9000" \
    --set postgres.backup.endpointCA.name=drill-store-ca \
    --set postgres.backup.endpointCA.key=ca.crt \
    --set-string 'postgres.backup.heartbeatSchedule=* * * * *' \
    --namespace "$ns" --timeout 10m --force-conflicts "$@"
}
on=(--set global.backups.enabled=true)

# The Secret of a database's keys, as scaleway-up.sh makes it, or with other values over it.
put_backup_secret() { # <database> <encryption key>
  k -n "$ns" create secret generic "beekeepingit-backup-$1" \
    --from-file=ACCESS_KEY_ID=<(printf drill-%s "$1") \
    --from-file=ACCESS_SECRET_KEY=<(printf %s "${user_password[$1]}") \
    --from-file=SSE_KEY=<(printf %s "$2") \
    --dry-run=client -o yaml | k -n "$ns" apply -f - >/dev/null
}

# The namespace with what the chart expects to find: the credentials, the store's certificate, and
# here a way to the store, which in the cloud is port 443 and already open
# (allow-cnpg-instance-plumbing).
prepare_namespace() {
  k create namespace "$ns"
  put_backup_secret app "${sse_a[app]}"
  put_backup_secret authentik "${sse_a[authentik]}"
  k -n "$ns" create secret generic drill-store-ca --from-file="ca.crt=$store_ca"
  k -n "$ns" apply -f - <<YAML
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: allow-drill-store
spec:
  podSelector:
    matchExpressions:
      - { key: cnpg.io/cluster, operator: In, values: [$cluster, $ak] }
  policyTypes: ["Egress"]
  egress:
    - to:
        - namespaceSelector:
            matchLabels:
              kubernetes.io/metadata.name: $store_ns
      ports:
        - { protocol: TCP, port: 9000 }
YAML
}

# The store's certificate is its own authority, which mc is not given.
store_mc() { k -n "$store_ns" exec deploy/minio -- mc --insecure "$@"; }
# What the bucket policy of scw-backup-setup.sh gives a database's key.
database_policy() { # <database>
  jq -n --arg all "arn:aws:s3:::$bucket" --arg path "$1" '{Version: "2012-10-17", Statement: [
    {Effect: "Allow", Action: ["s3:ListBucket"], Resource: [$all]},
    {Effect: "Allow", Action: ["s3:GetObject", "s3:PutObject", "s3:ListMultipartUploadParts",
      "s3:AbortMultipartUpload"], Resource: [$all + "/dev/" + $path + "/*"]}]}'
}
make_bucket() {
  local database
  store_mc alias set local https://localhost:9000 drill "$store_password" >/dev/null &&
    store_mc mb --ignore-existing "local/$bucket" &&
    # Like the real one: what is overwritten stays as an older version.
    store_mc version enable "local/$bucket" &&
    # The owner's key, under the name the runbook's commands give it: <access key>@<project id>.
    store_mc admin user add local drill@drill "$store_password" &&
    store_mc admin policy attach local readwrite --user drill@drill || return 1
  for database in app authentik; do
    database_policy "$database" |
      k -n "$store_ns" exec -i deploy/minio -- mc --insecure admin policy create local "db-$database" /dev/stdin &&
      store_mc admin user add local "drill-$database" "${user_password[$database]}" &&
      store_mc admin policy attach local "db-$database" --user "drill-$database" || return 1
  done
}
stored_objects() { store_mc ls --recursive "local/$bucket" | wc -l; }

# as <user> <secret> <method> <path> [file]: the status the store answers, asked as the cluster
# scripts ask it. SSE=<key> and COPY=<bucket/key> as S3_SSE_KEY and S3_COPY_SOURCE there.
as() {
  (
    export CURL_CA_BUNDLE="$store_ca"
    env_name=staging
    BK_BACKUP_OVERRIDE=1 BK_BACKUP_ENDPOINT="$store_url" BK_BACKUP_BUCKET="$bucket"
    # shellcheck source=infra/cluster/scw-backup-common.sh
    . infra/cluster/scw-backup-common.sh
    S3_ACCESS="$1" S3_SECRET="$2" S3_SSE_KEY="${SSE:-}" S3_COPY_SOURCE="${COPY:-}" S3_ANSWER=/dev/null
    shift 2
    s3_request "$@"
  )
}
answered() { # <want> <what> <as arguments>
  local want="$1" what="$2" got
  shift 2
  got="$(as "$@")"
  [ "$got" = "$want" ] || fail "$what: HTTP $got, expected $want"
}
# Each database's key reads and writes its own path only, and its files open with its encryption key
# only.
assert_keys_apart() {
  local database other key theirs mine info data wal file
  echo probe >"$saved_home/probe"
  for database in app authentik; do
    other=authentik
    [ "$database" != authentik ] || other=app
    key=(drill-"$database" "${user_password[$database]}")
    theirs="$bucket/dev/$other/probe/theirs" mine="$bucket/dev/$database/probe/mine"
    answered 200 "the owner writes" drill "$store_password" PUT "$theirs" "$saved_home/probe"
    answered 200 "$database writes its path" "${key[@]}" PUT "$mine" "$saved_home/probe"
    COPY="$mine" answered 200 "$database copies in its path" "${key[@]}" PUT "$mine-copy"
    answered 403 "$database reads the other path" "${key[@]}" GET "$theirs"
    answered 403 "$database writes the other path" "${key[@]}" PUT "$bucket/dev/$other/probe/mine" "$saved_home/probe"
    COPY="$theirs" answered 403 "$database copies from the other path" "${key[@]}" PUT "$bucket/dev/$database/probe/copy"
    answered 403 "$database deletes" "${key[@]}" DELETE "$mine"
    # The whole list, then its first line: `head` would break the pipe.
    info="$(store_mc find "local/$bucket/dev/$database/1/base" --name backup.info)"
    data="$(store_mc find "local/$bucket/dev/$database/1/base" --name 'data.tar*')"
    wal="$(store_mc find "local/$bucket/dev/$database/1/wals" --name '*.gz')"
    info="${info%%$'\n'*}" data="${data%%$'\n'*}" wal="${wal%%$'\n'*}"
    [ -n "$info" ] || fail "no backup.info of $database"
    [ -n "$data" ] && [ -n "$wal" ] || fail "no data or WAL file of $database"
    # The data and the WAL too, not only the file about them.
    for file in "$info" "$data" "$wal"; do
      file="${file#local/}"
      SSE="${sse_a[$database]}" answered 200 "$database reads $file" "${key[@]}" GET "$file"
      answered 400 "$file without the key" "${key[@]}" GET "$file"
    done
    # As the setup script tries an encryption key: a file written with it, and read without.
    SSE="${sse_a[$database]}" answered 200 "$database writes with its key" "${key[@]}" PUT "$mine-sealed" "$saved_home/probe"
    answered 400 "$database reads that file without the key" "${key[@]}" GET "$mine-sealed"
    store_mc rm --recursive --force "local/$bucket/dev/$database/probe" >/dev/null
    store_mc rm --recursive --force "local/$bucket/dev/$other/probe" >/dev/null
  done
}

backup_phase() { k -n "$ns" get backups.postgresql.cnpg.io "$@" -o jsonpath='{.items[*].status.phase}'; }
backup_ended() { case " $(backup_phase "$@") " in *" completed "* | *" failed "*) ;; *) return 1 ;; esac }
backup_completed() { case " $(backup_phase "$@") " in *" completed "*) ;; *) return 1 ;; esac }
describe_backups() { k -n "$ns" get backups.postgresql.cnpg.io -o yaml; }

# scheduled_backups <folder>: every database gets a base backup of its ScheduledBackup.
scheduled_backups() {
  local of
  for of in "${clusters[@]}"; do
    retry 600 backup_completed -l "cnpg.io/scheduled-backup=$of-$1" || {
      describe_backups
      fail "$of got no base backup in folder $1"
    }
  done
}

# A base backup of one Cluster taken by hand, under the given name, and waited for.
backup_by_hand() {
  k -n "$ns" apply -f - <<YAML
apiVersion: postgresql.cnpg.io/v1
kind: Backup
metadata:
  name: $1-$2
  labels: { drill: $1-$2 }
spec:
  cluster: { name: $2 }
  method: plugin
  pluginConfiguration: { name: barman-cloud.cloudnative-pg.io }
YAML
  if ! retry 600 backup_ended -l "drill=$1-$2" || ! backup_completed -l "drill=$1-$2"; then
    describe_backups
    fail "the backup of $2 taken by hand did not complete"
  fi
}

# Every role of the chart connects with the password its Secret holds now. CNPG sets those on a
# restored database a moment after it is ready.
probe_log="$(mktemp)"
roles_connect() { infra/ci/cnpg-connect-probe.sh "$ns" public >"$probe_log" 2>&1; }
assert_roles_connect() {
  retry 180 roles_connect || {
    cat "$probe_log"
    fail "a role cannot connect, or lacks its grant"
  }
  cat "$probe_log"
}

# When the store got a WAL file of a database, in epoch seconds.
stored_at() { # <cluster> <folder> <segment>
  local path=app at
  [ "$1" != "$ak" ] || path=authentik
  at="$(store_mc ls --recursive --json "local/$bucket/dev/$path/$2/wals/" |
    jq -r --arg name "$3.gz" 'select(.key | endswith($name)) | .lastModified')"
  [ -n "$at" ] || return 1
  date -u -d "$at" +%s
}

# The restore commands, as the owner runs them, against this namespace and store. The clusters have
# no Flux here, and the drill does not wait 10 minutes for WAL. `save` writes to HOME, so kubectl is
# told where its config is.
export KUBECONFIG="${KUBECONFIG:-$HOME/.kube/config}"
switch() {
  HOME="$saved_home" CURL_CA_BUNDLE="$store_ca" BK_BACKUP_OVERRIDE=1 BK_BACKUP_NAMESPACE="$ns" BK_BACKUP_ENDPOINT="$store_url" BK_BACKUP_BUCKET="$bucket" \
    BK_BACKUP_ENV_PATH=dev BK_BACKUP_NO_FLUX=1 BK_BACKUP_WAL_MARGIN_SECONDS=1 \
    infra/cluster/scw-backup-switch.sh staging "$@"
}
# refused <what it has to say> <switch arguments...>
refused() {
  local text="$1" out
  shift
  if out="$(switch "$@" 2>&1)"; then fail "'$1' passed: $out"; fi
  grep -qF -- "$text" <<<"$out" || fail "'$1' was refused for another reason: $out"
}

# watch_sees <folder>: what the watch (backup-watch.py) reads in the store agrees with the backups
# the cluster says it took and the WAL the drill had shipped.
watch_sees() {
  local found of path latest wal seen
  found="$(SSL_CERT_FILE="$store_ca" BACKUP_ACCESS_KEY=drill BACKUP_SECRET_KEY="$store_password" \
    python3 -B scripts/backup-watch.py newest "$store_url" "$bucket" dev "$1")"
  echo "the watch reads: $found"
  for of in "${clusters[@]}"; do
    path=app
    [ "$of" != "$ak" ] || path=authentik
    latest="$(k -n "$ns" get backups.postgresql.cnpg.io -o json | jq -r --arg of "$of" \
      '[.items[] | select(.spec.cluster.name == $of and .status.phase == "completed") | .status.backupId] | max')"
    seen="$(jq -r --arg d "$path" '.[$d].base.name' <<<"$found")"
    [ "$seen" = "$latest" ] || fail "the watch sees base backup '$seen' of $of, the newest is '$latest'"
    wal="$(jq -r --arg d "$path" '.[$d].wal.name // "" | rtrimstr(".gz")' <<<"$found")"
    [[ -n "$wal" && ! "$wal" < "${shipped[$of]}" ]] ||
      fail "the watch sees WAL '$wal' of $of, the drill shipped ${shipped[$of]}"
  done
}

# Every file of both databases in a folder is replaced with rubbish, as a leaked key could.
overwrite_folder() {
  local path key files
  for path in app authentik; do
    files="$(store_mc find "local/$bucket/dev/$path/$1")"
    grep -q '/base/.*/data\.tar' <<<"$files" || fail "$path: no base backup file to overwrite"
    grep -q '/wals/' <<<"$files" || fail "$path: no WAL file to overwrite"
    while read -r key; do
      k -n "$store_ns" exec -i deploy/minio -- mc --insecure pipe --quiet "$key" <<<rubbish >/dev/null
    done <<<"$files"
  done
}

# The commands of the runbook's "Get back overwritten files", as they are written there, with the
# placeholders filled in, the drill's store in place of Scaleway's and a stand-in for `scw`.
get_back() { # <folder> <time> <keys it was written with: a|b> <keys the cluster has: a|b>
  local commands database
  commands="$(awk '/^### Get back overwritten files$/ { here = 1 }
    here && /^```bash$/ { code = 1; next }
    code && /^```$/ { exit }
    code' docs/operations/backups.md)"
  commands="${commands//<env>/dev}"
  commands="${commands//<folder>/$1}"
  commands="${commands//<time>/$2}"
  for database in app authentik; do
    commands="${commands//<old $database key>/staging-$database-$3.key}"
    commands="${commands//<new $database key>/staging-$database-$4.key}"
  done
  commands="${commands//\$HOME\/beekeepingit-backup-keys/$saved_home\/beekeepingit-backup-keys}"
  commands="${commands//s3.fr-par.scw.cloud/$store_url}"
  grep -q 'rclone copy' <<<"$commands" || fail "the runbook's commands were not found"
  mkdir -p "$saved_home/bin"
  cat >"$saved_home/bin/scw" <<'SCW'
#!/usr/bin/env bash
case "$*" in
  "account project list "*) echo '[{"id":"drill"}]' ;;
  "config get access-key") echo drill ;;
  "config get secret-key") echo "$DRILL_STORE_PASSWORD" ;;
  *) exit 1 ;;
esac
SCW
  chmod +x "$saved_home/bin/scw"
  SSL_CERT_FILE="$store_ca" PATH="$saved_home/bin:$PATH" DRILL_STORE_PASSWORD="$store_password" \
    bash <<<"$commands" 2>&1 |
    tee "$saved_home/copy"
  grep -qx 'both copies are good' "$saved_home/copy" || fail "the runbook's copy failed"
}

# The tables of a service, as its migrations make them and owned as theirs are.
migrate() {
  local file
  for file in "services/$1/store/migrations"/*.sql; do
    { echo "SET ROLE $1_migrator;" && sed '/+goose Down/,$d' "$file"; } |
      k -n "$ns" exec -i "$cluster-1" -c postgres -- \
        psql -U postgres -d beekeepingit -qX -v ON_ERROR_STOP=1 >/dev/null
  done
}

# Ids of the organization test rows: people a1.., organizations b1.., memberships c1..
id() { echo "00000000-0000-7000-8000-0000000000$1"; }
user_row() { # <id> <name>
  echo "INSERT INTO identity.users (id, oidc_sub, name, email) VALUES ('$(id "$1")', 'sub-$2', '$2', '$2@example.test');"
}
organization_row() { # <id> <name>
  echo "INSERT INTO organizations.organizations (id, name) VALUES ('$(id "$1")', '$2');"
}
invitation_row() { # <id> <name>: to organization A, by alice
  echo "INSERT INTO organizations.invitations (id, organization_id, email, invited_by)
    VALUES ('$(id "$1")', '$(id b1)', '$2@example.test', '$(id a1)');"
}
invitations() { sql "SELECT string_agg(split_part(email, '@', 1) || ' ' || status, ',' ORDER BY email) FROM organizations.invitations"; }
member_row() { # <id> <organization> <person> <role> <status>
  echo "INSERT INTO organizations.memberships (id, organization_id, user_id, role, status)
    VALUES ('$(id "$1")', '$(id "$2")', '$(id "$3")', '$4', '$5');"
}
audit_row() { # <schema> <organization> <entity type> <entity> <change type>
  local organization=NULL
  [ -z "$2" ] || organization="'$(id "$2")'"
  echo "INSERT INTO $1.audit_log (id, organization_id, entity_type, entity_id, change_type, occurred_at, change)
    VALUES (gen_random_uuid(), $organization, '$3', '$(id "$4")', '$5', now(), '{}');"
}
active_members() {
  sql "SELECT string_agg(u.name || '@' || o.name, ',' ORDER BY u.name)
    FROM organizations.memberships m JOIN identity.users u ON u.id = m.user_id
    JOIN organizations.organizations o ON o.id = m.organization_id WHERE m.status = 'active'"
}
# Everything bring-back may write, to see that a second run changes nothing.
rows() {
  sql "SELECT md5(string_agg(r, ',' ORDER BY r)) FROM (
    SELECT u::text AS r FROM identity.users u UNION ALL SELECT o::text FROM organizations.organizations o
    UNION ALL SELECT m::text FROM organizations.memberships m
    UNION ALL SELECT a::text FROM organizations.audit_log a UNION ALL SELECT i::text FROM identity.audit_log i) t"
}

owner_password() { k -n "$ns" get secret "$cluster-app" -o jsonpath='{.data.password}' | base64 -d; }
owner_connects() {
  local user
  user="$(k -n "$ns" exec "$cluster-1" -c postgres -- env PGPASSWORD="$(owner_password)" \
    psql -h "$cluster-rw" -U beekeepingit -d beekeepingit -tAX -c 'SELECT current_user')"
  [ "$user" = beekeepingit ]
}
ak_password() { k -n "$ns" get secret beekeepingit-authentik-db -o jsonpath='{.data.password}' | base64 -d; }

# connects_as <pod labels>: a new pod with those labels signs in to Authentik's database with the
# password of its Secret. Both labels below are outside default-deny, like Authentik's own pods, so
# what stops a connection is the rule at the database.
connects_as() {
  local phase=""
  k -n "$ns" delete pod drill-client --ignore-not-found --timeout=120s >/dev/null
  k -n "$ns" apply -f - >/dev/null <<YAML
apiVersion: v1
kind: Pod
metadata:
  name: drill-client
  labels: { $1 }
spec:
  restartPolicy: Never
  containers:
    - name: psql
      image: $(k -n "$ns" get cluster.postgresql.cnpg.io "$ak" -o jsonpath='{.spec.imageName}')
      env:
        - { name: PGHOST, value: $ak-rw }
        - { name: PGCONNECT_TIMEOUT, value: "5" }
        - name: PGPASSWORD
          valueFrom: { secretKeyRef: { name: beekeepingit-authentik-db, key: password } }
      # A new pod's network rules take a moment, so it tries for a while.
      command: ["/bin/sh", "-c", "for i in 1 2 3 4 5 6 7 8; do psql -U authentik -d authentik -tAc 'SELECT 1' && exit 0; sleep 3; done; exit 1"]
YAML
  for _ in $(seq 60); do
    phase="$(k -n "$ns" get pod drill-client -o jsonpath='{.status.phase}')"
    case "$phase" in Succeeded | Failed) break ;; esac
    sleep 5
  done
  case "$phase" in
    Succeeded) return 0 ;;
    Failed) return 1 ;;
    *) fail "the client pod did not end (phase '$phase')" ;;
  esac
}
authentik_labels='app.kubernetes.io/name: authentik, app.kubernetes.io/instance: authentik'
stranger_labels='app.kubernetes.io/name: stranger, app.kubernetes.io/instance: authentik'
# Authentik signs in, another pod does not, and PUBLIC holds no CONNECT on its database.
assert_only_authentik() {
  retry 180 connects_as "$authentik_labels" || fail "a pod like Authentik's cannot sign in to $ak"
  if connects_as "$stranger_labels"; then fail "a pod that is not Authentik reached $ak"; fi
  sql_is "$ak" "SELECT count(*) FROM pg_database d, aclexplode(coalesce(d.datacl, acldefault('d', d.datdba))) a WHERE d.datname = 'authentik' AND a.grantee = 0 AND a.privilege_type = 'CONNECT'" 0 ||
    fail "PUBLIC may connect to the authentik database"
}

step "1. Install cert-manager and the Barman Cloud plugin"
helm --kube-context "$context" upgrade --install cert-manager cert-manager \
  --repo https://charts.jetstack.io --version "$CERT_MANAGER_VERSION" \
  --namespace cert-manager --create-namespace --set crds.enabled=true --wait
helm --kube-context "$context" upgrade --install plugin-barman-cloud \
  oci://ghcr.io/cloudnative-pg/charts/plugin-barman-cloud --version "$BARMAN_PLUGIN_CHART_VERSION" \
  --namespace cnpg-system --wait

step "2. Start the object store"
k create namespace "$store_ns"
# The way to the store from here: a port of the node, which Docker lets this machine reach. A
# `kubectl port-forward` hung under the runbook's copies.
node_ip="$(k get nodes -o jsonpath='{.items[0].status.addresses[?(@.type=="InternalIP")].address}')"
store_url="https://$node_ip:30900"
# TLS, or the store takes no encryption key with a file. The certificate is its own authority.
k -n "$store_ns" apply -f - <<YAML
apiVersion: cert-manager.io/v1
kind: Issuer
metadata: { name: selfsigned }
spec: { selfSigned: {} }
---
apiVersion: cert-manager.io/v1
kind: Certificate
metadata: { name: minio }
spec:
  secretName: minio-tls
  # curl refuses a certificate without a subject.
  commonName: minio
  dnsNames: [minio.$store_ns, minio.$store_ns.svc, localhost]
  ipAddresses: [127.0.0.1, $node_ip]
  issuerRef: { name: selfsigned }
YAML
k -n "$store_ns" wait --for=condition=Ready certificate/minio --timeout=300s
k -n "$store_ns" get secret minio-tls -o jsonpath='{.data.tls\.crt}' | base64 -d >"$store_ca"
k -n "$store_ns" apply -f - <<YAML
apiVersion: apps/v1
kind: Deployment
metadata:
  name: minio
spec:
  selector:
    matchLabels: { app: minio }
  template:
    metadata:
      labels: { app: minio }
    spec:
      containers:
        - name: minio
          image: $store_image
          args: ["server", "/data", "--certs-dir", "/certs"]
          env:
            - { name: MINIO_ROOT_USER, value: drill }
            - { name: MINIO_ROOT_PASSWORD, value: "$store_password" }
          readinessProbe:
            httpGet: { path: /minio/health/ready, port: 9000, scheme: HTTPS }
          volumeMounts:
            - { name: data, mountPath: /data }
            - { name: certs, mountPath: /certs, readOnly: true }
      volumes:
        - { name: data, emptyDir: {} }
        - name: certs
          secret:
            secretName: minio-tls
            items:
              - { key: tls.crt, path: public.crt }
              - { key: tls.key, path: private.key }
---
apiVersion: v1
kind: Service
metadata:
  name: minio
spec:
  type: NodePort
  selector: { app: minio }
  ports:
    - { port: 9000, nodePort: 30900 }
YAML
k -n "$store_ns" rollout status deploy/minio --timeout=300s
retry 60 make_bucket

step "3. Both databases with backups off, as today"
helm dependency build infra/helm/beekeepingit >/dev/null
prepare_namespace
# Never an empty database over the bundled one: with its volume there the release is refused.
k -n "$ns" apply -f - <<YAML
apiVersion: v1
kind: PersistentVolumeClaim
metadata: { name: data-authentik-postgresql-0 }
spec:
  accessModes: [ReadWriteOnce]
  resources: { requests: { storage: 1Mi } }
YAML
if refusal="$(install 2>&1)"; then fail "installed over the bundled database's volume"; fi
grep -q data-authentik-postgresql-0 <<<"$refusal" || fail "refused for another reason: $refusal"
k -n "$ns" delete pvc data-authentik-postgresql-0 --timeout=120s
install
wait_ready
sidecars absent || fail "a database has the backup sidecar with backups off"

step "4. Switch backups on and get the first base backups"
install "${on[@]}"
retry 600 sidecars present || fail "a database never got the backup sidecar"
wait_ready
for of in "${clusters[@]}"; do
  retry 600 backup_ended -l "cnpg.io/scheduled-backup=$of-1" || {
    describe_backups
    fail "no base backup of $of ended"
  }
  if ! backup_completed -l "cnpg.io/scheduled-backup=$of-1"; then
    # The immediate backup can reach the database before it restarts with the sidecar. Then the
    # folder has no base backup until the next night, unless one is taken by hand.
    describe_backups
    echo "::warning::the immediate backup of $of failed when backups were switched on; taking one by hand"
    backup_by_hand by-hand "$of"
  fi
  retry 180 sql_is "$of" "SELECT count(*) FROM public.backup_heartbeat" 1 || fail "$of: no heartbeat row"
done
assert_only_authentik

step "4a. Each database has its own keys; the runbook's first backup counts them"
assert_keys_apart
taken="$(switch first-backup 2>&1)" || fail "first-backup: $taken"
echo "$taken"
[ "$(grep -c '^completed:' <<<"$taken")" = 2 ] || fail "first-backup did not count both"
if grep -q warning <<<"$taken"; then fail "the owner's copies were not found"; fi

step "4b. Replace the certificates of the databases, the operator, cert-manager and the plugin"
for part in databases operator cert-manager plugin; do
  infra/cluster/replace-certificates.sh "$ns" "$part" 2>&1 | tee "$saved_home/certificates"
  if grep -q '^warning' "$saved_home/certificates"; then fail "$part: the certificates did not work before"; fi
done
# Backups and the archive work with the new ones; every restore below runs on them too.
wait_ready
for of in "${clusters[@]}"; do backup_by_hand certificates "$of"; done
sql_both "CREATE TABLE public.drill_certificates (id int)"
ship_wal 300

step "5. Write a row on each side of the time to restore to"
sql_both "CREATE TABLE public.drill_marker (id serial, note text NOT NULL)"
sql_both "INSERT INTO public.drill_marker (note) VALUES ('before')"
sleep 3
target="$(now_utc)"
sleep 3
sql_both "INSERT INTO public.drill_marker (note) VALUES ('after')"
ship_wal 300
first_password="$(owner_password)"
first_ak_password="$(ak_password)"
restore=(--set-string global.backups.folder=2 --set-string global.backups.restore.from=1
  --set-string "global.backups.restore.targetTime=$target")

step "6. The cluster is gone; restore it, more slowly than the hooks would wait"
k delete namespace "$ns" --timeout=600s
prepare_namespace
# Nothing new can be scheduled, so the restore waits longer than the grants Job's 300 s.
node="$(k get nodes -o name)"
k cordon "$node"
install "${on[@]}" "${restore[@]}"
hooks="$(helm --kube-context "$context" -n "$ns" get hooks "$release")"
if grep -q post-install <<<"$hooks"; then
  fail "the release has post-install hooks while restoring"
fi
sleep 330
for of in "${clusters[@]}"; do
  ready="$(k -n "$ns" get cluster.postgresql.cnpg.io "$of" -o jsonpath='{.status.readyInstances}')"
  [ "${ready:-0}" = 0 ] || fail "$of came up while nothing could be scheduled"
done
k uncordon "$node"
wait_ready
assert_markers before
[ "$(sql "SELECT count(*) FROM pg_publication WHERE pubname = 'powersync'")" = 1 ] ||
  fail "the powersync publication is missing"
scheduled_backups 2

step "7. Remove restore: the grants Jobs run and every password works"
# The copy brought the old grants with it. Undo some, so that only the Jobs can put them back.
sql "REVOKE CONNECT ON DATABASE beekeepingit FROM powersync, identity_svc"
sql_on "$ak" "GRANT CONNECT ON DATABASE authentik TO PUBLIC"
install "${on[@]}" --set-string global.backups.folder=2
wait_ready
assert_roles_connect
[ "$(owner_password)" != "$first_password" ] || fail "the owner's password was not regenerated"
retry 60 owner_connects || fail "the owner cannot sign in with the password in its Secret"
[ "$(ak_password)" != "$first_ak_password" ] || fail "Authentik's password was not regenerated"
assert_only_authentik

step "8. Restore idle databases to shortly before their newest point"
sql_both "INSERT INTO public.drill_marker (note) VALUES ('second')"
declare -A committed written
for of in "${clusters[@]}"; do
  committed[$of]="$(sql_on "$of" "SELECT floor(extract(epoch FROM clock_timestamp()))")"
  written[$of]="$(current_wal "$of")"
done
sleep 5
target="$(now_utc)"
# From here nothing writes but the heartbeat, and nothing forces the WAL out: archive_timeout does.
for of in "${clusters[@]}"; do
  retry 180 sql_is "$of" "SELECT at > '$target'::timestamptz FROM public.backup_heartbeat" t ||
    fail "$of: no heartbeat after $target"
  segment="$(current_wal "$of")"
  retry 600 archived "$of" "$segment" || fail "the idle $of never archived WAL $segment"
done
# The data that would be lost had the cluster been destroyed just after that commit.
rpo=""
for of in "${clusters[@]}"; do
  at="$(stored_at "$of" 2 "${written[$of]}")" || fail "$of: the store has no WAL ${written[$of]}"
  seconds=$((at - ${committed[$of]}))
  [ "$seconds" -lt 900 ] || fail "$of: the commit reached the store only after $seconds s (limit 900)"
  rpo="$rpo $of ${seconds} s;"
done
delete_databases
install "${on[@]}" --set-string global.backups.folder=3 --set-string global.backups.restore.from=2 \
  --set-string "global.backups.restore.targetTime=$target"
wait_ready
assert_markers before,second
scheduled_backups 3
install "${on[@]}" --set-string global.backups.folder=3
wait_ready
assert_roles_connect
retry 60 owner_connects || fail "the owner cannot sign in after the second restore"
assert_only_authentik

step "9. Switch backups off: nothing fails and nothing more is stored"
# A time that folder 3, written with the first keys, can be restored to after they are replaced.
target3="$(now_utc)"
sleep 3
sql_both "CREATE TABLE public.drill_third (id int)"
ship_wal 300
install --set-string global.backups.folder=3
retry 600 sidecars absent || fail "a database kept the backup sidecar"
wait_ready
for kind in objectstores.barmancloud.cnpg.io scheduledbackups.postgresql.cnpg.io cronjobs; do
  left="$(k -n "$ns" get "$kind" -o name)"
  [ -z "$left" ] || fail "still there with backups off: $left"
done
objects="$(stored_objects)"
for of in "${clusters[@]}"; do
  failures="$(sql_on "$of" "SELECT failed_count FROM pg_stat_archiver")"
  for _ in 1 2 3; do
    sql_on "$of" "INSERT INTO public.drill_marker (note) VALUES ('off')"
    segment="$(current_wal "$of")"
    sql_on "$of" "SELECT pg_switch_wal()" >/dev/null
  done
  retry 180 archived "$of" "$segment" || fail "$of: the archiver is stuck at WAL $segment"
  retry 180 sql_is "$of" "SELECT count(*) FROM pg_ls_dir('pg_wal/archive_status') f WHERE f LIKE '%.ready'" 0 ||
    fail "$of: WAL files wait to be archived and would fill the volume"
  [ "$(sql_on "$of" "SELECT failed_count FROM pg_stat_archiver")" = "$failures" ] ||
    fail "$of: the archiver failed"
done
[ "$(stored_objects)" = "$objects" ] || fail "something was still written to the store"
# The encryption keys are replaced while nothing writes, as after a leak.
for database in app authentik; do put_backup_secret "$database" "${sse_b[$database]}"; done

step "10. Switch backups on again, in a new folder, and restore from it"
# A folder is used once. The databases have by now been restored twice and run without backups.
install "${on[@]}" --set-string global.backups.folder=4
retry 600 sidecars present || fail "a database never got the backup sidecar again"
wait_ready
for of in "${clusters[@]}"; do backup_by_hand again "$of"; done
migrate identity
migrate organizations
# Stand-ins for the two tables of Authentik that the commands read.
sql_on "$ak" "CREATE TABLE authentik_core_user (attributes jsonb NOT NULL);
  CREATE TABLE authentik_events_event (action text NOT NULL, created timestamptz NOT NULL DEFAULT now());
  INSERT INTO authentik_core_user SELECT jsonb_build_object('upn', 'sub-' || n)
    FROM unnest(ARRAY['alice','bob','carol','dave','erin']) n"
# Organization A at the time restored to: alice (admin), bob, carol (removed), dave and erin.
sql "$(organization_row b1 A)
  $(user_row a1 alice) $(user_row a2 bob) $(user_row a3 carol) $(user_row a4 dave) $(user_row a5 erin)
  $(member_row c1 b1 a1 admin active) $(member_row c2 b1 a2 admin active) $(member_row c3 b1 a3 user removed)
  $(member_row c4 b1 a4 user active) $(member_row c5 b1 a5 user active)
  $(invitation_row d1 heidi) $(invitation_row d2 ivan) $(invitation_row d3 judy)"
sql_both "INSERT INTO public.drill_marker (note) VALUES ('on-again')"
sleep 3
target="$(now_utc)"
sleep 3
sql_both "INSERT INTO public.drill_marker (note) VALUES ('late')"
# Since then: carol is back, erin is removed, bob is an admin no more, frank made organization B and
# dave moved to it, gina made organization C, which the owner will not name, heidi's invitation was
# revoked, ivan used his, and a migration added columns.
sql "ALTER TABLE identity.users ADD COLUMN drill_added text NOT NULL DEFAULT 'new';
  ALTER TABLE organizations.memberships ADD COLUMN drill_added text;
  ALTER TABLE organizations.invitations ADD COLUMN drill_added text;
  UPDATE organizations.memberships SET role = 'user', updated_at = now() WHERE id = '$(id c2)';
  UPDATE organizations.invitations SET status = 'revoked', updated_at = now() WHERE id = '$(id d1)';
  UPDATE organizations.invitations SET status = 'accepted', updated_at = now() WHERE id = '$(id d2)';
  UPDATE organizations.memberships SET status = 'active', updated_at = now() WHERE id = '$(id c3)';
  $(audit_row organizations b1 membership c3 update)
  UPDATE organizations.memberships SET status = 'removed', updated_at = now() WHERE id IN ('$(id c4)', '$(id c5)');
  $(audit_row organizations b1 membership c4 update)
  $(audit_row organizations b1 membership c5 update)
  $(user_row a6 frank) $(audit_row identity "" user a6 create)
  $(organization_row b2 B) $(audit_row organizations b2 organization b2 create)
  $(member_row c6 b2 a6 admin active) $(audit_row organizations b2 membership c6 create)
  $(member_row c7 b2 a4 user active) $(audit_row organizations b2 membership c7 create)
  $(user_row a7 gina) $(organization_row b3 C) $(audit_row organizations b3 organization b3 create)
  $(member_row c8 b3 a7 admin active)"
ship_wal 300

switch restore-check 5 4 "$target"
refused "no finished base backup" restore-check 5 4 2020-01-01T00:00:00Z
refused "without a gap" restore-check 5 4 2099-01-01T00:00:00Z
refused "already used" restore-check 3 4 "$target"
checked="$(switch restore-check 5 4 "$target")"
if grep -q "not checked" <<<"$checked"; then fail "restore-check did not ask the databases"; fi
refused "still there" gone

# Stand-ins for the services, which this cluster does not run: `stop` takes them away first.
for name in identity powersync; do
  k -n "$ns" apply -f - >/dev/null <<YAML
apiVersion: apps/v1
kind: Deployment
metadata:
  name: $name
  labels: { app.kubernetes.io/part-of: beekeepingit, app.kubernetes.io/name: $name }
spec:
  selector: { matchLabels: { app.kubernetes.io/name: $name } }
  template:
    metadata:
      labels: { app.kubernetes.io/part-of: beekeepingit, app.kubernetes.io/name: $name }
    spec:
      containers: [{ name: pause, image: "rancher/mirrored-pause:3.6" }]
YAML
  k -n "$ns" rollout status "deployment/$name" --timeout=300s
done
refused "stop" save
# A migrate Job that failed leaves its pod behind, which writes nothing.
k -n "$ns" apply -f - >/dev/null <<YAML
apiVersion: batch/v1
kind: Job
metadata:
  name: identity-migrate
  labels: { app.kubernetes.io/part-of: beekeepingit, app.kubernetes.io/name: identity-migrate }
spec:
  backoffLimit: 0
  template:
    metadata:
      labels: { app.kubernetes.io/part-of: beekeepingit, app.kubernetes.io/name: identity-migrate }
    spec:
      restartPolicy: Never
      containers: [{ name: fails, image: "rancher/mirrored-library-busybox:1.37.0", command: ["false"] }]
YAML
k -n "$ns" wait --for=condition=Failed job/identity-migrate --timeout=300s
switch stop
suspended() { k -n "$ns" get cronjob "$cluster-heartbeat" -o 'jsonpath={.spec.suspend}'; }
[ "$(suspended)" = true ] || fail "stop left a CronJob running"
switch save
saved="$(echo "$saved_home"/beekeepingit-restore/*)"

watch_sees 4

# The leak: the folder as it was at this time is what the runbook gets back.
sleep 2
before_leak="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
sleep 2
overwrite_folder 4
# The rubbish is not encrypted, so the check stops when it reads it.
refused "another encryption key" restore-check 5 4 "$target"
get_back 4 "$before_leak" b b
switch restore-check 5 4-clean "$target"
# Folder 3 was written with the first keys: copied with them on one side and today's on the other, it
# can be restored again; as it is, it cannot.
get_back 3 "$(date -u +%Y-%m-%dT%H:%M:%SZ)" a b
switch restore-check 5 3-clean "$target3"
refused "another encryption key" restore-check 5 3 "$target3"

size="$(sql "SELECT pg_size_pretty(pg_database_size(current_database()))")"
ak_size="$(sql_on "$ak" "SELECT pg_size_pretty(pg_database_size(current_database()))")"
restore_started=$SECONDS
delete_databases
switch gone
# Another key in the Secret, with nothing running that could write with it.
put_backup_secret app "${sse_a[app]}"
refused "another encryption key" restore-check 5 4-clean "$target"
put_backup_secret app "${sse_b[app]}"
switch restore-check 5 4-clean "$target"
install "${on[@]}" --set-string global.backups.folder=5 --set-string global.backups.restore.from=4-clean \
  --set-string "global.backups.restore.targetTime=$target"
# What `stop` suspended runs again once the release is applied: the chart says `suspend: false`.
[ "$(suspended)" = false ] || fail "the CronJob stayed suspended after the release was applied"
wait_ready
assert_markers before,second,off,off,off,on-again
rto=$((SECONDS - restore_started))
[ "$rto" -lt 1800 ] || fail "the data was back only after $rto s (limit 1800)"
{
  echo "### Backup drill, idle databases of $size (app) and $ak_size (Authentik)"
  echo "- From a commit to its WAL file in the store:$rpo limit 900 s."
  echo "- From deleting the databases to the data being back: $rto s, limit 1800 s."
} | tee -a "${GITHUB_STEP_SUMMARY:-/dev/null}"
scheduled_backups 5
switch restored

step "10b. Bring back the organizations made since the time restored to"
[ "$(active_members)" = "alice@A,bob@A,dave@A,erin@A" ] || fail "unexpected members after the restore: $(active_members)"
differences="$(switch differences "$saved" 2>&1)"
echo "$differences"
grep -q "left out of saved_users: drill_added" <<<"$differences" || fail "the added column was not reported"
# Each as "what the restored database says | what was saved".
expect_difference() {
  grep -qE "$1@example.test .*\| $2 +\| $3 *$" <<<"$differences" || fail "differences: $1 is not '$2' then '$3'"
}
expect_difference bob "admin active" "user active"
expect_difference carol "user removed" "user active"
expect_difference erin "user active" "user removed"
expect_difference frank "no row" "admin active"
expect_difference gina "no row" "admin active"
expect_difference dave "user active" "user removed"
expect_difference dave "no row" "user active"
if grep -q "alice@example.test" <<<"$differences"; then fail "differences lists alice, who did not change"; fi
before="$(rows)"
refused "nothing was changed" bring-back "$saved" "$(id b2)" "$(id ff)"
[ "$(rows)" = "$before" ] || fail "a refused bring-back changed rows"
switch bring-back "$saved" "$(id b2)" "$(id b1)"
# carol is back in A, dave moved to B with its new admin; erin's removal is redone in the app, and C
# was not named.
[ "$(active_members)" = "alice@A,bob@A,carol@A,dave@B,erin@A,frank@B" ] ||
  fail "unexpected members: $(active_members)"
[ "$(sql "SELECT status FROM organizations.memberships WHERE id = '$(id c4)'")" = removed ] ||
  fail "dave is still in organization A"
[ "$(sql "SELECT count(*) FROM organizations.organizations")" = 2 ] || fail "organization C was brought back"
[ "$(sql "SELECT count(*) FROM identity.users WHERE name = 'gina'")" = 0 ] || fail "gina was brought back"
audited="$(sql "SELECT string_agg(right(entity_id::text, 2), ',' ORDER BY entity_id) FROM organizations.audit_log")"
[ "$audited" = "b2,c3,c4,c6,c7" ] || fail "unexpected history: $audited"
[ "$(sql "SELECT count(*) FROM identity.audit_log")" = 1 ] || fail "frank's history is missing"
before="$(rows)"
switch bring-back "$saved" "$(id b2)" "$(id b1)"
[ "$(rows)" = "$before" ] || fail "a second bring-back changed rows"
[ "$(invitations)" = "heidi pending,ivan pending,judy pending" ] || fail "unexpected invitations: $(invitations)"
# As an organization deleted since the time restored to comes back: `save` holds neither it nor its
# invitation.
sql "$(organization_row b9 D)
  INSERT INTO organizations.invitations (id, organization_id, email, invited_by)
  VALUES ('$(id d9)', '$(id b9)', 'zed@example.test', '$(id a1)');"
grep -q "$(id b9)" <<<"$(switch differences "$saved" 2>&1)" || fail "differences does not list the deleted organization"
switch close-invitations "$saved"
[ "$(invitations)" = "heidi revoked,ivan accepted,judy pending,zed revoked" ] || fail "unexpected invitations: $(invitations)"
[ "$(sql "SELECT count(*) FROM organizations.audit_log WHERE entity_type = 'invitation' AND change->'status'->>'from' = 'pending'")" = 3 ] ||
  fail "the closed invitations have no history"
# As after a lost cluster, with nothing saved.
switch close-invitations all
[ "$(invitations)" = "heidi revoked,ivan accepted,judy revoked,zed revoked" ] || fail "unexpected invitations: $(invitations)"

step "11. Turn Authentik's own database off and on again: Helm does not delete it"
# Backups off first, so that the database that stays behind needs nothing of the release.
install --set-string global.backups.folder=5
retry 600 sidecars absent || fail "a database kept the backup sidecar"
refused "no restore set" restored
refused "nothing is written back" bring-back "$saved" "$(id b2)"
refused "nothing is written back" close-invitations all
wait_ready
install --set-string global.backups.folder=5 --set global.authentikCnpgCluster=false
k -n "$ns" get cluster.postgresql.cnpg.io "$ak" -o name >/dev/null || fail "Helm deleted $ak"
install --set-string global.backups.folder=5
wait_ready
assert_markers before,second,off,off,off,on-again
assert_only_authentik

echo "::endgroup::"
echo "backup, restore, switching off and on again all passed"
