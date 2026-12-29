#!/usr/bin/env bash
# Replaces and revokes a site's certificate with infra/cluster/replace-certificates.sh (#1103), on a
# throwaway k3d cluster whose ACME server is Pebble. Run by backup-drill.yml after
# infra/cluster/up.sh. It needs docker, certbot, jq and openssl.
#
# Not covered: Let's Encrypt itself, its limits and its revocation lists.
set -Eeuo pipefail
trap 'echo "::error::replace-site-certificate-test.sh failed at line $LINENO: $BASH_COMMAND"' ERR

: "${CERT_MANAGER_VERSION:?}" "${PEBBLE_VERSION:?}"

context="$(kubectl config current-context)"
case "$context" in
  k3d-*) ;;
  *) echo "error: '$context' is not a k3d cluster" >&2 && exit 1 ;;
esac

ns="site-drill"
# A name of the cluster's own, so that cert-manager's self-check reaches Traefik under it.
host=traefik.kube-system.svc.cluster.local
image="ghcr.io/letsencrypt/pebble:$PEBBLE_VERSION"
work="$(mktemp -d)"
pids=() copy=""
cleanup() {
  [ "${#pids[@]}" = 0 ] || kill "${pids[@]}" 2>/dev/null || true
  [ -z "$copy" ] || docker rm "$copy" >/dev/null 2>&1 || true
  rm -rf "$work"
}
trap cleanup EXIT

k() { kubectl --context "$context" "$@"; }
fail() {
  echo "::error::$1"
  exit 1
}
retry() {
  local deadline=$((SECONDS + $1))
  shift
  until "$@"; do
    [ "$SECONDS" -lt "$deadline" ] || return 1
    sleep 3
  done
}
# forward <namespace> <resource> <port>: sets `forwarded` to the local port.
forward() {
  local log="$work/forward-$3"
  k -n "$1" port-forward "$2" ":$3" >"$log" 2>&1 &
  pids+=($!)
  retry 120 grep -q '^Forwarding' "$log" || fail "no way to $2: $(cat "$log")"
  forwarded="$(sed -n 's/^Forwarding from 127\.0\.0\.1:\([0-9]*\).*/\1/p' "$log")"
}

helm --kube-context "$context" upgrade --install cert-manager cert-manager \
  --repo https://charts.jetstack.io --version "$CERT_MANAGER_VERSION" \
  --namespace cert-manager --create-namespace --set crds.enabled=true --wait

# Pebble's own root, which its HTTPS certificate is signed by.
copy="$(docker create "$image")"
docker cp "$copy:/test/certs/pebble.minica.pem" "$work/pebble.pem"

k -n cert-manager apply -f - <<YAML
apiVersion: apps/v1
kind: Deployment
metadata: { name: pebble }
spec:
  selector: { matchLabels: { app: pebble } }
  template:
    metadata: { labels: { app: pebble } }
    spec:
      containers:
        - name: pebble
          image: $image
          env:
            # Its own look at the challenge is not what is tried here.
            - { name: PEBBLE_VA_ALWAYS_VALID, value: "1" }
---
apiVersion: v1
kind: Service
metadata: { name: pebble }
spec:
  selector: { app: pebble }
  ports:
    - { name: acme, port: 14000 }
    - { name: management, port: 15000 }
YAML
k -n cert-manager rollout status deployment/pebble --timeout=300s

k create namespace "$ns"
k -n "$ns" apply -f - <<YAML
apiVersion: cert-manager.io/v1
kind: ClusterIssuer
metadata: { name: pebble }
spec:
  acme:
    server: https://pebble:14000/dir
    caBundle: $(base64 -w0 "$work/pebble.pem")
    privateKeySecretRef: { name: pebble-account-key }
    solvers:
      - http01: { ingress: { ingressClassName: traefik } }
---
# Something for the Ingress to point at; nothing is asked of it.
apiVersion: v1
kind: Pod
metadata: { name: web, labels: { app: web } }
spec:
  containers:
    - { name: pause, image: rancher/mirrored-pause:3.6 }
---
apiVersion: v1
kind: Service
metadata: { name: web }
spec:
  selector: { app: web }
  ports:
    - { port: 80 }
---
apiVersion: networking.k8s.io/v1
kind: Ingress
metadata:
  name: beekeepingit-gateway
  annotations: { cert-manager.io/cluster-issuer: pebble }
spec:
  ingressClassName: traefik
  tls:
    - { hosts: [$host], secretName: beekeepingit-gateway-tls }
  rules:
    - host: $host
      http:
        paths:
          - { path: /, pathType: Prefix, backend: { service: { name: web, port: { number: 80 } } } }
YAML
certificate_there() { k -n "$ns" get certificate beekeepingit-gateway-tls >/dev/null 2>&1; }
retry 120 certificate_there || fail "cert-manager made no Certificate"
k -n "$ns" wait --for=condition=Ready certificate/beekeepingit-gateway-tls --timeout=300s
retry 300 k -n kube-system get service traefik

forward kube-system service/traefik 443
site="127.0.0.1:$forwarded"
forward cert-manager deployment/pebble 14000
acme="https://localhost:$forwarded/dir"
forward cert-manager deployment/pebble 15000
management="https://localhost:$forwarded"

serial() {
  k -n "$ns" get secret beekeepingit-gateway-tls -o 'jsonpath={.data.tls\.crt}' | base64 -d |
    openssl x509 -noout -serial | cut -d= -f2
}
status() { curl -sS --cacert "$work/pebble.pem" "$management/cert-status-by-serial/$1" | jq -r .Status; }
account() { k get clusterissuer pebble -o 'jsonpath={.status.acme.uri}'; }

old="$(serial)" old_account="$(account)"
[ "$(status "$old")" = Valid ] || fail "Pebble does not know the first certificate"
BK_SITE_ADDRESS="$site" BK_CERTIFICATE_DIR="$work/old-certificate" \
  infra/cluster/replace-certificates.sh "$ns" site "$acme" "$work/pebble.pem"
new="$(serial)"
[ "$new" != "$old" ] || fail "the certificate was not replaced"
[ "$(account)" != "$old_account" ] || fail "the ACME account was not replaced"
[ "$(status "$old")" = Revoked ] || fail "the old certificate is not revoked: $(status "$old")"
[ "$(status "$new")" = Valid ] || fail "the new certificate is not valid: $(status "$new")"
[ ! -e "$work/old-certificate" ] || fail "the old key was left behind"
echo "the site's certificate was replaced, $old revoked and $new served"
