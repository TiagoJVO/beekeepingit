#!/usr/bin/env bash
# Behaviour suite for the DNS half of the Scaleway teardown scripts (#614,
# NFR-SEC-1) and of the bring-up that undoes it (#709), plus what bring-up does with a new email
# relay login (#417) or new Google credentials (#983): infra/cluster/scaleway-{scale-down,down}.sh must remove the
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
# $FAKE/release  present = Flux has the beekeepingit HelmRelease
# $FAKE/marker   the "rolled out" annotation on the email credentials Secret
# $FAKE/marker-google  the same on the Google credentials Secret

cat >"${tmp}/bin/curl" <<'STUB'
#!/usr/bin/env bash
set -euo pipefail
unset JQ_CRLF # Cloudflare's side of the wire is not the operator's jq
method=GET url="" data="" auth=""
for arg in "$@"; do
  case "$arg" in *s3cret-token*) echo "TOKEN ON ARGV" >>"$FAKE/log" ;; esac
done
while [ $# -gt 0 ]; do
  case "$1" in
    -X) method="$2"; shift ;;
    # Only `@-`: Git Bash's curl is a native Windows binary that cannot open a
    # process-substitution path, so `@<(...)` fails there on every call.
    -H) case "$2" in @-) auth="$(cat)" ;; @*) echo "curl: (26) Failed to open $2" >&2; exit 26 ;; esac; shift ;;
    --data) data="$2"; shift ;;
    https://*) url="$1" ;;
  esac
  shift
done
[ "$method" = GET ] || echo "curl $method ${url##*/} $data" >>"$FAKE/log"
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
    want="${url##*name=}" ip="" out=""
    case "$url" in *content=*) want="" ip="${url##*content=}" ;; esac
    while IFS='|' read -r id type name content; do
      [ -n "$id" ] || continue
      if [ -z "${CF_IGNORE_FILTER:-}" ] && { [ "$type" != A ] || [ "$name" != "${want:-$name}" ] || [ "$content" != "${ip:-$content}" ]; }; then continue; fi
      out="$out${out:+,}{\"id\":\"$id\",\"type\":\"$type\",\"name\":\"$name\",\"content\":\"$content\"}"
    done <"$FAKE/records"
    echo "{\"success\":true,\"result\":[$out],\"result_info\":{\"total_pages\":${CF_PAGES:-1}}}"
    ;;
  DELETE)
    id="${url##*/}"
    if [ -n "${CF_DELETE_REFUSED:-}" ]; then echo '{"success":false}'; exit 0; fi
    if [ "$id" = "${CF_FAIL_DELETE:-}" ]; then echo "curl: (22) error: 500" >&2; exit 22; fi
    grep -v "^$id|" "$FAKE/records" >"$FAKE/records.new" || true
    mv "$FAKE/records.new" "$FAKE/records"
    echo '{"success":true}'
    ;;
  POST)
    echo "$data" | jq -r '"new-" + .name + "|" + .type + "|" + .name + "|" + .content' >>"$FAKE/records"
    echo '{"success":true}'
    ;;
  PATCH)
    if [ -n "${CF_PATCH_REFUSED:-}" ]; then echo '{"success":false}'; exit 0; fi
    id="${url##*/}" ip="$(echo "$data" | jq -r .content)"
    name="$(grep "^$id|" "$FAKE/records" | cut -d'|' -f3)"
    # The real API refuses to turn a record into a copy of another one.
    if grep -v "^$id|" "$FAKE/records" | grep -qF "|A|$name|$ip"; then
      echo "curl: (22) The requested URL returned error: 400" >&2
      exit 22
    fi
    awk -F'|' -v OFS='|' -v id="$id" -v ip="$ip" '$1 == id { $4 = ip } { print }' \
      "$FAKE/records" >"$FAKE/records.new"
    mv "$FAKE/records.new" "$FAKE/records"
    echo '{"success":true}'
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
  "k8s cluster delete "*)
    echo "scw cluster delete" >>"$FAKE/log"
    # Without --wait the call returns while the cluster is still there, dying.
    [[ " $* " != *" --wait "* ]] || rm -f "$FAKE/cluster" "$FAKE/pool" "$FAKE/lb_ip" ;;
  "lb ip list zone=all -o template={{ .IPAddress }}")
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
  "create namespace "* | *" create secret generic "*) echo "kind: fake" ;;
  "apply -f -") cat >/dev/null; echo "fake configured" ;;
  *" get secret beekeepingit-backup-"*" --ignore-not-found "*) ;; # no backup Secrets (#1035)
  "apply -f "*)
    echo "kubectl apply gitops" >>"$FAKE/log"
    [ -z "${APPLY_FAILS:-}" ] || exit 1 ;;
  *" get secret beekeepingit-authentik-email-credentials "*"-o jsonpath="*)
    [ ! -e "$FAKE/marker" ] || cat "$FAKE/marker" ;;
  *" annotate secret beekeepingit-authentik-email-credentials beekeepingit.io/rolled-out-")
    echo "kubectl unmark" >>"$FAKE/log"
    rm -f "$FAKE/marker" ;;
  *" annotate secret beekeepingit-authentik-email-credentials "*)
    echo "kubectl annotate" >>"$FAKE/log"
    for arg in "$@"; do
      case "$arg" in beekeepingit.io/rolled-out=*) printf %s "${arg#*=}" >"$FAKE/marker" ;; esac
    done ;;
  "-n flux-system get helmrelease beekeepingit --ignore-not-found -o name")
    [ ! -e "$FAKE/release" ] || echo helmrelease/beekeepingit ;;
  *" get deployment "*" --ignore-not-found -o name")
    # WORKER_LOOKUP_FAILS: the API fails when the worker is asked for again, after the restarts.
    case "$*" in
      *" authentik-worker "*)
        if [ -n "${WORKER_LOOKUP_FAILS:-}" ] && grep -q "rollout restart deployment/authentik-worker" "$FAKE/log"; then
          echo "error: the server is currently unable to handle the request" >&2
          exit 1
        fi ;;
    esac
    echo deployment.apps/x ;;
  *" get secret beekeepingit-authentik-google-credentials "*"-o jsonpath="*)
    [ ! -e "$FAKE/marker-google" ] || cat "$FAKE/marker-google" ;;
  *" annotate secret beekeepingit-authentik-google-credentials beekeepingit.io/rolled-out-")
    echo "kubectl unmark google" >>"$FAKE/log"
    rm -f "$FAKE/marker-google" ;;
  *" annotate secret beekeepingit-authentik-google-credentials "*)
    echo "kubectl annotate google" >>"$FAKE/log"
    for arg in "$@"; do
      case "$arg" in beekeepingit.io/rolled-out=*) printf %s "${arg#*=}" >"$FAKE/marker-google" ;; esac
    done ;;
  *" rollout status deployment/authentik-worker "*)
    echo "kubectl rollout status" >>"$FAKE/log"
    [ -z "${ROLLOUT_HANGS:-}" ] || exit 1 ;;
  *" exec deploy/authentik-worker "*send_with_options*) echo "blueprint apply" >>"$FAKE/log" ;;
  *" exec deploy/authentik-worker "*BKI_BLUEPRINT*) echo "BKI_BLUEPRINT=${BLUEPRINT:-successful}" ;;
  *" rollout restart "*)
    echo "kubectl $*" >>"$FAKE/log"
    [ -z "${RESTART_FAILS:-}" ] || exit 1 ;;
  'get svc -A -o jsonpath={range .items[?(@.spec.type=="LoadBalancer")]}{range .status.loadBalancer.ingress[*]}{.ip}{"\n"}{end}{end}') if [ -e "$FAKE/lb_ip" ]; then cat "$FAKE/lb_ip"; fi ;;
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
cat >"${tmp}/bin/flux" <<'STUB'
#!/usr/bin/env bash
if [ "$1" = reconcile ]; then
  echo "flux $*" >>"$FAKE/log"
  [ -z "${FLUX_FAILS:-}" ] || exit 1
fi
STUB
# The cases share a cluster name; the real lock would run them one by one.
printf '#!/usr/bin/env bash\n' >"${tmp}/bin/flock"
# jq on Windows ends its lines in CRLF; JQ_CRLF reproduces that anywhere.
cat >"${tmp}/bin/jq" <<STUB
#!/usr/bin/env bash
set -o pipefail
if [ -n "\${JQ_CRLF:-}" ]; then "$(command -v jq)" "\$@" | sed 's/\$/\r/'; else exec "$(command -v jq)" "\$@"; fi
STUB
chmod +x "${tmp}"/bin/*

# --- harness ----------------------------------------------------------------
# shellcheck disable=SC2329 # the case_* functions are run by name at the end
failures=0
name=""
lb=203.0.113.10
app=app.example.test
auth=auth.app.example.test
admin=admin.app.example.test

fail() {
  printf '✗ [scaleway-dns-teardown-test] %s: %s\n' "${name}" "$1" >&2
}

# scenario <name> — a running environment: cluster, pool, LoadBalancer, its
# three A records, and neighbours in the same zone that must survive anything,
# the email sending domain's records (#417) among them.
scenario() {
  name="$1"
  FAKE="$(mktemp -d "${tmp}/fake.XXXXXX")"
  : >"${FAKE}/cluster"
  : >"${FAKE}/pool"
  : >"${FAKE}/log"
  echo "${lb}" >"${FAKE}/lb_ip"
  echo "${lb}" >"${FAKE}/held"
  cat >"${FAKE}/records" <<REC
r-app|A|${app}|${lb}
r-auth|A|${auth}|${lb}
r-admin|A|${admin}|${lb}
n-apex|A|example.test|192.0.2.81
n-mx|MX|${app}|mail.example.test
n-www|A|www.example.test|192.0.2.80
n-spf|TXT|mail.${app}|v=spf1 include:_spf.example.test -all
n-dkim|TXT|key._domainkey.mail.${app}|v=DKIM1
n-dmarc|TXT|_dmarc.mail.${app}|v=DMARC1
n-mailmx|MX|mail.${app}|blackhole.example.test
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
    CF_API_TOKEN=s3cret-token CF_ZONE_ID=zone1 BK_BLUEPRINT_WAIT_SECONDS=0 \
    APP_HOST="${app}" AUTH_HOST="${auth}" ADMIN_HOST="${admin}" \
    "$@" bash "${tmp}/cluster/${script}" >"${FAKE}/out" 2>&1 || got=fail
  if [ "${got}" != "${want}" ]; then
    fail "${script} ended '${got}', expected '${want}'; output was:"
    sed 's/^/    /' "${FAKE}/out" >&2
  fi
  if grep -qF s3cret-token "${FAKE}/out"; then fail "the token was printed"; fi
  if grep -qF 'TOKEN ON ARGV' "${FAKE}/log"; then fail "the token was on curl's argv"; fi
  if [ "$(grep -c '^n-' "${FAKE}/records")" != 7 ]; then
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
case_01() {
  scenario "pause removes the three records before releasing the IP"
  run ok scaleway-scale-down.sh
  gone r-app r-auth r-admin
  dns_before "kubectl delete svc"
  called "scw pool delete"
}

case_02() {
  scenario "pause without ADMIN_HOST works when there is no admin record"
  sed -i '/^r-admin/d' "${FAKE}/records"
  run ok scaleway-scale-down.sh ADMIN_HOST=
  gone r-app r-auth
  says "ADMIN_HOST not set"
}

case_03() {
  scenario "a record on this IP under an unconfigured name blocks the release"
  run fail scaleway-scale-down.sh ADMIN_HOST=
  kept r-admin
  says "${admin}"
  not_called "kubectl delete svc"
  not_called "scw pool delete"
}

case_04() {
  scenario "pause without a token skips DNS, says so, and still pauses"
  run ok scaleway-scale-down.sh CF_API_TOKEN=
  kept r-app r-auth r-admin
  says "CF_API_TOKEN not set"
  called "scw pool delete"
}

case_05() {
  scenario "pause aborts before releasing anything when Cloudflare is down"
  run fail scaleway-scale-down.sh CF_DOWN=1
  kept r-app r-auth r-admin
  not_called "kubectl delete svc"
  not_called "scw pool delete"
}

case_06() {
  scenario "pause aborts when one deletion fails, after trying the others"
  run fail scaleway-scale-down.sh CF_FAIL_DELETE=r-app
  kept r-app
  gone r-auth r-admin
  not_called "kubectl delete svc"
}

case_07() {
  scenario "an unsuccessful Cloudflare answer is not read as 'no such record'"
  run fail scaleway-scale-down.sh CF_UNSUCCESSFUL=1
  not_called "kubectl delete svc"
}

case_08() {
  scenario "a deletion Cloudflare answers but refuses is not a success"
  run fail scaleway-scale-down.sh CF_DELETE_REFUSED=1
  not_called "kubectl delete svc"
}

case_09() {
  scenario "a truncated record list is not trusted"
  run fail scaleway-scale-down.sh CF_PAGES=2
  not_called "kubectl delete svc"
}

case_10() {
  scenario "every record of a name is removed, also with CRLF output from jq"
  echo "r-app2|A|${app}|${lb}" >>"${FAKE}/records"
  run ok scaleway-scale-down.sh JQ_CRLF=1
  gone r-app r-app2 r-auth r-admin
}

case_11() {
  scenario "pause with nodes but no LoadBalancer left (interrupted earlier) finishes"
  rm -f "${FAKE}/lb_ip"
  : >"${FAKE}/held"
  run ok scaleway-scale-down.sh
  gone r-app r-auth r-admin
  called "scw pool delete"
}

case_12() {
  scenario "pause aborts when the Kubernetes API of a running cluster fails"
  run fail scaleway-scale-down.sh KUBE_DOWN=1
  kept r-app r-auth r-admin
}

case_13() {
  scenario "a token without hosts is a configuration error, not a skip"
  run fail scaleway-scale-down.sh AUTH_HOST=
  not_called "kubectl delete svc"
}

case_14() {
  scenario "a malformed host is rejected rather than reported absent"
  run fail scaleway-scale-down.sh APP_HOST="https://${app}"
  not_called "kubectl delete svc"
}

case_15() {
  scenario "records of other names survive an API that ignores the name filter"
  run ok scaleway-scale-down.sh CF_IGNORE_FILTER=1
  gone r-app r-auth r-admin
}

case_16() {
  scenario "a record pointing elsewhere is kept, the pause completes, the run fails"
  sed -i "s/^r-app|.*/r-app|A|${app}|192.0.2.55/" "${FAKE}/records"
  run fail scaleway-scale-down.sh
  kept r-app
  gone r-auth r-admin
  says "192.0.2.55"
  says "re-running deletes"
  called "scw pool delete"
  # ...because there is no IP left to compare with: documented, so pinned.
  run ok scaleway-scale-down.sh
  gone r-app
}

# --- pausing again ----------------------------------------------------------
case_17() {
  scenario "re-pausing a paused cluster cleans up leftover records"
  paused
  run ok scaleway-scale-down.sh
  gone r-app r-auth r-admin
}

case_18() {
  scenario "re-pausing with nothing left over is a clean no-op"
  paused
  sed -i '/^r-/d' "${FAKE}/records"
  run ok scaleway-scale-down.sh
  not_called "curl DELETE"
}

case_19() {
  scenario "re-pausing reports a Cloudflare failure"
  paused
  run fail scaleway-scale-down.sh CF_DOWN=1
}

case_20() {
  scenario "with no known IP, a record on a live LoadBalancer is not deleted"
  paused
  echo "${lb}" >"${FAKE}/held"
  run fail scaleway-scale-down.sh
  kept r-app r-auth r-admin
}

case_21() {
  scenario "with no known IP, failing to list live IPs deletes nothing"
  paused
  run fail scaleway-scale-down.sh SCW_LB_DOWN=1
  kept r-app r-auth r-admin
}

case_22() {
  scenario "a failed cluster lookup is not read as 'no such cluster'"
  run fail scaleway-scale-down.sh SCW_DOWN=1
  kept r-app r-auth r-admin
}

# --- destroy ----------------------------------------------------------------
case_23() {
  scenario "destroy removes the records before deleting the cluster"
  run ok scaleway-down.sh
  gone r-app r-auth r-admin
  dns_before "scw cluster delete"
  # An `up` right after must not find the old cluster (#1003).
  [ ! -e "${FAKE}/cluster" ] || fail "scaleway-down.sh returned before the cluster was gone"
}

case_24() {
  scenario "destroying a paused cluster removes leftover records"
  paused
  run ok scaleway-down.sh
  gone r-app r-auth r-admin
  dns_before "scw cluster delete"
}

case_25() {
  scenario "re-running destroy after the cluster is gone cleans up leftovers"
  paused
  rm -f "${FAKE}/cluster"
  run ok scaleway-down.sh
  gone r-app r-auth r-admin
}

case_26() {
  scenario "destroy without a token skips DNS and still destroys"
  run ok scaleway-down.sh CF_API_TOKEN=
  kept r-app r-auth r-admin
  says "CF_API_TOKEN not set"
  called "scw cluster delete"
}

case_27() {
  scenario "destroy keeps a record pointing elsewhere and ends red"
  sed -i "s/^r-app|.*/r-app|A|${app}|192.0.2.55/" "${FAKE}/records"
  run fail scaleway-down.sh
  kept r-app
  called "scw cluster delete"
}

case_28() {
  scenario "prod never falls back to the legacy STAGING_* hosts"
  run fail scaleway-down.sh BK_CLUSTER_ENV=prod APP_HOST= AUTH_HOST= \
    STAGING_APP_HOST="${app}" STAGING_AUTH_HOST="${auth}"
  kept r-app r-auth
}

case_29() {
  scenario "destroy aborts when Cloudflare is down"
  run fail scaleway-down.sh CF_DOWN=1
  not_called "scw cluster delete"
}

case_30() {
  scenario "destroy aborts when the LoadBalancer IP cannot be read"
  run fail scaleway-down.sh KUBE_DOWN=1
  kept r-app r-auth r-admin
  not_called "scw cluster delete"
}

case_31() {
  scenario "destroy reports a failed cluster lookup instead of 'nothing to do'"
  run fail scaleway-down.sh SCW_DOWN=1
  kept r-app r-auth r-admin
}

# --- and back up ------------------------------------------------------------
case_32() {
  scenario "pause then resume ends with every record on the new IP"
  run ok scaleway-scale-down.sh
  run ok scaleway-scale-up.sh
  for host in "${app}" "${auth}" "${admin}"; do
    if [ "$(grep -c "|A|${host}|198.51.100.99$" "${FAKE}/records")" != 1 ]; then
      fail "${host} does not have exactly one record on the new IP"
    fi
  done
}

case_33() {
  scenario "resume re-points existing records with CRLF output from jq"
  run ok scaleway-scale-up.sh JQ_CRLF=1
  for id in r-app r-auth r-admin; do
    grep -q "^${id}|.*|198.51.100.99$" "${FAKE}/records" || fail "${id} was not re-pointed"
  done
}

case_34() {
  scenario "resume after a half-finished DNS cleanup still ends correct"
  run fail scaleway-scale-down.sh CF_FAIL_DELETE=r-app
  run ok scaleway-scale-up.sh
  for host in "${app}" "${auth}" "${admin}"; do
    if [ "$(grep -c "|A|${host}|198.51.100.99$" "${FAKE}/records")" != 1 ]; then
      fail "${host} does not have exactly one record on the new IP"
    fi
  done
}

# --- bring-up on existing records (#709) -------------------------------------
case_35() {
  scenario "resume sets existing records to DNS-only, not just to the new IP"
  run ok scaleway-scale-up.sh
  for id in r-app r-auth r-admin; do
    called "curl PATCH ${id} {\"content\":\"198.51.100.99\",\"ttl\":120,\"proxied\":false}"
  done
}

case_36() {
  scenario "resume leaves one record per name when there were several"
  echo "r-app2|A|${app}|192.0.2.55" >>"${FAKE}/records"
  echo "r-auth2|A|${auth}|198.51.100.99" >>"${FAKE}/records"
  run ok scaleway-scale-up.sh
  for host in "${app}" "${auth}" "${admin}"; do
    if [ "$(grep "|A|${host}|" "${FAKE}/records" | cut -d'|' -f4)" != 198.51.100.99 ]; then
      fail "${host} does not have exactly one record, on the new IP"
    fi
  done
}

case_37() {
  scenario "resume fails when Cloudflare answers but refuses the update"
  run fail scaleway-scale-up.sh CF_PATCH_REFUSED=1
  if grep -qF "(updated)" "${FAKE}/out"; then fail "a refused update was reported as done"; fi
}

case_38() {
  scenario "resume does not re-point another name when the filter is ignored"
  run ok scaleway-scale-up.sh CF_IGNORE_FILTER=1
  not_called "curl PATCH n-"
  for id in r-app r-auth r-admin; do called "curl PATCH ${id} "; done
}

case_39() {
  scenario "a failed update never costs the record that was already right"
  echo "r-app2|A|${app}|198.51.100.99" >>"${FAKE}/records"
  run fail scaleway-scale-up.sh CF_PATCH_REFUSED=1
  kept r-app2
}

case_40() {
  scenario "resume fails when a surplus record cannot be removed"
  echo "r-app2|A|${app}|192.0.2.55" >>"${FAKE}/records"
  run fail scaleway-scale-up.sh CF_FAIL_DELETE=r-app2
  grep -q "^r-app|A|${app}|198.51.100.99$" "${FAKE}/records" || fail "r-app was not re-pointed first"
}

# --- a new email relay login (#417) ------------------------------------------
# up <want> [VAR=value ...] — bring-up with a relay login, against a GitOps checkout.
up() {
  local want="$1"
  shift
  mkdir -p "${FAKE}/gitops/apps/staging" "${FAKE}/gitops/clusters/staging"
  : >"${FAKE}/gitops/apps/staging/beekeepingit-helmrelease.yaml"
  : >"${FAKE}/release"
  : >"${FAKE}/log"
  run "${want}" scaleway-up.sh BEEKEEPINGIT_GITOPS_DIR="${FAKE}/gitops" \
    AUTHENTIK_EMAIL_USERNAME=project-id AUTHENTIK_EMAIL_PASSWORD=relay-k3y "$@"
  if grep -qF relay-k3y "${FAKE}/out" "${FAKE}/log"; then fail "the relay key was printed"; fi
}
# in_order <call>... — each was logged, after the one before it.
in_order() {
  local last=0 line want
  for want in "$@"; do
    line="$(grep -nF "${want}" "${FAKE}/log" | head -1 | cut -d: -f1 || true)"
    if [ -z "${line}" ] || [ "${line}" -le "${last}" ]; then
      fail "'${want}' is missing or out of order"
      return
    fi
    last="${line}"
  done
}
reconcile="flux reconcile helmrelease beekeepingit -n flux-system --force"

case_41() {
  scenario "a new login is rendered by the chart before the pods that read it restart"
  up ok
  in_order "kubectl apply gitops" "${reconcile}" deployment/authentik-server \
    deployment/organizations "kubectl annotate"
  called deployment/authentik-worker
}

case_42() {
  scenario "the same login again restarts nothing, a changed one does"
  up ok
  up ok
  not_called "flux reconcile"
  not_called "rollout restart"
  up ok AUTHENTIK_EMAIL_PASSWORD=another-k3y
  in_order "${reconcile}" deployment/organizations
}

case_43() {
  scenario "a failed reconcile fails the run, and the next run tries again"
  up fail FLUX_FAILS=1
  not_called "rollout restart"
  not_called "kubectl annotate"
  up ok
  in_order "${reconcile}" deployment/organizations "kubectl annotate"
}

case_44() {
  scenario "a failed restart is not marked as rolled out"
  up fail RESTART_FAILS=1
  not_called "kubectl annotate"
  up ok
  called "kubectl annotate"
}

case_45() {
  scenario "without a release yet there is nothing to reconcile or to mark"
  mkdir -p "${FAKE}/gitops/apps/staging" "${FAKE}/gitops/clusters/staging"
  : >"${FAKE}/gitops/apps/staging/beekeepingit-helmrelease.yaml"
  run ok scaleway-up.sh BEEKEEPINGIT_GITOPS_DIR="${FAKE}/gitops" \
    AUTHENTIK_EMAIL_USERNAME=project-id AUTHENTIK_EMAIL_PASSWORD=relay-k3y
  not_called "flux reconcile"
  not_called "kubectl annotate"
}

case_46() {
  scenario "a missing login is a warning in CI"
  up ok AUTHENTIK_EMAIL_PASSWORD= GITHUB_ACTIONS=true
  says "::warning::AUTHENTIK_EMAIL"
  not_called "flux reconcile"
}

case_47() {
  scenario "pause and destroy say that the email setup stays"
  run ok scaleway-scale-down.sh
  says "Email: "
  run ok scaleway-down.sh
  says "Email: "
}

case_48() {
  scenario "the old login put back after a new one half failed is rolled out again"
  up ok
  up fail AUTHENTIK_EMAIL_PASSWORD=another-k3y RESTART_FAILS=1
  up ok
  in_order "${reconcile}" deployment/authentik-server deployment/organizations "kubectl annotate"
}

case_49() {
  scenario "a new login stored by a run that stops before the rollout leaves no old mark"
  up ok
  up fail AUTHENTIK_EMAIL_PASSWORD=another-k3y APPLY_FAILS=1
  [ ! -e "${FAKE}/marker" ] || fail "the old login is still marked as rolled out"
  up ok
  in_order "${reconcile}" deployment/organizations "kubectl annotate"
}

# --- new Google sign-in credentials (#983) -----------------------------------
# google_up <want> [VAR=value ...] — bring-up with Google credentials and no relay login.
google_up() {
  local want="$1"
  shift
  up "${want}" AUTHENTIK_EMAIL_USERNAME= AUTHENTIK_EMAIL_PASSWORD= \
    AUTHENTIK_GOOGLE_CLIENT_ID=client-id AUTHENTIK_GOOGLE_CLIENT_SECRET=g00gle-s3cret "$@"
  if grep -qF g00gle-s3cret "${FAKE}/out" "${FAKE}/log"; then fail "the client secret was printed"; fi
}

case_50() {
  scenario "new Google credentials are rendered before Authentik restarts, then applied"
  google_up ok
  in_order "kubectl apply gitops" "${reconcile}" deployment/authentik-server \
    "kubectl rollout status" "blueprint apply" "kubectl annotate google"
  called deployment/authentik-worker
  not_called deployment/organizations
}

case_51() {
  scenario "the same Google credentials again restart nothing, changed ones do"
  google_up ok
  google_up ok
  not_called "flux reconcile"
  not_called "rollout restart"
  not_called "blueprint apply"
  google_up ok AUTHENTIK_GOOGLE_CLIENT_SECRET=another-s3cret
  in_order "${reconcile}" deployment/authentik-server "blueprint apply"
}

case_52() {
  scenario "a failed reconcile restarts no Authentik, and the next run tries again"
  google_up fail FLUX_FAILS=1
  not_called "rollout restart"
  not_called "kubectl annotate google"
  google_up ok
  in_order "${reconcile}" deployment/authentik-server "kubectl annotate google"
}

case_53() {
  scenario "a failed restart or rollout of Google credentials is not marked"
  google_up fail RESTART_FAILS=1
  not_called "kubectl annotate google"
  google_up fail ROLLOUT_HANGS=1
  not_called "blueprint apply"
  not_called "kubectl annotate google"
  google_up ok
  called "kubectl annotate google"
}

case_54() {
  scenario "a blueprint that ends in error leaves no mark, and the next run tries again"
  google_up fail BLUEPRINT=error
  called "blueprint apply"
  not_called "kubectl annotate google"
  says "::error::"
  google_up ok
  in_order "${reconcile}" "blueprint apply" "kubectl annotate google"
}

case_55() {
  scenario "a blueprint that is never applied leaves no mark"
  google_up fail BLUEPRINT=busy
  not_called "kubectl annotate google"
}

case_56() {
  scenario "without a release yet the Google credentials are not marked"
  mkdir -p "${FAKE}/gitops/apps/staging" "${FAKE}/gitops/clusters/staging"
  : >"${FAKE}/gitops/apps/staging/beekeepingit-helmrelease.yaml"
  run ok scaleway-up.sh BEEKEEPINGIT_GITOPS_DIR="${FAKE}/gitops" \
    AUTHENTIK_GOOGLE_CLIENT_ID=client-id AUTHENTIK_GOOGLE_CLIENT_SECRET=g00gle-s3cret
  not_called "flux reconcile"
  not_called "rollout restart"
  not_called "kubectl annotate"
}

case_57() {
  scenario "new Google credentials stored by a run that stops early leave no old mark"
  google_up ok
  google_up fail AUTHENTIK_GOOGLE_CLIENT_SECRET=another-s3cret APPLY_FAILS=1
  [ ! -e "${FAKE}/marker-google" ] || fail "the old credentials are still marked as rolled out"
  google_up ok
  in_order "${reconcile}" deployment/authentik-server "kubectl annotate google"
}

case_58() {
  scenario "a new relay login and new Google credentials share one reconcile and restart"
  up ok AUTHENTIK_GOOGLE_CLIENT_ID=client-id AUTHENTIK_GOOGLE_CLIENT_SECRET=g00gle-s3cret
  in_order "${reconcile}" deployment/organizations "blueprint apply" "kubectl annotate"
  called "kubectl annotate google"
  if [ "$(grep -c '^flux reconcile' "${FAKE}/log")" != 1 ]; then fail "more than one reconcile"; fi
  if [ "$(grep -c 'rollout restart deployment/authentik-server' "${FAKE}/log")" != 1 ]; then
    fail "authentik-server restarted more than once"
  fi
}

case_59() {
  scenario "a failed look-up of the worker is not read as 'no worker'"
  google_up fail WORKER_LOOKUP_FAILS=1
  not_called "kubectl annotate google"
  google_up ok
  in_order "blueprint apply" "kubectl annotate google"
}

# --- run --------------------------------------------------------------------
# Each case is a function working on its own fake cloud, so they run side by
# side, a few at a time; output is replayed in order. A case that dies before
# its end (no `done` marker) is a failure, never a skip.
mapfile -t all < <(compgen -A function case_)
[ "$#" -eq 0 ] || all=("$@") # e.g. `test-scaleway-dns-teardown.sh case_01`
for c in "${all[@]}"; do
  while [ "$(jobs -rp | wc -l)" -ge 6 ]; do wait -n || true; done
  { "${c}" && : >"${tmp}/${c}.done"; } >"${tmp}/${c}.log" 2>&1 &
done
wait
for c in "${all[@]}"; do
  cat "${tmp}/${c}.log" >&2
  if [ -s "${tmp}/${c}.log" ] || [ ! -e "${tmp}/${c}.done" ]; then
    failures=$((failures + 1))
    [ -e "${tmp}/${c}.done" ] || printf '✗ [scaleway-dns-teardown-test] %s did not finish\n' "${c}" >&2
  fi
done

if [ "${failures}" -gt 0 ]; then
  printf '✗ [scaleway-dns-teardown-test] %s of %s cases failed\n' "${failures}" "${#all[@]}" >&2
  exit 1
fi
printf '✓ [scaleway-dns-teardown-test] %s cases behave\n' "${#all[@]}"
