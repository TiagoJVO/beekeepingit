#!/usr/bin/env bash
# Replaces certificates and their keys after a leak of the cluster's Secrets (NFR-SEC-1, #1103), in
# the cluster of the current kubectl context (docs/operations/backups.md). Safe to run again after a
# failure. Keys go to a folder only this user can read, which is removed at the end.
#
#   replace-certificates.sh <namespace> databases   each database's CA, server and replication pair
#   replace-certificates.sh <namespace> operator    CloudNativePG's CA and webhook pair
#   replace-certificates.sh <namespace> cert-manager  cert-manager's webhook CA (before the two below)
#   replace-certificates.sh <namespace> plugin      the Barman Cloud plugin's pairs (after databases)
#   replace-certificates.sh <namespace> site [<ACME directory> <CA file>]
#       deactivates and replaces the ACME account, replaces the site's certificate, then revokes the
#       old one. Needs python3-acme. Both arguments are for a test ACME server only: without them the
#       certificate's own issuer is used.
set -euo pipefail

usage() {
  echo "usage: $0 <namespace> databases|operator|cert-manager|plugin|site [<ACME directory> <CA file>]" >&2
  exit 1
}
die() {
  echo "error: $1" >&2
  exit 1
}

ns="${1:-}" what="${2:-}"
[ -n "$ns" ] || usage
case "$what" in databases | operator | cert-manager | plugin | site) ;; *) usage ;; esac
script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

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
# cert-manager keeps the CA it had in the webhooks' bundle, beside the new one, so that a rotation is
# smooth. After a leak it has to go: whoever has its key could still pose as the webhook.
webhook_has_new_ca_only() {
  local ca kind all i
  ca="$(kubectl -n cert-manager get secret cert-manager-webhook-ca -o 'jsonpath={.data.ca\.crt}')" && [ -n "$ca" ] || return 1
  for kind in validatingwebhookconfiguration mutatingwebhookconfiguration; do
    all="$(kubectl get "$kind" cert-manager-webhook --ignore-not-found -o 'jsonpath={range .webhooks[*]}{.clientConfig.caBundle}{"\n"}{end}')" || return 1
    i=0
    while read -r bundle; do
      [ -z "$bundle" ] || [ "$bundle" = "$ca" ] || kubectl patch "$kind" cert-manager-webhook --type=json \
        -p "[{\"op\":\"replace\",\"path\":\"/webhooks/$i/clientConfig/caBundle\",\"value\":\"$ca\"}]" >/dev/null || return 1
      i=$((i + 1))
    done <<<"$all"
  done
  # A write that goes through the webhook, without writing anything: it serves a certificate of the
  # new CA, which is now the only one trusted.
  kubectl -n "$ns" apply --dry-run=server -f - >/dev/null 2>&1 <<YAML
apiVersion: cert-manager.io/v1
kind: Certificate
metadata: { name: replace-certificates-check }
spec: { secretName: replace-certificates-check, dnsNames: [check.invalid], issuerRef: { name: check } }
YAML
}

cert_manager() {
  local ca
  ca="$(uid cert-manager cert-manager-webhook-ca)"
  kubectl -n cert-manager delete secret cert-manager-webhook-ca --ignore-not-found
  poll "a new cert-manager-webhook-ca" remade cert-manager cert-manager-webhook-ca "$ca"
  poll "cert-manager's webhook to answer with the new CA alone" webhook_has_new_ca_only
  echo "cert-manager's webhook CA is replaced, the old one is trusted no more, and the webhook answers"
}

certificate_field() { kubectl -n "$1" get certificate "$2" -o "jsonpath=$3"; }
issuing_field() { certificate_field "$1" "$2" "{.status.conditions[?(@.type==\"Issuing\")].$3}"; }
# renew <namespace> <certificate>: what `cmctl renew` does, without one more tool to install. The old
# Secret serves until the new certificate is ready. A failed try leaves its condition behind, which
# is replaced: there can be only one.
renew() {
  local at path condition
  [ "$(issuing_field "$1" "$2" status)" != True ] || return 0
  at="$(certificate_field "$1" "$2" '{range .status.conditions[*]}{.type}{"\n"}{end}' | grep -nx Issuing | cut -d: -f1 || true)"
  if [ -n "$at" ]; then path="/status/conditions/$((at - 1))" condition=replace; else path=/status/conditions/- condition=add; fi
  kubectl -n "$1" patch certificate "$2" --subresource=status --type=json -p "[{\"op\":\"$condition\",\"path\":\"$path\",\"value\":{\"type\":\"Issuing\",\"status\":\"True\",\"reason\":\"ManuallyTriggered\",\"message\":\"replace-certificates.sh\",\"lastTransitionTime\":\"$(date -u +%Y-%m-%dT%H:%M:%SZ)\"}}]"
}
# issued <namespace> <certificate> <secret> <the certificate before>. Stops when cert-manager gave up.
issued() {
  local now
  [ "$(issuing_field "$1" "$2" status)" != False ] ||
    die "cert-manager could not issue '$2': $(issuing_field "$1" "$2" message)"
  now="$(value "$1" "$3" 'tls\.crt')" && [ -n "$now" ] && [ "$now" != "$4" ]
}

plugin() {
  local name secret before=() secrets=() i=0 names=(barman-cloud-client barman-cloud-server)
  if [ -z "$(kubectl -n cnpg-system get deployment plugin-barman-cloud --ignore-not-found -o name)" ]; then
    echo "there is no Barman Cloud plugin here: skipped"
    return 0
  fi
  for name in "${names[@]}"; do
    secret="$(certificate_field cnpg-system "$name" '{.spec.secretName}')"
    secrets+=("$secret")
    before+=("$(value cnpg-system "$secret" 'tls\.crt')")
    renew cnpg-system "$name"
  done
  for secret in "${secrets[@]}"; do
    poll "a new certificate in $secret" issued cnpg-system "${names[$i]}" "$secret" "${before[$i]}"
    i=$((i + 1))
  done
  kubectl -n cnpg-system rollout restart deployment/plugin-barman-cloud
  kubectl -n cnpg-system rollout status deployment/plugin-barman-cloud --timeout=600s
  echo "the plugin's certificates are replaced"
}

# --- the site ----------------------------------------------------------------
# The system's python, which is where apt puts python3-acme.
python="${BK_PYTHON:-/usr/bin/python3}"
site_certificate=beekeepingit-gateway-tls
issuer_field() { kubectl get clusterissuer "$issuer" -o "jsonpath=$1"; }
new_account() { # <old account address>
  local uri ready
  uri="$(issuer_field '{.status.acme.uri}')" && ready="$(issuer_field '{.status.conditions[?(@.type=="Ready")].status}')" &&
    [ -n "$uri" ] && [ "$uri" != "$1" ] && [ "$ready" = True ]
}
serial_of() { openssl x509 -noout -serial -in "$1" | cut -d= -f2; }
public_key() { openssl x509 -noout -pubkey -in "$1"; }
serves() { # <host> <serial>
  local served
  served="$(openssl s_client -connect "${BK_SITE_ADDRESS:-$1:443}" -servername "$1" </dev/null 2>/dev/null |
    openssl x509 -noout -serial 2>/dev/null | cut -d= -f2)" && [ "$served" = "$2" ]
}
# recorded <file>: its content, when a run of the last day wrote it, so of this incident.
recorded() { [ -n "$(find "$1" -mmin -1440 2>/dev/null)" ] && cat "$1"; }

# keep_current: the certificate in the Secret and its key, in $keep/<serial>/. Written aside first and
# checked, so that a run that stops never leaves half a key where a good one was.
keep_current() {
  local aside="$keep/aside" serial
  rm -rf "$aside"
  mkdir -p "$aside"
  value "$ns" "$secret" 'tls\.crt' | openssl x509 >"$aside/tls.crt"
  value "$ns" "$secret" 'tls\.key' >"$aside/tls.key"
  [ "$(openssl pkey -pubout -in "$aside/tls.key" 2>/dev/null)" = "$(public_key "$aside/tls.crt")" ] || {
    rm -rf "$aside"
    die "the key and the certificate in the Secret '$secret' do not match: nothing was changed"
  }
  serial="$(serial_of "$aside/tls.crt")"
  if [ -e "$keep/$serial" ]; then rm -rf "$aside"; else mv "$aside" "$keep/$serial"; fi
}

# Once per incident. The account is deactivated first: deleting its Secret alone leaves it valid,
# and its key could revoke the new certificate, or order others for our hosts. Its address is
# recorded as soon as that worked, so that a run that stops there does not take the new account for
# the leaked one.
replace_account() {
  local account uri at old
  account="$(issuer_field '{.spec.acme.privateKeySecretRef.name}')"
  uri="$(issuer_field '{.status.acme.uri}')"
  old="$(recorded "$keep/old-account" || true)"
  if [ -z "$old" ]; then
    old="$uri"
    if [ -n "$(uid cert-manager "$account")" ]; then
      value cert-manager "$account" 'tls\.key' >"$work/account.key"
      # A test server is reached under another name than the cluster knows it by.
      at="$uri"
      [ -z "$test_server" ] || at="$(cut -d/ -f1-3 <<<"$server")/$(cut -d/ -f4- <<<"$uri")"
      "$python" "$script_dir/acme-requests.py" "$server" "$ca_file" deactivate "$at" "$work/account.key" ||
        die "the old ACME account could not be deactivated; its key stays in the Secret '$account'"
    fi
    echo "$old" >"$keep/old-account"
  fi
  # Still the old one: its Secret goes, and cert-manager makes another account.
  [ "$uri" != "$old" ] || kubectl -n cert-manager delete secret "$account" --ignore-not-found
  poll "a new ACME account" new_account "$old"
}

site() {
  local host before now new_serial from dir serial said failed=""
  server="${1:-}" ca_file="${2:-}" test_server="${1:-}"
  "$python" -c 'import acme' 2>/dev/null || die "python3-acme is not installed (sudo apt install python3-acme)"
  issuer="$(certificate_field "$ns" "$site_certificate" '{.spec.issuerRef.name}')"
  host="$(certificate_field "$ns" "$site_certificate" '{.spec.dnsNames[0]}')"
  secret="$(certificate_field "$ns" "$site_certificate" '{.spec.secretName}')"
  [ -n "$server" ] || server="$(issuer_field '{.spec.acme.server}')"
  [ -n "$server" ] && [ -n "$(issuer_field '{.spec.acme.privateKeySecretRef.name}')" ] ||
    die "the issuer '$issuer' is not an ACME issuer"

  # The certificates to revoke stay here, one folder each, until their revocation worked.
  keep="${BK_CERTIFICATE_DIR:-$HOME/beekeepingit-old-certificate-$ns}"
  mkdir -p "$keep"
  before="$(value "$ns" "$secret" 'tls\.crt')"
  now="$(openssl x509 -noout -serial <<<"$before" | cut -d= -f2)"
  from="$(recorded "$keep/renewing" || true)"
  if [ -n "$from" ] && [ "$from" != "$now" ]; then
    echo "not renewing: serial $now is already the replacement an earlier run of the last day made."
    echo "If it has leaked since, remove $keep/renewing and $keep/old-account, and run this again."
  else
    keep_current
    from="$now"
  fi

  replace_account

  if [ "$from" = "$now" ]; then
    echo "$now" >"$keep/renewing"
    renew "$ns" "$site_certificate"
    poll "a new certificate in $secret" issued "$ns" "$site_certificate" "$secret" "$before"
  fi
  value "$ns" "$secret" 'tls\.crt' | openssl x509 >"$work/new.crt"
  new_serial="$(serial_of "$work/new.crt")"
  for dir in "$keep"/*/; do
    [ ! -f "$dir/tls.crt" ] || [ "$(public_key "$work/new.crt")" != "$(public_key "$dir/tls.crt")" ] ||
      die "the new certificate has the key of the one in $dir"
  done
  poll "https://$host to serve the new certificate" serves "$host" "$new_serial"
  echo "the site serves the new certificate, serial $new_serial"

  for dir in "$keep"/*/; do
    [ -f "$dir/tls.crt" ] || continue
    serial="$(serial_of "$dir/tls.crt")"
    if ! openssl x509 -noout -checkend 0 -in "$dir/tls.crt" >/dev/null; then
      said=expired
    elif ! said="$("$python" "$script_dir/acme-requests.py" "$server" "$ca_file" revoke "$dir/tls.crt" "$dir/tls.key")"; then
      echo "error: serial $serial was NOT revoked; it is kept in $dir" >&2
      failed=1
      continue
    fi
    echo "the old certificate, serial $serial: $said"
    rm -rf "$dir"
  done
  [ -z "$failed" ] || die "run this again"
  # What stays in the folder holds no key: it says what was renewed, so that another run does not.
  openssl x509 -noout -ext crlDistributionPoints -in "$work/new.crt" 2>/dev/null || true
}

case "$what" in
  databases) databases ;;
  operator) operator ;;
  cert-manager) cert_manager ;;
  plugin) plugin ;;
  site) site "${3:-}" "${4:-}" ;;
esac
