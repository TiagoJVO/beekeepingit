#!/usr/bin/env bash
# Behaviour suite for the DNS half of the Scaleway teardown scripts (#614,
# NFR-SEC-1): infra/cluster/scaleway-{scale-down,down}.sh must remove the
# Cloudflare A records bring-up creates, BEFORE the LoadBalancer IP they point
# at goes back to Scaleway's pool.
#
# Every way this can stop working is quiet — the pause still "succeeds", the
# site is down either way, and the names just keep pointing at an address
# somebody else can be given. The scripts only ever run against a real, billed
# cluster, so nothing else in CI would execute them at all.
#
# Deterministic and offline: `curl`, `scw`, `kubectl`, `helm` and `flux` are
# stubs that keep a tiny fake cloud in a temp dir and log every call in order.
# The scripts are COPIED there, so a developer's infra/cluster/.env is never
# loaded and no real credential or API is involved.
#
# Run by `task repo:scaleway-dns-teardown` -> `task repo:lint`. Needs `jq`, as
# the scripts themselves do.
# Exit codes: 0 = the scripts behave, 1 = a case did not.
set -euo pipefail

repo_root="$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)"
command -v jq >/dev/null 2>&1 || {
  echo "✗ [scaleway-dns-teardown-test] 'jq' not found on PATH" >&2
  exit 1
}

tmp="$(mktemp -d)"
trap 'rm -rf "${tmp}"' EXIT

mkdir -p "${tmp}/bin" "${tmp}/cluster" "${tmp}/home/.config/scw"
cp "${repo_root}"/infra/cluster/*.sh "${tmp}/cluster/"
: >"${tmp}/home/.config/scw/config.yaml"

# --- the fake cloud ---------------------------------------------------------
# $FAKE/records  one `id|type|name|content` line per DNS record
# $FAKE/lb_ip    the LoadBalancer Service's IP; absent = no such Service
# $FAKE/pool     present = the cluster has a node pool (so its API resolves)
# $FAKE/cluster  present = the cluster exists
# $FAKE/held     IPs Scaleway still has allocated to this project's LBs
# $FAKE/log      every mutating call, in order

cat >"${tmp}/bin/curl" <<'STUB'
#!/usr/bin/env bash
set -euo pipefail
method=GET url="" data="" auth=""
for arg in "$@"; do
  case "$arg" in *s3cret-token*) echo "TOKEN ON ARGV" >>"$FAKE/log" ;; esac
done
while [ $# -gt 0 ]; do
  case "$1" in
    -X) method="$2"; shift ;;
    -H) case "$2" in @*) auth="$(cat "${2#@}")" ;; esac; shift ;;
    --data) data="$2"; shift ;;
    https://*) url="$1" ;;
  esac
  shift
done
[ "$method" = GET ] || echo "curl $method ${url##*/}" >>"$FAKE/log"
if [ -n "${CF_DOWN:-}" ] || [ "$auth" != "Authorization: Bearer s3cret-token" ]; then
  echo "curl: (22) The requested URL returned error: 503" >&2
  exit 22
fi
case "$url" in
  https://api.cloudflare.com/client/v4/zones/zone1/dns_records*) ;;
  *) echo "unexpected URL $url" >&2; exit 22 ;;
esac
case "$method" in
  GET)
    if [ -n "${CF_UNSUCCESSFUL:-}" ]; then echo '{"success":false,"result":null}'; exit 0; fi
    # CF_IGNORE_FILTER: answer with the whole zone, as an API that stopped
    # honouring ?name= would — the caller must not trust the filter blindly.
    want="${url##*name=}" out=""
    while IFS='|' read -r id type name content; do
      [ -n "$id" ] || continue
      if [ -z "${CF_IGNORE_FILTER:-}" ] && { [ "$name" != "$want" ] || [ "$type" != A ]; }; then continue; fi
      out="$out${out:+,}{\"id\":\"$id\",\"type\":\"$type\",\"name\":\"$name\",\"content\":\"$content\"}"
    done <"$FAKE/records"
    echo "{\"success\":true,\"result\":[$out]}"
    ;;
  DELETE)
    id="${url##*/}"
    if [ "$id" = "${CF_FAIL_DELETE:-}" ]; then echo "curl: (22) error: 500" >&2; exit 22; fi
    grep -v "^$id|" "$FAKE/records" >"$FAKE/records.new" || true
    mv "$FAKE/records.new" "$FAKE/records"
    echo '{"success":true}'
    ;;
  POST)
    echo "$data" | jq -r '"new-" + .name + "|" + .type + "|" + .name + "|" + .content' >>"$FAKE/records"
    ;;
  PATCH)
    id="${url##*/}" ip="$(echo "$data" | jq -r .content)"
    awk -F'|' -v OFS='|' -v id="$id" -v ip="$ip" '$1 == id { $4 = ip } { print }' \
      "$FAKE/records" >"$FAKE/records.new"
    mv "$FAKE/records.new" "$FAKE/records"
    ;;
esac
STUB

cat >"${tmp}/bin/scw" <<'STUB'
#!/usr/bin/env bash
set -euo pipefail
case "$*" in
  "k8s cluster list "*)
    [ -z "${SCW_DOWN:-}" ] || { echo "scw: denied" >&2; exit 1; }
    [ ! -e "$FAKE/cluster" ] || echo cluster-id ;;
  "k8s kubeconfig install "*) ;;
  "k8s pool list "*) [ ! -e "$FAKE/pool" ] || echo pool-id ;;
  "k8s pool delete "*) echo "scw pool delete" >>"$FAKE/log"; rm -f "$FAKE/pool" ;;
  "k8s pool update "*) ;;
  "k8s pool create "*) echo "scw pool create" >>"$FAKE/log"; : >"$FAKE/pool" ;;
  "k8s cluster delete "*) echo "scw cluster delete" >>"$FAKE/log"; rm -f "$FAKE/cluster" "$FAKE/pool" "$FAKE/lb_ip" ;;
  "lb ip list "*)
    [ -z "${SCW_LB_DOWN:-}" ] || { echo "scw: denied" >&2; exit 1; }
    cat "$FAKE/held" ;;
  *) echo "unexpected: scw $*" >&2; exit 1 ;;
esac
STUB

cat >"${tmp}/bin/kubectl" <<'STUB'
#!/usr/bin/env bash
set -euo pipefail
if [ "$1" = config ]; then echo fake-context; exit 0; fi
# At 0 pools the cluster's API name stops resolving (#554).
if [ ! -e "$FAKE/pool" ] || [ -n "${KUBE_DOWN:-}" ]; then
  echo "dial tcp: lookup cluster-id.api.k8s.fr-par.scw.cloud: no such host" >&2
  exit 1
fi
case "$*" in
  "get svc -A "*loadBalancer.ingress*) if [ -e "$FAKE/lb_ip" ]; then cat "$FAKE/lb_ip"; fi ;;
  "get svc -A "*) [ ! -e "$FAKE/lb_ip" ] || echo traefik/traefik ;;
  "-n traefik get svc traefik "*) cat "$FAKE/lb_ip" ;;
  "-n traefik delete svc traefik "*) echo "kubectl delete svc" >>"$FAKE/log"; rm -f "$FAKE/lb_ip" ;;
  "get nodes -o name") echo node/n1 ;;
  "get nodes --no-headers") echo "n1 Ready" ;;
  cordon* | uncordon* | drain* | cluster-info | "get pvc "*) ;;
  *) echo "unexpected: kubectl $*" >&2; exit 1 ;;
esac
STUB

# Installing Traefik is what gets a LoadBalancer — with a fresh IP every time.
cat >"${tmp}/bin/helm" <<'STUB'
#!/usr/bin/env bash
case "$*" in "upgrade --install traefik "*) echo 198.51.100.99 >"$FAKE/lb_ip" ;; esac
STUB
printf '#!/usr/bin/env bash\n' >"${tmp}/bin/flux"
chmod +x "${tmp}"/bin/*

# --- harness ----------------------------------------------------------------
failures=0
cases=0
name=""
lb=203.0.113.10
app=app.example.test
auth=auth.app.example.test
admin=admin.app.example.test

fail() {
  printf '✗ [scaleway-dns-teardown-test] %s: %s\n' "${name}" "$1" >&2
  failures=$((failures + 1))
}

# scenario <name> — a running environment: cluster, pool, LoadBalancer, its
# three A records, and neighbours in the same zone that must survive anything.
scenario() {
  name="$1"
  cases=$((cases + 1))
  export FAKE="${tmp}/fake-${cases}"
  mkdir -p "${FAKE}"
  : >"${FAKE}/cluster"
  : >"${FAKE}/pool"
  : >"${FAKE}/log"
  echo "${lb}" >"${FAKE}/lb_ip"
  echo "${lb}" >"${FAKE}/held"
  cat >"${FAKE}/records" <<REC
r-app|A|${app}|${lb}
r-auth|A|${auth}|${lb}
r-admin|A|${admin}|${lb}
n-apex|A|example.test|${lb}
n-mx|MX|${app}|mail.example.test
n-www|A|www.example.test|192.0.2.80
REC
}

# The same environment after a pause that left its records behind.
paused() {
  rm -f "${FAKE}/pool" "${FAKE}/lb_ip"
  : >"${FAKE}/held"
}

# run <want: ok|fail> <script> [VAR=value ...] — runs with a clean environment.
run() {
  local want="$1" script="$2" got=ok
  shift 2
  env -i PATH="${tmp}/bin:${PATH}" HOME="${tmp}/home" FAKE="${FAKE}" \
    SCW_K8S_CLUSTER_NAME=dns-teardown-test \
    CF_API_TOKEN=s3cret-token CF_ZONE_ID=zone1 \
    APP_HOST="${app}" AUTH_HOST="${auth}" ADMIN_HOST="${admin}" \
    "$@" bash "${tmp}/cluster/${script}" >"${FAKE}/out" 2>&1 || got=fail
  if [ "${got}" != "${want}" ]; then
    fail "${script} ended '${got}', expected '${want}'; output was:"
    sed 's/^/    /' "${FAKE}/out" >&2
  fi
  if grep -qF s3cret-token "${FAKE}/out"; then fail "the token was printed"; fi
  if grep -qF 'TOKEN ON ARGV' "${FAKE}/log"; then fail "the token was on curl's argv"; fi
  if [ "$(grep -c '^n-' "${FAKE}/records")" != 3 ]; then
    fail "a record this environment does not own was touched"
  fi
}
gone() {
  local id
  for id in "$@"; do
    if grep -q "^${id}|" "${FAKE}/records"; then fail "record ${id} is still there"; fi
  done
}
kept() {
  local id
  for id in "$@"; do
    grep -q "^${id}|" "${FAKE}/records" || fail "record ${id} was deleted"
  done
}
called() { grep -qF "$1" "${FAKE}/log" || fail "expected a '$1' call"; }
not_called() { if grep -qF "$1" "${FAKE}/log"; then fail "unexpected '$1' call"; fi; }
says() { grep -qiF -- "$1" "${FAKE}/out" || fail "output does not mention '$1'"; }
# Every DNS deletion must come before the first call that releases the IP.
dns_before() {
  local last first
  last="$(grep -n 'curl DELETE' "${FAKE}/log" | tail -1 | cut -d: -f1 || true)"
  first="$(grep -nF "$1" "${FAKE}/log" | head -1 | cut -d: -f1 || true)"
  if [ -z "${last}" ] || [ -z "${first}" ] || [ "${last}" -gt "${first}" ]; then
    fail "DNS deletions did not all precede '$1'"
  fi
}

# --- pause ------------------------------------------------------------------
scenario "pause removes the three records before releasing the IP"
run ok scaleway-scale-down.sh
gone r-app r-auth r-admin
dns_before "kubectl delete svc"
called "scw pool delete"

scenario "pause without ADMIN_HOST leaves the admin record and says so"
run ok scaleway-scale-down.sh ADMIN_HOST=
gone r-app r-auth
kept r-admin
says "ADMIN_HOST not set"

scenario "pause without a token skips DNS, says so, and still pauses"
run ok scaleway-scale-down.sh CF_API_TOKEN=
kept r-app r-auth r-admin
says "CF_API_TOKEN not set"
called "scw pool delete"

scenario "pause aborts before releasing anything when Cloudflare is down"
run fail scaleway-scale-down.sh CF_DOWN=1
kept r-app r-auth r-admin
not_called "kubectl delete svc"
not_called "scw pool delete"

scenario "pause aborts when one deletion fails, after trying the others"
run fail scaleway-scale-down.sh CF_FAIL_DELETE=r-app
kept r-app
gone r-auth r-admin
not_called "kubectl delete svc"

scenario "an unsuccessful Cloudflare answer is not read as 'no such record'"
run fail scaleway-scale-down.sh CF_UNSUCCESSFUL=1
not_called "kubectl delete svc"

scenario "a token without hosts is a configuration error, not a skip"
run fail scaleway-scale-down.sh AUTH_HOST=
not_called "kubectl delete svc"

scenario "a malformed host is rejected rather than reported absent"
run fail scaleway-scale-down.sh APP_HOST="https://${app}"
not_called "kubectl delete svc"

scenario "records of other names survive an API that ignores the name filter"
run ok scaleway-scale-down.sh CF_IGNORE_FILTER=1
gone r-app r-auth r-admin

scenario "a record pointing elsewhere is kept, the pause completes, the run fails"
sed -i "s/^r-app|.*/r-app|A|${app}|192.0.2.55/" "${FAKE}/records"
run fail scaleway-scale-down.sh
kept r-app
gone r-auth r-admin
says "192.0.2.55"
called "scw pool delete"

# --- pausing again ----------------------------------------------------------
scenario "re-pausing a paused cluster cleans up leftover records"
paused
run ok scaleway-scale-down.sh
gone r-app r-auth r-admin

scenario "re-pausing with nothing left over is a clean no-op"
paused
sed -i '/^r-/d' "${FAKE}/records"
run ok scaleway-scale-down.sh
not_called "curl DELETE"

scenario "re-pausing reports a Cloudflare failure"
paused
run fail scaleway-scale-down.sh CF_DOWN=1

scenario "with no known IP, a record on a live LoadBalancer is not deleted"
paused
echo "${lb}" >"${FAKE}/held"
run fail scaleway-scale-down.sh
kept r-app r-auth r-admin

scenario "with no known IP, failing to list live IPs deletes nothing"
paused
run fail scaleway-scale-down.sh SCW_LB_DOWN=1
kept r-app r-auth r-admin

scenario "a failed cluster lookup is not read as 'no such cluster'"
run fail scaleway-scale-down.sh SCW_DOWN=1
kept r-app r-auth r-admin

# --- destroy ----------------------------------------------------------------
scenario "destroy removes the records before deleting the cluster"
run ok scaleway-down.sh
gone r-app r-auth r-admin
dns_before "scw cluster delete"

scenario "destroying a paused cluster removes leftover records"
paused
run ok scaleway-down.sh
gone r-app r-auth r-admin
dns_before "scw cluster delete"

scenario "re-running destroy after the cluster is gone cleans up leftovers"
paused
rm -f "${FAKE}/cluster"
run ok scaleway-down.sh
gone r-app r-auth r-admin

scenario "destroy without a token skips DNS and still destroys"
run ok scaleway-down.sh CF_API_TOKEN=
kept r-app r-auth r-admin
says "CF_API_TOKEN not set"
called "scw cluster delete"

scenario "destroy aborts when Cloudflare is down"
run fail scaleway-down.sh CF_DOWN=1
not_called "scw cluster delete"

scenario "destroy aborts when the LoadBalancer IP cannot be read"
run fail scaleway-down.sh KUBE_DOWN=1
kept r-app r-auth r-admin
not_called "scw cluster delete"

scenario "destroy reports a failed cluster lookup instead of 'nothing to do'"
run fail scaleway-down.sh SCW_DOWN=1
kept r-app r-auth r-admin

# --- and back up ------------------------------------------------------------
scenario "pause then resume ends with every record on the new IP"
run ok scaleway-scale-down.sh
run ok scaleway-scale-up.sh
for host in "${app}" "${auth}" "${admin}"; do
  if [ "$(grep -c "|A|${host}|198.51.100.99$" "${FAKE}/records")" != 1 ]; then
    fail "${host} does not have exactly one record on the new IP"
  fi
done

scenario "resume after a half-finished DNS cleanup still ends correct"
run fail scaleway-scale-down.sh CF_FAIL_DELETE=r-app
run ok scaleway-scale-up.sh
for host in "${app}" "${auth}" "${admin}"; do
  if [ "$(grep -c "|A|${host}|198.51.100.99$" "${FAKE}/records")" != 1 ]; then
    fail "${host} does not have exactly one record on the new IP"
  fi
done

if [ "${failures}" -gt 0 ]; then
  printf '✗ [scaleway-dns-teardown-test] %s failure(s) across %s cases\n' "${failures}" "${cases}" >&2
  exit 1
fi
printf '✓ [scaleway-dns-teardown-test] %s cases behave\n' "${cases}"
