#!/usr/bin/env bash
# Applies our Authentik blueprint once more if a deadlock stopped it (#956). Authentik's own
# first-run file takes two rows in the other order from its login and brand files, so on a new
# cluster one of them can be chosen as the deadlock victim.
#
# Usage: scw-blueprint-retry.sh <namespace> [--apply]. Run at the end of scaleway-up.sh. It never
# fails: if the file is not applied within the limit it prints a warning with the command to run.
# With --apply (new Google credentials, #983) it waits until Authentik knows the file, applies it,
# and exits 1 instead.
# Tested by scripts/test-scaleway-blueprint-retry.sh.
set -uo pipefail

namespace="${1:?usage: scw-blueprint-retry.sh <namespace> [--apply]}"
strict="${2:-}"
# A new cluster took 22 minutes to get here on 2026-12-27 (#1003).
limit="${BK_BLUEPRINT_WAIT_SECONDS:-1800}"
poll="${BK_BLUEPRINT_POLL_SECONDS:-15}"

# Prints BKI_BLUEPRINT=<status>, plus " deadlock" when the last apply hit one; "busy" while an
# apply of our file is still queued or running.
status_code='
from authentik.blueprints.models import BlueprintInstance
from authentik.tasks.models import Task, TaskLog
i = BlueprintInstance.objects.filter(path__endswith="/beekeepingit.yaml").first()
tasks = Task.objects.filter(actor_name__endswith=".apply_blueprint", rel_obj_id=str(i.pk) if i else "")
last = tasks.order_by("-mtime").first()
status = str(i.status) if i else "missing"
if tasks.exclude(state__in=["done", "rejected"]).exists():
    status = "busy"
elif last and TaskLog.objects.filter(task=last, event__icontains="deadlock detected").exists():
    status += " deadlock"
print("BKI_BLUEPRINT=" + status)
'
# The status is reset first, so the next question is about this run.
# One line, so that the warning can print it as a command.
apply_code='from authentik.blueprints.models import BlueprintInstance as B; from authentik.blueprints.v1.tasks import apply_blueprint as a; i = B.objects.get(path__endswith="/beekeepingit.yaml"); B.objects.filter(pk=i.pk).update(status="unknown"); a.send_with_options(args=(i.pk,), rel_obj=i)'

worker() {
  timeout 120 kubectl -n "$namespace" exec deploy/authentik-worker -- ak shell -c "$1" 2>/dev/null
}

warn() {
  local level=warning code=0
  if [ "$strict" = --apply ]; then level=error code=1; fi
  echo "::$level::$1 Apply it again with: kubectl -n $namespace exec deploy/authentik-worker -- ak shell -c '$apply_code'"
  exit "$code"
}

current_status() {
  worker "$status_code" | sed -n 's/^BKI_BLUEPRINT=//p'
}

retried=0
deadline=$((SECONDS + limit))
if [ "$strict" = --apply ]; then
  # On a first bring-up Authentik may not have found the file yet, and there is nothing to apply.
  while status="$(current_status)"; [ -z "$status" ] || [ "$status" = missing ]; do
    [ "$SECONDS" -lt "$deadline" ] || warn "Authentik did not find our blueprint within ${limit}s."
    sleep "$poll"
  done
  echo "applying our blueprint"
  worker "$apply_code" >/dev/null || warn "The apply of our Authentik blueprint did not start."
fi

echo "checking that Authentik applied our blueprint (up to ${limit}s)"
while :; do
  status="$(current_status)"
  case "$status" in
    successful*)
      echo "our blueprint is applied"
      exit 0
      ;;
    "error deadlock")
      [ "$retried" = 0 ] || warn "Our Authentik blueprint hit a deadlock again."
      echo "a deadlock stopped our blueprint; applying it once more"
      worker "$apply_code" >/dev/null || warn "The re-apply of our Authentik blueprint did not start."
      retried=1
      ;;
    error*) warn "Our Authentik blueprint is in error, and not because of a deadlock: see the worker log." ;;
  esac
  [ "$SECONDS" -lt "$deadline" ] || warn "Our Authentik blueprint was not applied within ${limit}s."
  sleep "$poll"
done
