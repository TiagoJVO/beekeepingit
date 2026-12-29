#!/usr/bin/env bash
# Replaces certificates and their keys after a leak of the cluster's Secrets (NFR-SEC-1, #1103), in
# the cluster of the current kubectl context (docs/operations/backups.md). Safe to run again after a
# failure. Keys go to a folder only this user can read, which is removed at the end.
#
#   replace-certificates.sh <namespace> databases   each database's CA, server and replication pair
#   replace-certificates.sh <namespace> operator    CloudNativePG's CA and webhook pair
#   replace-certificates.sh <namespace> plugin      the Barman Cloud plugin's pairs (after databases)
#   replace-certificates.sh <namespace> site [<ACME directory> <CA file>]
#       the ACME account key, then the site's certificate, then revokes the old one. Both arguments
#       are for a test ACME server only: without them the certificate's own issuer is used.
set -euo pipefail

usage() {
  echo "usage: $0 <namespace> databases|operator|plugin|site [<ACME directory> <CA file>]" >&2
  exit 1
}
die() {
  echo "error: $1" >&2
  exit 1
}

ns="${1:-}" what="${2:-}"
[ -n "$ns" ] || usage
case "$what" in databases | operator | plugin | site) ;; *) usage ;; esac

echo "kubectl context: $(kubectl config current-context)"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
chmod 700 "$work"
umask 077

# poll <what is awaited> <command...>
poll() {
  local awaited="$1" deadline=$((SECONDS + ${BK_CERTIFICATE_WAIT_SECONDS:-600}))
  shift
  until "$@"; do
    [ "$SECONDS" -lt "$deadline" ] || die "gave up waiting for $awaited"
    sleep 3
  done
}

# value <namespace> <secret> <key, with its dots escaped>
value() { kubectl -n "$1" get secret "$2" -o "jsonpath={.data.$3}" | base64 -d; }
uid() { kubectl -n "$1" get secret "$2" --ignore-not-found -o 'jsonpath={.metadata.uid}'; }
remade() { # <namespace> <secret> <old uid>
  local now
  now="$(uid "$1" "$2")" && [ -n "$now" ] && [ "$now" != "$3" ]
}

# --- databases ---------------------------------------------------------------
pod_dir=/dev/shm/replace-certificates

# sign_in <cluster> <dir with ca.crt, tls.crt, tls.key>: as streaming_replica, which may copy the
# whole database, checking the server against ca.crt. psql's message is left in $work/psql.
sign_in() {
  local pod="$1-1" file
  kubectl -n "$ns" exec "$pod" -c postgres -- sh -c "umask 077; mkdir -p $pod_dir" || return 1
  for file in ca.crt tls.crt tls.key; do
    kubectl -n "$ns" exec -i "$pod" -c postgres -- sh -c "umask 077; cat >$pod_dir/$file" <"$2/$file" || return 1
  done
  local status=0
  kubectl -n "$ns" exec "$pod" -c postgres -- psql -Atc 'SELECT 1' \
    "host=127.0.0.1 dbname=postgres user=streaming_replica connect_timeout=5 sslmode=verify-ca sslrootcert=$pod_dir/ca.crt sslcert=$pod_dir/tls.crt sslkey=$pod_dir/tls.key" \
    >"$work/psql" 2>&1 || status=1
  kubectl -n "$ns" exec "$pod" -c postgres -- rm -rf "$pod_dir" || return 1
  return "$status"
}

# keep <cluster> <dir>: the certificates that are in the Secrets now.
keep() {
  mkdir -p "$2"
  value "$ns" "$1-ca" 'ca\.crt' >"$2/ca.crt"
  value "$ns" "$1-replication" 'tls\.crt' >"$2/tls.crt"
  value "$ns" "$1-replication" 'tls\.key' >"$2/tls.key"
}
new_ones_work() { keep "$1" "$work/new" && sign_in "$1" "$work/new"; }

# refused <cluster> <dir> <what psql has to say> <what was tried>
refused() {
  if sign_in "$1" "$2"; then die "$1: $4 still works"; fi
  grep -q "$3" "$work/psql" || {
    cat "$work/psql" >&2
    die "$1: $4 failed, but not for the certificate"
  }
  echo "$1: $4 is refused"
}

database() {
  local c="$1" ca server replication proven=1
  keep "$c" "$work/old"
  sign_in "$c" "$work/old" || {
    proven=""
    cat "$work/psql"
    echo "warning: $c: the current certificates do not work (a run that stopped half-way?); replacing them"
  }
  ca="$(uid "$ns" "$c-ca")" server="$(uid "$ns" "$c-server")" replication="$(uid "$ns" "$c-replication")"

  # The CA first, alone: the others are signed by whatever CA is there when they are made.
  kubectl -n "$ns" delete secret "$c-ca" --ignore-not-found
  poll "a new $c-ca" remade "$ns" "$c-ca" "$ca"
  kubectl -n "$ns" delete secret "$c-server" "$c-replication" --ignore-not-found
  poll "a new $c-server" remade "$ns" "$c-server" "$server"
  poll "a new $c-replication" remade "$ns" "$c-replication" "$replication"

  # No restart: the database reloads them by itself, after a moment.
  poll "$c to use the new certificates" new_ones_work "$c"
  kubectl -n "$ns" exec "$c-1" -c postgres -- psql -U postgres -Atc \
    "SELECT count(pg_terminate_backend(pid)) FROM pg_stat_activity WHERE usename = 'streaming_replica'" >/dev/null

  mkdir -p "$work/mixed"
  cp "$work/old/tls.crt" "$work/old/tls.key" "$work/new/ca.crt" "$work/mixed/"
  refused "$c" "$work/mixed" 'unknown ca' "the old client certificate"
  cp "$work/new/tls.crt" "$work/new/tls.key" "$work/old/ca.crt" "$work/mixed/"
  refused "$c" "$work/mixed" 'certificate verify failed' "a client that trusts the old CA"
  new_ones_work "$c" || die "$c: the new certificates stopped working"
  [ -z "$proven" ] || echo "$c: replaced; the old certificates worked before and are refused now"
  rm -rf "$work/old" "$work/new" "$work/mixed"
}

databases() {
  local c found
  for c in beekeepingit-postgres authentik-db; do
    found="$(kubectl -n "$ns" get clusters.postgresql.cnpg.io "$c" --ignore-not-found -o name)"
    if [ -n "$found" ]; then
      database "$c"
    elif [ "$c" = beekeepingit-postgres ]; then
      die "there is no database in $ns"
    else
      echo "no $c here: skipped"
    fi
  done
}

# --- the operator ------------------------------------------------------------
# A write that goes through the operator's webhooks, without writing anything.
webhooks_answer() {
  kubectl -n "$ns" annotate clusters.postgresql.cnpg.io beekeepingit-postgres --overwrite --dry-run=server \
    "beekeepingit.io/webhook-check=$(date -u +%s)" >/dev/null 2>&1
}

operator() {
  local ca webhook deployment
  deployment="$(kubectl -n cnpg-system get deployment -l app.kubernetes.io/name=cloudnative-pg -o name)"
  [ -n "$deployment" ] || die "there is no CloudNativePG operator in cnpg-system"
  ca="$(uid cnpg-system cnpg-ca-secret)" webhook="$(uid cnpg-system cnpg-webhook-cert)"
  # Until the operator is back, nothing can change a database.
  kubectl -n cnpg-system delete secret cnpg-ca-secret cnpg-webhook-cert --ignore-not-found
  kubectl -n cnpg-system rollout restart "$deployment"
  kubectl -n cnpg-system rollout status "$deployment" --timeout=600s
  poll "a new cnpg-ca-secret" remade cnpg-system cnpg-ca-secret "$ca"
  poll "a new cnpg-webhook-cert" remade cnpg-system cnpg-webhook-cert "$webhook"
  poll "the webhooks to answer with the new certificate" webhooks_answer
  echo "the operator's certificates are replaced and its webhooks answer"
}

# --- cert-manager ------------------------------------------------------------
# renew <namespace> <certificate>: what `cmctl renew` does, without one more tool to install. The old
# Secret serves until the new certificate is ready.
renew() {
  local issuing
  issuing="$(kubectl -n "$1" get certificate "$2" -o 'jsonpath={.status.conditions[?(@.type=="Issuing")].status}')"
  [ "$issuing" != True ] || return 0
  kubectl -n "$1" patch certificate "$2" --subresource=status --type=json -p "[{\"op\":\"add\",\"path\":\"/status/conditions/-\",\"value\":{\"type\":\"Issuing\",\"status\":\"True\",\"reason\":\"ManuallyTriggered\",\"message\":\"replace-certificates.sh\",\"lastTransitionTime\":\"$(date -u +%Y-%m-%dT%H:%M:%SZ)\"}}]"
}
certificate_field() { kubectl -n "$1" get certificate "$2" -o "jsonpath=$3"; }
changed() { # <namespace> <secret> <the certificate before>
  local now
  now="$(value "$1" "$2" 'tls\.crt')" && [ -n "$now" ] && [ "$now" != "$3" ]
}

plugin() {
  local name secret before=() secrets=() i=0
  for name in barman-cloud-client barman-cloud-server; do
    secret="$(certificate_field cnpg-system "$name" '{.spec.secretName}')"
    secrets+=("$secret")
    before+=("$(value cnpg-system "$secret" 'tls\.crt')")
    renew cnpg-system "$name"
  done
  for secret in "${secrets[@]}"; do
    poll "a new certificate in $secret" changed cnpg-system "$secret" "${before[$i]}"
    i=$((i + 1))
  done
  kubectl -n cnpg-system rollout restart deployment/plugin-barman-cloud
  kubectl -n cnpg-system rollout status deployment/plugin-barman-cloud --timeout=600s
  echo "the plugin's certificates are replaced"
}

# --- the site ----------------------------------------------------------------
site_certificate=beekeepingit-gateway-tls
issuer_field() { kubectl get clusterissuer "$issuer" -o "jsonpath=$1"; }
new_account() { # <old account address>
  local uri ready
  uri="$(issuer_field '{.status.acme.uri}')" && ready="$(issuer_field '{.status.conditions[?(@.type=="Ready")].status}')" &&
    [ -n "$uri" ] && [ "$uri" != "$1" ] && [ "$ready" = True ]
}
serial_of() { openssl x509 -noout -serial -in "$1" | cut -d= -f2; }
serves() { # <host> <serial>
  local served
  served="$(openssl s_client -connect "${BK_SITE_ADDRESS:-$1:443}" -servername "$1" </dev/null 2>/dev/null |
    openssl x509 -noout -serial 2>/dev/null | cut -d= -f2)" && [ "$served" = "$2" ]
}

site() {
  local server="${1:-}" ca_file="${2:-}" host secret account uri old_serial new_serial
  command -v certbot >/dev/null 2>&1 || die "certbot is not installed (sudo apt install certbot)"
  issuer="$(certificate_field "$ns" "$site_certificate" '{.spec.issuerRef.name}')"
  host="$(certificate_field "$ns" "$site_certificate" '{.spec.dnsNames[0]}')"
  secret="$(certificate_field "$ns" "$site_certificate" '{.spec.secretName}')"
  account="$(issuer_field '{.spec.acme.privateKeySecretRef.name}')"
  [ -n "$server" ] || server="$(issuer_field '{.spec.acme.server}')"
  [ -n "$account" ] && [ -n "$server" ] || die "the issuer '$issuer' is not an ACME issuer"
  [ -z "$ca_file" ] || export REQUESTS_CA_BUNDLE="$ca_file"

  # The certificate to revoke at the end, and its key. A run that already renewed it must not
  # revoke the new one instead, so they are kept until the revocation worked.
  local keep="${BK_CERTIFICATE_DIR:-$HOME/beekeepingit-old-certificate-$ns}"
  if [ -f "$keep/tls.key" ]; then
    echo "found the old certificate of an earlier run in $keep: going on with that one"
  else
    mkdir -p "$keep"
    value "$ns" "$secret" 'tls\.crt' | openssl x509 >"$keep/tls.crt"
    value "$ns" "$secret" 'tls\.key' >"$keep/tls.key"
  fi
  old_serial="$(serial_of "$keep/tls.crt")"
  value "$ns" "$secret" 'tls\.crt' | openssl x509 >"$work/now.crt"

  # A new account first: whoever has the account's key could revoke the new certificate.
  uri="$(issuer_field '{.status.acme.uri}')"
  kubectl -n cert-manager delete secret "$account" --ignore-not-found
  poll "a new ACME account" new_account "$uri"

  if [ "$(serial_of "$work/now.crt")" = "$old_serial" ]; then
    local before
    before="$(value "$ns" "$secret" 'tls\.crt')"
    renew "$ns" "$site_certificate"
    poll "a new certificate in $secret" changed "$ns" "$secret" "$before"
  fi
  value "$ns" "$secret" 'tls\.crt' | openssl x509 >"$work/new.crt"
  new_serial="$(serial_of "$work/new.crt")"
  [ "$(openssl x509 -noout -pubkey -in "$work/new.crt")" != "$(openssl x509 -noout -pubkey -in "$keep/tls.crt")" ] ||
    die "the new certificate has the old key"
  poll "https://$host to serve the new certificate" serves "$host" "$new_serial"
  echo "the site serves the new certificate, serial $new_serial"

  certbot revoke --non-interactive --no-delete-after-revoke --reason keycompromise --server "$server" \
    --cert-path "$keep/tls.crt" --key-path "$keep/tls.key" \
    --config-dir "$work/certbot" --work-dir "$work/certbot" --logs-dir "$work/certbot" ||
    die "the old certificate was NOT revoked. Run this again; it is kept in $keep"
  rm -rf "$keep"
  echo "revoked the old certificate, serial $old_serial"
  openssl x509 -noout -ext crlDistributionPoints -in "$work/new.crt" || true
}

case "$what" in
  databases) databases ;;
  operator) operator ;;
  plugin) plugin ;;
  site) site "${3:-}" "${4:-}" ;;
esac
