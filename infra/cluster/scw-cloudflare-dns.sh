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
# Callers: source after scw-common.sh, which sets $env_name and checks `scw` and
# its credentials.

# shellcheck disable=SC2034,SC2154 # $dns_summary is read, and $env_name set, by the sourcing scripts

cf_api="https://api.cloudflare.com/client/v4"

# Authenticated curl with the token fed as a header on stdin (`-H @-`, from the
# printf *builtin* — nothing on any argv, nothing on disk), not
# `-H "Authorization: ..."`: a plain -H would expose the token to
# `ps`/`/proc/*/cmdline` on a shared machine for the call's duration. Not
# `-H @<(...)` either: Git Bash's curl is a native Windows binary and cannot
# open that path.
cf_curl() {
  printf 'Authorization: Bearer %s\n' "$CF_API_TOKEN" |
    curl -fsS --connect-timeout 10 --max-time 30 -H @- "$@"
}

# Print the IP of every LoadBalancer-type Service, one per line (nothing if
# there is none). Fails when the Kubernetes API can't be reached — callers must
# not mistake that for "no LoadBalancer".
cluster_lb_ips() {
  kubectl get svc -A -o jsonpath='{range .items[?(@.spec.type=="LoadBalancer")]}{range .status.loadBalancer.ingress[*]}{.ip}{"\n"}{end}{end}'
}

# True if <needle> is one of the newline-separated lines in <haystack>.
_has_line() { grep -qxF -- "$1" <<<"$2"; }

# cf_list_a <query> — print "<id> <ip> <name>" for every A record matching the
# API filter <query>. An answer that is unsuccessful, has no result list, or is
# only the first of several pages is an error, never "no such record".
# (`tr`: jq on Windows ends its lines in CRLF.)
cf_list_a() {
  local body
  body="$(cf_curl --retry 3 "$cf_api/zones/$CF_ZONE_ID/dns_records?type=A&$1")" || return 1
  jq -r '
    if .success == true and (.result | type) == "array"
      and (.result_info.total_pages // 1) <= 1 then .result[]
    else error("unexpected answer from the Cloudflare API") end
    | select(.type == "A") | .id + " " + .content + " " + (.name | ascii_downcase)
  ' <<<"$body" | tr -d '\r'
}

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
  local fqdn="$1" lb_ips="$2" held_ips="$3" recs id ip name found=0 failed=0
  # A malformed name would simply match nothing and be reported as absent.
  if ! [[ "$fqdn" =~ ^[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)+$ ]]; then
    echo "error: '$fqdn' is not a plain hostname" >&2
    return 1
  fi
  recs="$(cf_list_a "name=$fqdn")" || {
    echo "error: cloudflare: could not look up A $fqdn" >&2
    return 1
  }
  while read -r id ip name; do
    # Re-checked here so nothing else in the zone can be deleted should the
    # server-side filter not be honoured.
    [ "$name" = "${fqdn,,}" ] || continue
    found=1
    if [ -n "$lb_ips" ] && ! _has_line "$ip" "$lb_ips"; then
      echo "warning: cloudflare: A $fqdn -> $ip KEPT — it does not point at this cluster's LoadBalancer. If it is a leftover, remove it by hand (infra/README.md)" >&2
      dns_kept="$dns_kept $fqdn"
    elif [ -z "$lb_ips" ] && _has_line "$ip" "$held_ips"; then
      echo "error: cloudflare: A $fqdn -> $ip points at a Load Balancer IP that is still allocated, but not known to belong to this cluster — not deleting it. Either APP_HOST/AUTH_HOST/ADMIN_HOST do not match BK_CLUSTER_ENV, or this cluster's Load Balancer outlived its node pool (see infra/README.md)" >&2
      failed=1
    elif cf_curl --retry 3 -X DELETE "$cf_api/zones/$CF_ZONE_ID/dns_records/$id" | jq -e '.success == true' >/dev/null; then
      echo "cloudflare: A $fqdn -> $ip (deleted)"
    else
      echo "error: cloudflare: could not delete A $fqdn -> $ip" >&2
      failed=1
    fi
  done <<<"$recs"
  [ "$found" = 1 ] || echo "cloudflare: A $fqdn does not exist — nothing to remove"
  return "$failed"
}

# cf_check_no_other_name <lb_ips> <fqdn>... — fail if an A record of any OTHER
# name in the zone points at an IP about to be released: typically ADMIN_HOST
# missing from this run but set when the record was created, or a host renamed
# since. Reported, not deleted — the names this run was given are the only ones
# it knows to be its own.
cf_check_no_other_name() {
  local want recs ip name failed=0 lb_ips="$1"
  shift
  while read -r want; do
    [ -n "$want" ] || continue
    recs="$(cf_list_a "content=$want")" || {
      echo "error: cloudflare: could not check for other records pointing at $want" >&2
      return 1
    }
    while read -r _ ip name; do
      [ "$ip" = "$want" ] || continue
      _has_line "$name" "$(printf '%s\n' "${@,,}")" && continue
      echo "error: cloudflare: A $name also points at $ip, which is about to be released, and is not one of this run's hosts. Set ADMIN_HOST if it is the admin host, or remove the record by hand (infra/README.md)" >&2
      failed=1
    done <<<"$recs"
  done <<<"$lb_ips"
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
  local app_host="${APP_HOST:-}" auth_host="${AUTH_HOST:-}"
  # Legacy aliases (see scaleway-up.sh) — never for prod: a prod teardown must
  # not go looking for staging's records.
  if [ "$env_name" = staging ]; then
    app_host="${app_host:-${STAGING_APP_HOST:-}}"
    auth_host="${auth_host:-${STAGING_AUTH_HOST:-}}"
  fi
  dns_kept=""
  dns_summary="A records removed (re-created automatically on bring-up)"

  if [ -z "${CF_API_TOKEN:-}" ]; then
    echo "warning: CF_API_TOKEN not set — skipping the Cloudflare DNS cleanup. Any A record still pointing at this environment must be removed by hand (infra/README.md)" >&2
    # In CI a missing secret would otherwise be one line in a green run's log.
    if [ -n "${GITHUB_ACTIONS:-}" ]; then
      echo "::warning::CF_API_TOKEN not set — the Cloudflare A records were not removed (#614)"
    fi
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
    echo "no LoadBalancer IP known for this cluster — checking against the Load Balancer IPs this Scaleway key can see"
    held_ips="$(scw lb ip list zone=all -o template='{{ .IPAddress }}')" || {
      echo "error: could not list Load Balancer IPs — not deleting DNS records blindly" >&2
      return 1
    }
  fi

  # Before deleting anything, so this failure leaves a working environment.
  cf_check_no_other_name "$lb_ips" "$app_host" "$auth_host" "${ADMIN_HOST:-}" || return 1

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
  echo "error: the teardown itself completed, but these A records were left in place and need checking:$dns_kept. Check them BEFORE re-running: with the LoadBalancer gone, re-running deletes them" >&2
  return 1
}
