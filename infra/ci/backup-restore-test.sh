#!/usr/bin/env bash
# Back up the app database, restore it, switch backups off and on again, on a throwaway k3d cluster
# with an object store inside it (NFR-DR-1, #92). Run by backup-drill.yml after infra/cluster/up.sh.
#
# The postgres chart is installed alone, with its network policies. A failure names the step.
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

# As superuser, in the application database.
sql() {
  k -n "$ns" exec "$cluster-1" -c postgres -- \
    psql -U postgres -d beekeepingit -qtAX -v ON_ERROR_STOP=1 -c "$1"
}
sql_is() { [ "$(sql "$1" 2>/dev/null)" = "$2" ]; }
now_utc() { sql "SELECT to_char(clock_timestamp() AT TIME ZONE 'UTC', 'YYYY-MM-DD\"T\"HH24:MI:SS.US\"Z\"')"; }
markers() { sql "SELECT string_agg(note, ',' ORDER BY id) FROM public.drill_marker"; }
current_wal() { sql "SELECT pg_walfile_name(pg_current_wal_lsn())"; }
archived() { sql_is "SELECT last_archived_wal >= '$1' FROM pg_stat_archiver" t; }

sidecar() {
  local names
  names="$(k -n "$ns" get pod "$cluster-1" \
    -o jsonpath='{.spec.initContainers[*].name} {.spec.containers[*].name}' 2>/dev/null)" || return 1
  case " $names " in
    *" plugin-barman-cloud "*) [ "$1" = present ] ;;
    *) [ "$1" = absent ] ;;
  esac
}

wait_ready() {
  k -n "$ns" wait --for=condition=Ready "cluster.postgresql.cnpg.io/$cluster" --timeout=900s
  k -n "$ns" wait --for=condition=Ready "pod/$cluster-1" --timeout=300s
  retry 120 sql_is 'SELECT 1' 1
}

# The postgres chart alone, as in cnpg-operator.yml. Arguments are added to the helm command.
install() {
  local chart off=()
  for chart in authentik mailpit minio gateway powersync services pwa admin; do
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
    matchLabels:
      cnpg.io/cluster: $cluster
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

# A base backup taken by hand, under the given name, and waited for.
backup_by_hand() {
  k -n "$ns" apply -f - <<YAML
apiVersion: postgresql.cnpg.io/v1
kind: Backup
metadata:
  name: $1
  labels: { drill: $1 }
spec:
  cluster: { name: $cluster }
  method: plugin
  pluginConfiguration: { name: barman-cloud.cloudnative-pg.io }
YAML
  if ! retry 600 backup_ended -l "drill=$1" || ! backup_completed -l "drill=$1"; then
    describe_backups
    fail "the backup taken by hand did not complete"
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

step "3. A database with backups off, as today"
helm dependency build infra/helm/beekeepingit >/dev/null
prepare_namespace
install
wait_ready
sidecar absent || fail "the database has the backup sidecar with backups off"

step "4. Switch backups on and get the first base backup"
install "${on[@]}"
retry 600 sidecar present || fail "the database never got the backup sidecar"
wait_ready
retry 600 backup_ended -l "cnpg.io/scheduled-backup=$cluster-1" || {
  describe_backups
  fail "no base backup ended"
}
if ! backup_completed -l "cnpg.io/scheduled-backup=$cluster-1"; then
  # The immediate backup can reach the database before it restarts with the sidecar. Then the
  # folder has no base backup until the next night, unless one is taken by hand.
  describe_backups
  echo "::warning::the immediate backup failed when backups were switched on; taking one by hand"
  backup_by_hand by-hand
fi
retry 180 sql_is "SELECT count(*) FROM public.backup_heartbeat" 1 || fail "no heartbeat row"

step "5. Write a row on each side of the time to restore to"
sql "CREATE TABLE public.drill_marker (id serial, note text NOT NULL)"
sql "INSERT INTO public.drill_marker (note) VALUES ('before')"
sleep 3
target="$(now_utc)"
sleep 3
sql "INSERT INTO public.drill_marker (note) VALUES ('after')"
segment="$(current_wal)"
sql "SELECT pg_switch_wal()" >/dev/null
retry 300 archived "$segment" || fail "WAL $segment was never archived"
first_password="$(owner_password)"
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
ready="$(k -n "$ns" get cluster.postgresql.cnpg.io "$cluster" -o jsonpath='{.status.readyInstances}')"
[ "${ready:-0}" = 0 ] || fail "the database came up while nothing could be scheduled"
k uncordon "$node"
wait_ready
[ "$(markers)" = before ] || fail "restored to $target, expected only 'before', got '$(markers)'"
[ "$(sql "SELECT count(*) FROM pg_publication WHERE pubname = 'powersync'")" = 1 ] ||
  fail "the powersync publication is missing"
retry 600 backup_completed -l "cnpg.io/scheduled-backup=$cluster-2" || {
  describe_backups
  fail "the restored database got no base backup in its new folder"
}

step "7. Remove restore: the grants Jobs run and every password works"
# The copy brought the old grants with it. Take two away, so that only the Job can give them back.
sql "REVOKE CONNECT ON DATABASE beekeepingit FROM powersync, identity_svc"
install "${on[@]}" --set-string global.backups.folder=2
wait_ready
assert_roles_connect
[ "$(owner_password)" != "$first_password" ] || fail "the owner's password was not regenerated"
retry 60 owner_connects || fail "the owner cannot sign in with the password in its Secret"

step "8. Restore an idle database to shortly before its newest point"
sql "INSERT INTO public.drill_marker (note) VALUES ('second')"
sleep 5
target="$(now_utc)"
# From here nothing writes but the heartbeat, and nothing forces the WAL out: archive_timeout does.
retry 180 sql_is "SELECT at > '$target'::timestamptz FROM public.backup_heartbeat" t ||
  fail "no heartbeat after $target"
segment="$(current_wal)"
retry 600 archived "$segment" || fail "the idle database never archived WAL $segment"
# The database is deleted while the release stays, as with a suspended Flux.
k -n "$ns" delete cluster.postgresql.cnpg.io "$cluster" --timeout=300s
k -n "$ns" wait --for=delete "pod/$cluster-1" "pvc/$cluster-1" --timeout=300s
install "${on[@]}" --set-string global.backups.folder=3 --set-string global.backups.restore.from=2 \
  --set-string "global.backups.restore.targetTime=$target"
wait_ready
[ "$(markers)" = before,second ] || fail "expected 'before,second', got '$(markers)'"
retry 600 backup_completed -l "cnpg.io/scheduled-backup=$cluster-3" || {
  describe_backups
  fail "the restored database got no base backup in its new folder"
}
install "${on[@]}" --set-string global.backups.folder=3
wait_ready
assert_roles_connect
retry 60 owner_connects || fail "the owner cannot sign in after the second restore"

step "9. Switch backups off: nothing fails and nothing more is stored"
install --set-string global.backups.folder=3
retry 600 sidecar absent || fail "the database kept the backup sidecar"
wait_ready
for kind in objectstores.barmancloud.cnpg.io scheduledbackups.postgresql.cnpg.io cronjobs; do
  left="$(k -n "$ns" get "$kind" -o name)"
  [ -z "$left" ] || fail "still there with backups off: $left"
done
failures="$(sql "SELECT failed_count FROM pg_stat_archiver")"
objects="$(stored_objects)"
for _ in 1 2 3; do
  sql "INSERT INTO public.drill_marker (note) VALUES ('off')"
  segment="$(current_wal)"
  sql "SELECT pg_switch_wal()" >/dev/null
done
retry 180 archived "$segment" || fail "the archiver is stuck at WAL $segment"
retry 180 sql_is "SELECT count(*) FROM pg_ls_dir('pg_wal/archive_status') f WHERE f LIKE '%.ready'" 0 ||
  fail "WAL files wait to be archived and would fill the volume"
[ "$(sql "SELECT failed_count FROM pg_stat_archiver")" = "$failures" ] || fail "the archiver failed"
[ "$(stored_objects)" = "$objects" ] || fail "something was still written to the store"

step "10. Switch backups on again, in a new folder, and restore from it"
# A folder is used once. The database has by now been restored twice and run without backups.
install "${on[@]}" --set-string global.backups.folder=4
retry 600 sidecar present || fail "the database never got the backup sidecar again"
wait_ready
backup_by_hand by-hand-again
sql "INSERT INTO public.drill_marker (note) VALUES ('on-again')"
sleep 3
target="$(now_utc)"
sleep 3
sql "INSERT INTO public.drill_marker (note) VALUES ('late')"
segment="$(current_wal)"
sql "SELECT pg_switch_wal()" >/dev/null
retry 300 archived "$segment" || fail "WAL $segment was never archived"
k -n "$ns" delete cluster.postgresql.cnpg.io "$cluster" --timeout=300s
k -n "$ns" wait --for=delete "pod/$cluster-1" "pvc/$cluster-1" --timeout=300s
install "${on[@]}" --set-string global.backups.folder=5 --set-string global.backups.restore.from=4 \
  --set-string "global.backups.restore.targetTime=$target"
wait_ready
[ "$(markers)" = before,second,off,off,off,on-again ] ||
  fail "restored from the folder of the second switch-on, got '$(markers)'"

echo "::endgroup::"
echo "backup, restore, switching off and on again all passed"
