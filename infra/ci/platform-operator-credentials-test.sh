#!/usr/bin/env bash
# Where the platform operator's first credentials come from (#899, NFR-SEC-1), checked against a
# live cluster because `lookup` is empty in an offline render. Renders server-side, installs
# nothing, and never prints a credential. Usage: <this> <namespace with the release installed>
set -euo pipefail

namespace="$1"
chart="$(cd "$(dirname "${BASH_SOURCE[0]}")/../helm/beekeepingit" && pwd)"
scratch="operator-credentials-test"
input="beekeepingit-authentik-operator-credentials"

# render <namespace>: the operator Secret as an upgrade would apply it there. --namespace is the
# release's own: a server-side render refuses objects that belong to a release in another one.
render() {
  helm template beekeepingit "$chart" --namespace "$namespace" -f "$chart/environments/dev.yaml" --dry-run=server \
    --set "global.namespace=$1" --show-only charts/authentik/templates/platform-operator-secret.yaml
}
value() { sed -n "s/^  $1: \"\\(.*\\)\"\$/\\1/p" <<<"$2"; }
fail() {
  echo "✗ [platform-operator] $1" >&2
  exit 1
}

out="$(render "$namespace")"
for key in email password password-hash subject; do
  installed="$(kubectl -n "$namespace" get secret beekeepingit-platform-operator \
    -o "jsonpath={.data.$key}" | base64 -d)"
  [ -n "$installed" ] || fail "the release created no operator $key"
  [ "$(value "$key" "$out")" = "$installed" ] || fail "an upgrade would replace the stored $key"
done

kubectl create namespace "$scratch" >/dev/null
trap 'kubectl delete namespace "$scratch" --wait=false >/dev/null' EXIT
# owner_sets <email> <password>: what scaleway-up.sh creates from the owner's secrets.
owner_sets() {
  kubectl -n "$scratch" create secret generic "$input" --from-literal=email="$1" \
    --from-literal=password="$2" --dry-run=client -o yaml | kubectl apply -f - >/dev/null
}

chosen="$(head -c 24 /dev/urandom | base64 | tr -dc 'A-Za-z0-9')-chosen"
owner_sets owner@example.test "$chosen"
out="$(render "$scratch")"
[ "$(value email "$out")" = owner@example.test ] || fail "the owner's email is not used"
[ "$(value password "$out")" = "$chosen" ] || fail "the owner's password is not used"

owner_sets owner@example.test ""
out="$(render "$scratch")"
generated="$(value password "$out")"
[ "${#generated}" -ge 32 ] || fail "an empty password is not replaced by a generated one"

owner_sets "" too-short
if err="$(render "$scratch" 2>&1 >/dev/null)"; then fail "a short password was accepted"; fi
grep -q "at least 16 characters" <<<"$err" || fail "the short password failed for another reason"

# Once stored, later input changes nothing.
owner_sets owner@example.test "$chosen"
stored="$(render "$scratch")"
kubectl apply -f - <<<"$stored" >/dev/null
kubectl -n "$scratch" annotate secret beekeepingit-platform-operator \
  meta.helm.sh/release-name=beekeepingit "meta.helm.sh/release-namespace=$namespace" >/dev/null
owner_sets other@example.test "another-$chosen"
[ "$(render "$scratch")" = "$stored" ] || fail "the owner's input replaced stored credentials"

echo "› [platform-operator] stored, chosen, generated and refused credentials all behave"
