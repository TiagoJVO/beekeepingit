#!/usr/bin/env bash
# Applies our Authentik blueprint once more if a deadlock stopped it (#956). Authentik's own
# first-run file takes two rows in the other order from its login and brand files, so on a new
# cluster one of them can be chosen as the deadlock victim.
#
# Usage: scw-blueprint-retry.sh <namespace>. Run at the end of scaleway-up.sh. It never fails:
# if the file is not applied within the limit it prints a warning with the command to run.
# Tested by scripts/test-scaleway-blueprint-retry.sh.
set -uo pipefail

namespace="${1:?usage: scw-blueprint-retry.sh <namespace>}"
limit="${BK_BLUEPRINT_WAIT_SECONDS:-900}"
poll="${BK_BLUEPRINT_POLL_SECONDS:-15}"

# Prints BKI_BLUEPRINT=<status>, plus " deadlock" when the last apply hit one.
status_code='
from authentik.blueprints.models import BlueprintInstance
from authentik.tasks.models import Task, TaskLog
i = BlueprintInstance.objects.filter(path__endswith="/beekeepingit.yaml").first()
t = i and Task.objects.filter(actor_name__endswith=".apply_blueprint", rel_obj_id=str(i.pk)).order_by("-mtime").first()
dead = t and TaskLog.objects.filter(task=t, event__icontains="deadlock detected").exists()
print("BKI_BLUEPRINT=" + (str(i.status) if i else "missing") + (" deadlock" if dead else ""))
'
# The status is reset first, so the next question is about this run.
# One line, so that the warning can print it as a command.
apply_code='from authentik.blueprints.models import BlueprintInstance as B; from authentik.blueprints.v1.tasks import apply_blueprint as a; i = B.objects.get(path__endswith="/beekeepingit.yaml"); B.objects.filter(pk=i.pk).update(status="unknown"); a.send_with_options(args=(i.pk,), rel_obj=i)'

worker() {
  kubectl -n "$namespace" exec deploy/authentik-worker -- ak shell -c "$1" 2>/dev/null
}

warn() {
  echo "::warning::$1 Apply it again with: kubectl -n $namespace exec deploy/authentik-worker -- ak shell -c '$apply_code'"
  exit 0
}

echo "checking that Authentik applied our blueprint (up to ${limit}s)"
retried=0
deadline=$((SECONDS + limit))
while :; do
  status="$(worker "$status_code" | sed -n 's/^BKI_BLUEPRINT=//p')"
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
