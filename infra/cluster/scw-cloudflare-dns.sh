#!/usr/bin/env bash
# Sourced (not executed) by the scaleway-*.sh scripts: the authenticated
# Cloudflare client both directions share, plus the teardown half of the
# dynamic DNS (#614). scw-cluster-prereqs.sh pushes the A records on bring-up;
# remove_dns_records takes them down again.
#
# Why teardown must do this at all: no static Scaleway IP is reserved (cost —
# see scaleway-up.sh's header), so releasing the LoadBalancer hands its IP back
# to a shared pool. A record left pointing at it lets whoever is allocated that
# IP next serve on our names and pass HTTP-01 for them — a subdomain takeover,
# on hostnames that are OIDC redirect and CORS origins.
#
# Records are deleted, not switched to `proxied: true`: a proxied record breaks
# cert-manager's HTTP-01 self-check, so bring-up would have to flip it back.
#
# Callers: source after scw-common.sh, which checks `scw` and its credentials.

# shellcheck disable=SC2034 # $dns_summary is printed by the sourcing scripts

cf_api="https://api.cloudflare.com/client/v4"

# Authenticated curl with the token fed via a header FILE (`-H @path`, a
# process substitution of the printf *builtin* — no extra process, nothing
# on any argv), not `-H "Authorization: ..."`: a plain -H would expose the
# token to `ps`/`/proc/*/cmdline` on a shared machine for the call's duration.
cf_curl() {
  curl -fsS --connect-timeout 10 --max-time 30 \
    -H @<(printf 'Authorization: Bearer %s\n' "$CF_API_TOKEN") "$@"
}

# Print the IP of every LoadBalancer-type Service, one per line (nothing if
# there is none). Fails when the Kubernetes API can't be reached — callers must
# not mistake that for "no LoadBalancer".
cluster_lb_ips() {
  kubectl get svc -A -o jsonpath='{range .items[?(@.spec.type=="LoadBalancer")]}{range .status.loadBalancer.ingress[*]}{.ip}{"\n"}{end}{end}'
}

# True if <needle> is one of the newline-separated lines in <haystack>.
_has_line() { grep -qxF -- "$1" <<<"$2"; }

# cf_delete_a <fqdn> <lb_ips> <held_ips> — delete the A record(s) of exactly
# this name. Absent is success, so re-running is safe.
#
#   - <lb_ips> known: delete only a record pointing at one of them. One that
#     points elsewhere isn't made dangling by this teardown and may be somebody's
#     deliberate change, so it stays; it is recorded in $dns_kept, and the
#     caller ends non-zero because it may equally be an older leftover.
#   - <lb_ips> empty (already paused/destroyed): this environment has no address
#     the name could legitimately point at, so delete it — unless it points at
#     an IP in <held_ips>, i.e. a LoadBalancer that is still ours and possibly
#     live (typically hosts that belong to a different environment). That
#     counts as a failure.
#
# Returns non-zero if a record that should go could not be removed.
cf_delete_a() {
  local fqdn="$1" lb_ips="$2" held_ips="$3" body recs id ip failed=0
  # A malformed name would simply match nothing and be reported as absent.
  if ! [[ "$fqdn" =~ ^[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)+$ ]]; then
    echo "error: '$fqdn' is not a plain hostname" >&2
    return 1
  fi
  body="$(cf_curl --retry 3 "$cf_api/zones/$CF_ZONE_ID/dns_records?type=A&name=$fqdn")" || {
    echo "error: cloudflare: could not look up A $fqdn" >&2
    return 1
  }
  # An answer without a result list is an error, never "no such record"; and
  # name/type are re-checked here so nothing else in the zone can be deleted
  # should the server-side filter not be honoured.
  recs="$(jq -r --arg n "$fqdn" '
    if .success == true and (.result | type) == "array" then .result[]
    else error("unexpected answer from the Cloudflare API") end
    | select(.type == "A" and (.name | ascii_downcase) == ($n | ascii_downcase))
    | .id + " " + .content' <<<"$body")" || {
    echo "error: cloudflare: could not read the A records of $fqdn" >&2
    return 1
  }
  if [ -z "$recs" ]; then
    echo "cloudflare: A $fqdn does not exist — nothing to remove"
    return 0
  fi
  while read -r id ip; do
    if [ -n "$lb_ips" ] && ! _has_line "$ip" "$lb_ips"; then
      echo "warning: cloudflare: A $fqdn -> $ip KEPT — it does not point at this cluster's LoadBalancer. If you did not set it on purpose, remove it by hand (infra/README.md)" >&2
      dns_kept="$dns_kept $fqdn"
    elif [ -z "$lb_ips" ] && _has_line "$ip" "$held_ips"; then
      echo "error: cloudflare: A $fqdn -> $ip points at a Load Balancer IP still allocated to this Scaleway account, but not known to belong to this cluster — not deleting it. Check APP_HOST/AUTH_HOST/ADMIN_HOST match BK_CLUSTER_ENV" >&2
      failed=1
    elif cf_curl --retry 3 -X DELETE "$cf_api/zones/$CF_ZONE_ID/dns_records/$id" >/dev/null; then
      echo "cloudflare: A $fqdn -> $ip (deleted)"
    else
      echo "error: cloudflare: could not delete A $fqdn -> $ip" >&2
      failed=1
    fi
  done <<<"$recs"
  return "$failed"
}

# remove_dns_records <lb_ips> — remove the A records bring-up created for
# APP_HOST, AUTH_HOST and (optional) ADMIN_HOST. Pass the output of
# cluster_lb_ips, or "" when the cluster has no reachable LoadBalancer.
#
# Call it BEFORE anything that releases the IP, and stop if it fails: the
# environment then costs a little longer but still owns the address its names
# point at. Sets $dns_kept (names left alone) and $dns_summary for the caller.
remove_dns_records() {
  local lb_ips="$1" held_ips="" failed=0 bin
  local app_host="${APP_HOST:-${STAGING_APP_HOST:-}}"
  local auth_host="${AUTH_HOST:-${STAGING_AUTH_HOST:-}}"
  dns_kept=""
  dns_summary="A records removed (re-created automatically on bring-up)"

  if [ -z "${CF_API_TOKEN:-}" ]; then
    echo "warning: CF_API_TOKEN not set — skipping the Cloudflare DNS cleanup. Any A record still pointing at this environment must be removed by hand (infra/README.md)" >&2
    dns_summary="NOT cleaned up (CF_API_TOKEN not set) — remove the A records by hand, see infra/README.md"
    return 0
  fi
  for bin in curl jq; do
    command -v "$bin" >/dev/null 2>&1 || {
      echo "error: '$bin' is required for the Cloudflare DNS cleanup (CF_API_TOKEN is set)" >&2
      return 1
    }
  done
  if [ -z "${CF_ZONE_ID:-}" ] || [ -z "$app_host" ] || [ -z "$auth_host" ]; then
    echo "error: set CF_ZONE_ID, APP_HOST and AUTH_HOST when CF_API_TOKEN is set" >&2
    return 1
  fi

  if [ -z "$lb_ips" ]; then
    echo "no LoadBalancer IP known for this cluster — checking against the Load Balancer IPs the account still holds"
    held_ips="$(scw lb ip list zone=all -o template='{{ .IPAddress }}')" || {
      echo "error: could not list the account's Load Balancer IPs — not deleting DNS records blindly" >&2
      return 1
    }
  fi

  # One host failing must not leave the others dangling too.
  cf_delete_a "$app_host" "$lb_ips" "$held_ips" || failed=1
  cf_delete_a "$auth_host" "$lb_ips" "$held_ips" || failed=1
  if [ -n "${ADMIN_HOST:-}" ]; then
    cf_delete_a "$ADMIN_HOST" "$lb_ips" "$held_ips" || failed=1
  else
    echo "ADMIN_HOST not set — skipping the admin host's A record"
  fi
  if [ -n "$dns_kept" ]; then
    dns_summary="KEPT, pointing somewhere else — check by hand:$dns_kept"
  fi
  return "$failed"
}

# Last line of a teardown script: a kept record needs a human, so the run must
# not end green — but only after everything else is done.
fail_if_dns_kept() {
  [ -n "$dns_kept" ] || return 0
  echo "error: the teardown itself completed, but these A records were left in place and need checking:$dns_kept" >&2
  return 1
}
