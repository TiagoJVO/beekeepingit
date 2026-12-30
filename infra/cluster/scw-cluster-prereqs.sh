#!/usr/bin/env bash
# Sourced (not executed) by scaleway-up.sh and scaleway-scale-up.sh (#539).
# Defines install_cluster_prereqs, which installs/upgrades every
# cluster-scoped prerequisite Kapsule doesn't bundle for free the way local
# k3d does (the CloudNativePG operator and its backup plugin, an ingress
# controller, cert-manager),
# pushes Traefik's freshly assigned LoadBalancer IP to Cloudflare if
# configured, and installs Flux's controllers.
#
# All idempotent `helm upgrade --install`/`flux install` calls, so calling
# this on both a brand-new cluster (scaleway-up.sh) and a cluster whose nodes
# were just scaled back up from 0 (scaleway-scale-up.sh) is the same call —
# the pods it's (re)installing live on the nodes a scale-down just deleted,
# so coming back needs the exact same steps a first-ever bring-up does.
#
# Requires app_host/auth_host to already be set by the caller (used only for
# the optional Cloudflare DNS push), optionally admin_host (empty simply skips
# that one A record — #556), and kubectl/helm/flux already checked on PATH.

# shellcheck source=infra/cluster/scw-cloudflare-dns.sh
. "$(dirname "${BASH_SOURCE[0]}")/scw-cloudflare-dns.sh"

install_cluster_prereqs() {
  # OCI registry, not the classic `https://cloudnative-pg.github.io/charts` Helm
  # repo — that URL 301s to a domain whose DNS delegation is currently dead, so
  # `helm repo add` fails outright. See the longer note in up.sh; keep both call
  # sites on the same source.
  # Pinned, and to the same version as up.sh: raising it restarts the database on the next resume (#890).
  echo "installing/upgrading the CloudNativePG operator"
  # renovate: datasource=docker depName=ghcr.io/cloudnative-pg/charts/cloudnative-pg
  helm upgrade --install cnpg-operator oci://ghcr.io/cloudnative-pg/charts/cloudnative-pg \
    --version 0.29.2 \
    --namespace cnpg-system --create-namespace --wait

  echo "installing/upgrading Traefik (ingress controller — k3d bundles this, Kapsule doesn't)"
  helm repo add traefik https://traefik.github.io/charts >/dev/null
  helm repo update traefik >/dev/null
  # Real client addresses (#416, #882). Kapsule's Load Balancer is a TCP proxy, so on its own
  # Traefik, and authentik behind it, see one internal address for every visitor, and the
  # per-IP limits (`gateway.authRateLimits`) would put everybody in one bucket. So PROXY
  # protocol v2 is on for every Scaleway cluster: the Load Balancer sends the client address
  # along and Traefik reads it, from private/CGNAT (in-cluster and VPC) peers only. Traefik
  # still accepts connections without the header, so in-cluster calls to the public hosts work.
  # TRAEFIK_PROXY_PROTOCOL=false is the way back; turn the per-IP limits off with it.
  local traefik_args
  case "${TRAEFIK_PROXY_PROTOCOL:-true}" in
    true)
      local peers='{10.0.0.0/8,172.16.0.0/12,192.168.0.0/16,100.64.0.0/10}'
      traefik_args=(
        --set "ports.web.proxyProtocol.trustedIPs=$peers"
        --set "ports.websecure.proxyProtocol.trustedIPs=$peers"
        --set-string 'service.annotations.service\.beta\.kubernetes\.io/scw-loadbalancer-proxy-protocol-v2=true'
      )
      ;;
    false) traefik_args=(--reset-values) ;;
    *)
      echo "error: TRAEFIK_PROXY_PROTOCOL must be 'true', 'false' or unset, not '$TRAEFIK_PROXY_PROTOCOL'" >&2
      exit 1
      ;;
  esac
  # renovate: datasource=helm depName=traefik registryUrl=https://traefik.github.io/charts
  helm upgrade --install traefik traefik/traefik \
    --version 43.4.0 \
    --namespace traefik --create-namespace --wait "${traefik_args[@]}"

  # Dynamic DNS. Kapsule assigns Traefik's LoadBalancer a fresh IP on every
  # (re)install (we don't reserve a static one — see scaleway-up.sh's header),
  # so push the current IP to Cloudflare here. DNS-only (proxied:false) so
  # cert-manager's HTTP-01 challenge can reach it; low TTL so the change
  # propagates fast. Idempotent — re-running just re-points the records.
  # Skipped unless CF_API_TOKEN is set.
  if [ -n "${CF_API_TOKEN:-}" ]; then
    for bin in curl jq; do
      command -v "$bin" >/dev/null 2>&1 || {
        echo "error: '$bin' is required for the Cloudflare DNS update (CF_API_TOKEN is set)" >&2
        exit 1
      }
    done
    : "${CF_ZONE_ID:?set CF_ZONE_ID (the zone ID) when CF_API_TOKEN is set}"
    if [ -z "$app_host" ] || [ -z "$auth_host" ]; then
      echo "error: set APP_HOST and AUTH_HOST (e.g. beekeepingit-rc.melargil.pt / auth.beekeepingit-rc.melargil.pt) when CF_API_TOKEN is set" >&2
      exit 1
    fi

    echo "waiting for Traefik's LoadBalancer IP (Kapsule assigns it a moment after the Service is created)"
    lb_ip=""
    for _ in {1..60}; do
      lb_ip="$(kubectl -n traefik get svc traefik -o jsonpath='{.status.loadBalancer.ingress[0].ip}' 2>/dev/null || true)"
      [ -n "$lb_ip" ] && break
      sleep 5
    done
    if [ -z "$lb_ip" ]; then
      echo "error: Traefik LoadBalancer IP not assigned within 5 minutes" >&2
      exit 1
    fi
    echo "Traefik LoadBalancer IP: $lb_ip"

    # Leave exactly one A record for the name: DNS-only, on the current IP. An
    # update sets every field a create does, so a record switched to proxied by
    # hand does not stay that way (#709). The record kept is one already on this
    # IP if there is any (Cloudflare refuses to update another into a copy of
    # it); surplus ones go LAST, so no failure can leave only a stale one.
    cf_upsert_a() {
      local fqdn="$1" ip="$2" recs id cur name rec_id="" fields
      recs="$(cf_list_a "name=$fqdn")"
      while read -r id cur name; do
        [ "$name" = "${fqdn,,}" ] || continue
        if [ -z "$rec_id" ] || [ "$cur" = "$ip" ]; then rec_id="$id"; fi
      done <<<"$recs"
      fields="$(jq -nc --arg ip "$ip" '{content: $ip, ttl: 120, proxied: false}')"
      if [ -n "$rec_id" ]; then
        cf_curl --retry 3 -X PATCH -H "Content-Type: application/json" \
          "$cf_api/zones/$CF_ZONE_ID/dns_records/$rec_id" \
          --data "$fields" | jq -e '.success == true' >/dev/null
        echo "cloudflare: A $fqdn -> $ip (updated)"
      else
        cf_curl -X POST -H "Content-Type: application/json" \
          "$cf_api/zones/$CF_ZONE_ID/dns_records" \
          --data "$(jq -c --arg n "$fqdn" '{type: "A", name: $n} + .' <<<"$fields")" |
          jq -e '.success == true' >/dev/null
        echo "cloudflare: A $fqdn -> $ip (created)"
      fi
      while read -r id cur name; do
        if [ "$name" != "${fqdn,,}" ] || [ "$id" = "$rec_id" ]; then continue; fi
        cf_curl --retry 3 -X DELETE "$cf_api/zones/$CF_ZONE_ID/dns_records/$id" |
          jq -e '.success == true' >/dev/null
        echo "cloudflare: surplus A $fqdn -> $cur (deleted)"
      done <<<"$recs"
    }
    cf_upsert_a "$app_host" "$lb_ip"
    cf_upsert_a "$auth_host" "$lb_ip"
    # The admin SPA's own origin (#449, ADR-0016) — OPTIONAL, unlike the two
    # above: `production-gate` has no ADMIN_HOST variable today, so hard-
    # requiring it would break the next prod bring-up.
    #
    # What makes leaving it soft acceptable, stated precisely: with cert-manager
    # enabled, `gateway.assertPublicHostnames` fails the chart render when
    # `gateway.adminHost` or `global.adminOrigin` is left at a `.local`/
    # `.localhost` default, and when `global.adminOrigin` is set while
    # `gateway.adminHost` is empty (#556). So the values-side mistake that
    # actually killed staging's ACME renewal is now loud at render time.
    #
    # What it does NOT cover: DNS. Nothing here verifies that a configured
    # host RESOLVES — an unset ADMIN_HOST simply means no admin A record, and
    # the chart cannot see that. Order therefore matters: create the A record
    # (this script, via ADMIN_HOST) BEFORE adding `gateway.adminHost` to the
    # deployed gitops values, or the multi-SAN order trades a rejectedIdentifier
    # failure for a failed HTTP-01 challenge — and one failed authorization
    # invalidates the whole order, taking the app/auth certs down with it.
    # An `if` rather than `[ -n ... ] && cf_upsert_a ...` so a false test as
    # the last statement can't trip `set -e`.
    if [ -n "${admin_host:-}" ]; then
      cf_upsert_a "$admin_host" "$lb_ip"
    else
      echo "ADMIN_HOST not set — skipping the admin host's A record"
    fi
  else
    echo "CF_API_TOKEN not set — skipping the Cloudflare DNS update (point DNS by hand if needed)"
  fi

  echo "installing/upgrading cert-manager"
  helm repo add jetstack https://charts.jetstack.io >/dev/null
  helm repo update jetstack >/dev/null
  # renovate: datasource=helm depName=cert-manager registryUrl=https://charts.jetstack.io
  helm upgrade --install cert-manager jetstack/cert-manager \
    --version v1.22.0 \
    --namespace cert-manager --create-namespace --wait \
    --set crds.enabled=true

  # Database backups (NFR-DR-1, #92), next to the operator; it needs cert-manager. It has wide
  # rights over the cluster (ADR-0028), so it is installed only once the owner has set up a backup
  # key; one that is there is upgraded also by a run that is not given the keys (scale-up). The
  # version is the one backup-drill.yml tests (chart 0.9.0 is plugin 0.16.0).
  if [ -n "${BACKUP_APP_ACCESS_KEY:-}" ] ||
    helm -n cnpg-system status plugin-barman-cloud >/dev/null 2>&1; then
    echo "installing/upgrading the Barman Cloud plugin"
    # renovate: datasource=docker depName=ghcr.io/cloudnative-pg/charts/plugin-barman-cloud
    helm upgrade --install plugin-barman-cloud oci://ghcr.io/cloudnative-pg/charts/plugin-barman-cloud \
      --version 0.9.0 \
      --namespace cnpg-system --wait \
      --set resources.requests.cpu=10m --set resources.requests.memory=64Mi \
      --set resources.limits.cpu=250m --set resources.limits.memory=256Mi
  fi

  # Flux controllers (same as the beekeepingit-gitops README's dev prerequisite
  # — imperative, not GitOps-managed, per ADR-0009). Base controllers only: Flux
  # is read-only (D-27/ADR-0018 dropped image-automation).
  echo "installing Flux controllers"
  flux install
  flux check
}
