#!/usr/bin/env bash
# Back up the app database and Authentik's, restore them, switch backups off and on again, on a
# throwaway k3d cluster with an object store inside it (NFR-DR-1, #92). Run by backup-drill.yml
# after infra/cluster/up.sh.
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
# Ends the current WAL file of both databases and waits until the store has it.
ship_wal() {
  local of segment
  for of in "${clusters[@]}"; do
    segment="$(current_wal "$of")"
    sql_on "$of" "SELECT pg_switch_wal()" >/dev/null
    retry "$1" archived "$of" "$segment" || fail "$of: WAL $segment was never archived"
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

# The postgres and authentik charts. Arguments are added to the helm command.
install() {
  local chart off=()
  for chart in mailpit minio gateway powersync services pwa admin; do
    off+=(--set "$chart.enabled=false")
  done
  helm --kube-context "$context" upgrade --install "$release" infra/helm/beekeepingit \
    -f infra/helm/beekeepingit/environments/dev.yaml \
    --set "global.namespace=$ns" "${off[@]}" \
    --set postgres.backup.bucket=drill \
    --set "postgres.backup.endpointURL=http://minio.$store_ns:9000" \
    --set-string 'postgres.backup.heartbeatSchedule=* * * * *' \
    --namespace "$ns" --timeout 10m "$@"
}
on=(--set global.backups.enabled=true)

# The namespace with what the chart expects to find: the credentials, and here a way to the store,
# which in the cloud is port 443 and already open (allow-cnpg-instance-plumbing).
prepare_namespace() {
  k create namespace "$ns"
  k -n "$ns" create secret generic beekeepingit-backup-credentials \
    --from-literal=ACCESS_KEY_ID=drill --from-literal="ACCESS_SECRET_KEY=$store_password"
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

store_exec() { k -n "$store_ns" exec deploy/minio -- "$@"; }
make_bucket() {
  store_exec mc alias set local http://localhost:9000 drill "$store_password" >/dev/null &&
    store_exec mc mb --ignore-existing local/drill
}
stored_objects() { store_exec mc ls --recursive local/drill | wc -l; }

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
          args: ["server", "/data"]
          env:
            - { name: MINIO_ROOT_USER, value: drill }
            - { name: MINIO_ROOT_PASSWORD, value: "$store_password" }
          readinessProbe:
            httpGet: { path: /minio/health/ready, port: 9000 }
          volumeMounts:
            - { name: data, mountPath: /data }
      volumes:
        - { name: data, emptyDir: {} }
---
apiVersion: v1
kind: Service
metadata:
  name: minio
spec:
  selector: { app: minio }
  ports:
    - { port: 9000 }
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
trap 'k uncordon "$node" >/dev/null 2>&1 || true' EXIT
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
sleep 5
target="$(now_utc)"
# From here nothing writes but the heartbeat, and nothing forces the WAL out: archive_timeout does.
for of in "${clusters[@]}"; do
  retry 180 sql_is "$of" "SELECT at > '$target'::timestamptz FROM public.backup_heartbeat" t ||
    fail "$of: no heartbeat after $target"
  segment="$(current_wal "$of")"
  retry 600 archived "$of" "$segment" || fail "the idle $of never archived WAL $segment"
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

step "10. Switch backups on again, in a new folder, and restore from it"
# A folder is used once. The databases have by now been restored twice and run without backups.
install "${on[@]}" --set-string global.backups.folder=4
retry 600 sidecars present || fail "a database never got the backup sidecar again"
wait_ready
for of in "${clusters[@]}"; do backup_by_hand again "$of"; done
sql_both "INSERT INTO public.drill_marker (note) VALUES ('on-again')"
sleep 3
target="$(now_utc)"
sleep 3
sql_both "INSERT INTO public.drill_marker (note) VALUES ('late')"
ship_wal 300
delete_databases
install "${on[@]}" --set-string global.backups.folder=5 --set-string global.backups.restore.from=4 \
  --set-string "global.backups.restore.targetTime=$target"
wait_ready
assert_markers before,second,off,off,off,on-again

step "11. Turn Authentik's own database off and on again: Helm does not delete it"
# Backups off first, so that the database that stays behind needs nothing of the release.
install --set-string global.backups.folder=5
retry 600 sidecars absent || fail "a database kept the backup sidecar"
wait_ready
install --set-string global.backups.folder=5 --set global.authentikCnpgCluster=false
k -n "$ns" get cluster.postgresql.cnpg.io "$ak" -o name >/dev/null || fail "Helm deleted $ak"
install --set-string global.backups.folder=5
wait_ready
assert_markers before,second,off,off,off,on-again
assert_only_authentik

echo "::endgroup::"
echo "backup, restore, switching off and on again all passed"
