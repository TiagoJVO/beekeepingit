#!/bin/sh
# Fill this image's Content-Security-Policy with the origins its bundle calls
# (NFR-SEC-1, #462). Run by the Dockerfile while the image is built:
#
#   render-csp.sh <nginx.conf> <web root> <VARIABLE>...
#
# Each VARIABLE is read from the environment and replaces `__VARIABLE__` in the
# config. BUILD time rather than container start, because the bundle's own URLs
# are compiled in: an image belongs to one environment, and a policy chosen
# later could only disagree with it.
#
# The policy is enforcing, so a wrong host breaks sign-in while `nginx -t` is
# green and the pod is Ready. Hence no default and no fallback: a value that is
# missing, malformed, or not an origin the bundle calls fails the build.
#
# client/ and admin/ each carry this file because a Docker build context cannot
# reach outside its own directory. scripts/check-web-image-hardening.sh fails if
# the copies differ; admin/src/renderCsp.test.ts tests it.
set -eu

fail() {
  printf '✗ [render-csp] %s\n' "$1" >&2
  exit 1
}

[ "$#" -ge 3 ] || fail 'usage: render-csp.sh <nginx.conf> <web root> <VARIABLE>...'
conf="$1"
root="$2"
shift 2

for name in "$@"; do
  eval "origin=\${$name:-}"
  [ -n "$origin" ] || fail "$name is not set — pass --build-arg $name=https://<host>[:port]"

  # The character check comes first because it is what rejects whitespace,
  # newlines and `;`: grep works line by line, so the pattern alone would accept
  # a valid first line with anything after it.
  case "$origin" in
    *[!a-z0-9.:/-]*) fail "$name is not a plain lower-case https origin: $origin" ;;
  esac
  printf '%s\n' "$origin" | grep -Eqx 'https://[a-z0-9][a-z0-9.-]*[a-z0-9](:[0-9]+)?' ||
    fail "$name must be https://<host>[:port] with no path: $origin"

  # Followed by anything that would continue a host or port is a different origin.
  pattern="$(printf '%s' "$origin" | sed 's/\./\\./g')([^A-Za-z0-9.:-]|\$)"
  find "$root" -name '*.js' -exec grep -lE "$pattern" {} + | grep -q . ||
    fail "$name=$origin is not an origin this bundle calls — it was built for another environment"

  grep -q "__${name}__" "$conf" || fail "$conf has no __${name}__ placeholder"
  sed -i "s|__${name}__|$origin|g" "$conf"
done

if left="$(grep -oE '__CSP_[A-Z_]+__' "$conf")"; then
  fail "$conf still has unfilled placeholders: $left"
fi
