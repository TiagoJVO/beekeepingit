#!/usr/bin/env bash
# A stopped PowerSync must not hold WAL without end: past max_slot_wal_keep_size its replication slot
# is lost, and PowerSync then makes a new one and copies again (NFR-DR-1). Run by helm-e2e.yml.
#
#   infra/ci/powersync-slot-test.sh <namespace>
#
# For a throwaway cluster with the chart's 1Gi database: it stops PowerSync, writes 640MB of WAL and
# leaves every device to download everything again.
set -euo pipefail

ns="${1:?usage: $0 <namespace>}"
selector=app.kubernetes.io/name=powersync

fail() {
  echo "::error::$ns: $*"
  exit 1
}

pod="$(kubectl -n "$ns" get pod -l cnpg.io/cluster=beekeepingit-postgres,cnpg.io/instanceRole=primary \
  -o jsonpath='{.items[0].metadata.name}')"
deployment="$(kubectl -n "$ns" get deployment -l "$selector" -o name)"

sql() { # <database>, statements on stdin
  kubectl -n "$ns" exec -i "$pod" -c postgres -- psql -U postgres -d "$1" -qtAX -v ON_ERROR_STOP=1
}

# The slot of the copy that PowerSync serves, once that copy is complete. Empty until then.
serving_slot() {
  echo "SELECT slot_name FROM powersync.sync_rules WHERE state = 'ACTIVE' AND snapshot_done" |
    sql powersync_storage
}

slot() { # <name> <column>
  echo "SELECT $2 FROM pg_replication_slots WHERE slot_name = '$1'" | sql beekeepingit
}

wait_for() { # <seconds> <what> <command...>
  local deadline=$((SECONDS + $1)) what="$2"
  shift 2
  until "$@"; do
    if [ "$SECONDS" -ge "$deadline" ]; then
      echo 'SELECT * FROM pg_replication_slots' | sql beekeepingit || true
      kubectl -n "$ns" logs "$deployment" --tail=50 || true
      fail "$what"
    fi
    sleep 5
  done
}

limit="$(echo 'SHOW max_slot_wal_keep_size' | sql beekeepingit)"
[ "$limit" = 512MB ] || fail "max_slot_wal_keep_size is '$limit', expected 512MB"

# A slot that is lost before the first copy ends never recovers, so the copy comes first.
copied() {
  old="$(serving_slot)" && [ -n "$old" ] && [ "$(slot "$old" active)" = t ]
}
wait_for 300 "PowerSync has no complete copy with an active slot" copied
echo "PowerSync serves from the slot $old"

trap 'kubectl -n "$ns" scale "$deployment" --replicas=1' EXIT
kubectl -n "$ns" scale "$deployment" --replicas=0
kubectl -n "$ns" wait --for=delete pod -l "$selector" --timeout=120s
idle() { [ "$(slot "$old" active)" = f ]; }
wait_for 60 "the slot stays active without a PowerSync pod" idle

segment="$(slot "$old" 'pg_walfile_name(restart_lsn)')"
[ -n "$segment" ] || fail "the slot holds no WAL"

# 40 segments of 16MB. A switch does nothing in a segment with nothing in it, hence the message.
for _ in $(seq 40); do
  echo "SELECT pg_logical_emit_message(false, 'slot-test', 'x'); SELECT pg_switch_wal();"
done | sql beekeepingit >/dev/null

# Postgres reuses old segments, so the size of pg_wal says nothing: look for the one the slot held.
# It stays until it is archived, hence more than one checkpoint.
dropped() {
  echo 'CHECKPOINT' | sql beekeepingit
  [ "$(slot "$old" "wal_status || ' ' || invalidation_reason")" = "lost wal_removed" ] &&
    [ "$(echo "SELECT count(*) FROM pg_ls_waldir() WHERE name = '$segment'" | sql beekeepingit)" = 0 ]
}
wait_for 120 "the slot $old is not lost, or the WAL it held (segment $segment) is still there" dropped
echo "the slot $old is lost and its WAL is gone"

kubectl -n "$ns" scale "$deployment" --replicas=1
recovered() {
  new="$(serving_slot)" && [ -n "$new" ] && [ "$new" != "$old" ] &&
    [ "$(echo "SELECT string_agg(slot_name || ' ' || active || ' ' || (wal_status <> 'lost'), ',')
             FROM pg_replication_slots" | sql beekeepingit)" = "$new true true" ]
}
wait_for 420 "PowerSync did not copy again into a new slot, as the only one left" recovered
kubectl -n "$ns" rollout status "$deployment" --timeout=180s
echo "ok: PowerSync copied again and serves from the slot $new"
