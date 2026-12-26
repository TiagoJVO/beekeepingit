#!/usr/bin/env bash
# Behaviour of infra/cluster/scw-blueprint-retry.sh (#956), the last step of scaleway-up.sh.
# `kubectl` is a stub: it answers the status question from a list, one line per question, and
# logs when a re-apply is asked for. No cluster.
#
# Run by `task repo:scaleway-blueprint-retry` -> `task repo:lint`.
set -euo pipefail

repo_root="$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)"
script="${repo_root}/infra/cluster/scw-blueprint-retry.sh"
tmp="$(mktemp -d)"
trap 'rm -rf "${tmp}"' EXIT

mkdir -p "${tmp}/bin"
cat >"${tmp}/bin/kubectl" <<'STUB'
#!/usr/bin/env bash
case "$*" in
  *send_with_options*)
    # Before Authentik has found the file, `B.objects.get` raises.
    case "$(head -1 "$FAKE/answers")" in
      missing | down) echo "BlueprintInstance.DoesNotExist" >&2; exit 1 ;;
    esac
    echo apply >>"$FAKE/applies" ;;
  *BKI_BLUEPRINT*)
    answer="$(head -1 "$FAKE/answers")"
    # The last answer repeats.
    [ "$(wc -l <"$FAKE/answers")" -le 1 ] || sed -i 1d "$FAKE/answers"
    [ "$answer" != down ] || { echo "error: deployment not found" >&2; exit 1; }
    echo '{"event": "Loaded config"}'
    # "busy" is what the script's own question answers while a task of ours is still queued.
    case "$answer$*" in busy*state__in*) ;; busy*) answer=successful ;; esac
    echo "BKI_BLUEPRINT=$answer" ;;
  *) echo "unexpected: kubectl $*" >&2; exit 1 ;;
esac
STUB
# `kubectl exec` has no time limit of its own.
cat >"${tmp}/bin/timeout" <<'STUB'
#!/usr/bin/env bash
echo "$1 $2" >>"$FAKE/timed"
shift
exec "$@"
STUB
chmod +x "${tmp}/bin/kubectl" "${tmp}/bin/timeout"

failures=0
cases=0
# run <name> <applies expected> <warning expected: yes|no> <status answers...>
# With STRICT=1 the script gets --apply, and a warning is an error that fails it.
run() {
  local name="$1" want_applies="$2" want_warning="$3" applies warned=no failed=no want_failed=no
  local args=(beekeepingit-test) level=warning
  if [ -n "${STRICT:-}" ]; then args+=(--apply) level=error want_failed="$3"; fi
  shift 3
  cases=$((cases + 1))
  export FAKE="${tmp}/${name}"
  mkdir -p "${FAKE}"
  printf '%s\n' "$@" >"${FAKE}/answers"
  : >"${FAKE}/applies"
  if ! PATH="${tmp}/bin:${PATH}" BK_BLUEPRINT_WAIT_SECONDS="${WAIT:-60}" BK_BLUEPRINT_POLL_SECONDS=0 \
    bash "${script}" "${args[@]}" >"${FAKE}/out" 2>&1; then
    failed=yes
  fi
  if [ "${failed}" != "${want_failed}" ]; then
    printf '✗ [scaleway-blueprint-retry-test] %s: failed=%s (want %s)\n' "${name}" "${failed}" "${want_failed}" >&2
    failures=$((failures + 1))
  fi
  applies="$(wc -l <"${FAKE}/applies" | tr -d ' ')"
  if grep -q "^::${level}::.*ak shell -c" "${FAKE}/out"; then warned=yes; fi
  if [ "${applies}" != "${want_applies}" ] || [ "${warned}" != "${want_warning}" ]; then
    printf '✗ [scaleway-blueprint-retry-test] %s: %s re-applies (want %s), warning %s (want %s)\n' \
      "${name}" "${applies}" "${want_applies}" "${warned}" "${want_warning}" >&2
    sed 's/^/    /' "${FAKE}/out" >&2
    failures=$((failures + 1))
  fi
}

run healthy 0 no successful
run deadlock-then-healed 1 no 'error deadlock' unknown successful
run still-failing 1 yes 'error deadlock' unknown 'error deadlock'
run another-error 0 yes error
# A first start queues our file twice, so a success can still be followed by a failure.
run waits-for-the-other-apply 1 no busy 'error deadlock' unknown successful
WAIT=2 run not-up-yet 0 yes down
run comes-up-later 0 no down missing unknown successful
STRICT=1 run strict-applies 1 no successful
STRICT=1 run strict-first-bring-up 1 no down missing missing successful
STRICT=1 WAIT=2 run strict-never-found 0 yes missing
STRICT=1 run strict-error 1 yes error

if [ "$(sort -u "${tmp}/deadlock-then-healed/timed" 2>/dev/null)" != '120 kubectl' ]; then
  printf '✗ [scaleway-blueprint-retry-test] kubectl is not limited to 120 seconds\n' >&2
  failures=$((failures + 1))
fi

# The command in the warning must be something `ak shell -c` can run.
command="$(sed -n "s/^::warning::.*ak shell -c '\(.*\)'$/\1/p" "${tmp}/another-error/out")"
if [ -z "${command}" ] || ! python3 -c 'import sys; compile(sys.argv[1], "warning", "exec")' "${command}"; then
  printf '✗ [scaleway-blueprint-retry-test] the command in the warning is not valid Python\n' >&2
  failures=$((failures + 1))
fi

if ! grep -q 'scw-blueprint-retry.sh' "${repo_root}/infra/cluster/scaleway-up.sh"; then
  printf '✗ [scaleway-blueprint-retry-test] scaleway-up.sh no longer runs the retry\n' >&2
  failures=$((failures + 1))
fi

[ "${failures}" -eq 0 ] || exit 1
printf '✓ [scaleway-blueprint-retry-test] %s cases behave\n' "${cases}"
