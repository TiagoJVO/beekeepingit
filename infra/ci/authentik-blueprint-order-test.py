# Applies our authentik blueprint in the orders a fresh cluster can produce (NFR-SEC-1, NFR-TST-1).
#
# Authentik applies its own files and ours as independent tasks, two at a time, in no fixed
# order. Runs in `ak shell` against an empty, migrated database with NO worker, so nothing but
# this script applies anything: see authentik-blueprint-order-test.sh.
import sys
import threading

from django.apps import apps
from django.db import connection
from django.db.models.signals import post_save

from authentik.blueprints.models import BlueprintInstance
from authentik.blueprints.v1.importer import Importer, transaction_rollback
from authentik.blueprints.v1.tasks import blueprints_find
from authentik.flows.models import Flow, FlowStageBinding
from authentik.policies.models import PolicyBinding
from authentik.providers.oauth2.models import OAuth2Provider

OURS = "mounted/ours/beekeepingit.yaml"
BRAND = "default/default-brand.yaml"
CHANGE_FILE = "default/flow-password-change.yaml"
CHANGE = "default-password-change"
LOGIN = "default-authentication-flow"

failed = []


def check(label, problem):
    print(("ok   " if not problem else "FAIL ") + label + (f" -- {problem}" if problem else ""))
    if problem:
        failed.append(label)


def apply(path):
    """Apply one file the way authentik's task does. Returns what went wrong, or None."""
    try:
        importer = Importer.from_string(BlueprintInstance(path=path).retrieve())
        valid, logs = importer.validate()
        if not valid:
            why = "; ".join(x.event for x in logs if x.log_level in ("warning", "error"))
            return why or "invalid, no reason logged"
        return None if importer.apply() else "importer.apply() returned False"
    except Exception as exc:  # noqa: BLE001 - reported as the result
        return f"{type(exc).__name__}: {exc}"


def announce(path):
    """What discovery does before it queues a file: give it a row."""
    file = files[path]
    name = file.meta.name if file.meta else path
    BlueprintInstance.objects.get_or_create(path=path, defaults={"name": name})


def wiring():
    """What is wrong with the applied result, or None."""
    providers = OAuth2Provider.objects.filter(name__startswith="beekeepingit-")
    if providers.count() != 2:
        return f"{providers.count()} providers"
    for provider in providers:
        if not (provider.signing_key and provider.authorization_flow and provider.invalidation_flow):
            return f"{provider.name} has an empty reference"
    prompts = FlowStageBinding.objects.filter(target__slug=CHANGE, order=0)
    names = sorted(p.stage.name for p in prompts)
    if names != ["beekeepingit-password-change-prompt", "default-password-change-prompt"]:
        return f"password-change prompts are {names}"
    stock = next(p for p in prompts if p.stage.name.startswith("default-"))
    if not PolicyBinding.objects.filter(
        target=stock, policy__name="beekeepingit-never-run", enabled=True
    ).exists():
        return "authentik's own password prompt is not skipped"
    return None


def ours_then_upstream(label):
    check(f"{label}: ours applies", apply(OURS) or wiring())
    for path in upstream:
        problem = apply(path)
        if problem:
            check(f"{label}: {path} applies afterwards", problem)
    check(f"{label}: upstream's files afterwards change nothing", wiring())


def race():
    """Authentik's brand file and ours at the same time, stopped where each holds what the other
    may want: ours the login flow, the brand file the password-change flow."""
    ours_has_login, brand_has_change = threading.Event(), threading.Event()
    results = {}

    def on_save(sender, instance, **_):
        who = threading.current_thread().name
        if who == OURS and isinstance(instance, Flow) and instance.slug == LOGIN:
            ours_has_login.set()
            brand_has_change.wait(30)
        if who == BRAND and isinstance(instance, FlowStageBinding) and instance.target.slug == CHANGE:
            brand_has_change.set()

    def run(path, after=None):
        if after:
            after.wait(60)
        try:
            results[path] = apply(path)
        finally:
            connection.close()

    post_save.connect(on_save, weak=False)
    threads = [
        threading.Thread(target=run, args=(OURS,), name=OURS),
        threading.Thread(target=run, args=(BRAND, ours_has_login), name=BRAND),
    ]
    for thread in threads:
        thread.start()
    for thread in threads:
        thread.join(300)
    post_save.disconnect(on_save)
    check("race: both held their flow at the same time",
          None if ours_has_login.is_set() and brand_has_change.is_set() else "the test did not race")
    for path in (OURS, BRAND):
        check(f"race: {path} applies", results.get(path, "did not finish"))
    check("race: the result is complete", wiring())


apps.get_app_config("authentik_crypto").self_signed()  # what every authentik process does at boot
files = {file.path: file for file in blueprints_find()}
upstream = sorted(
    path for path in files if path.startswith(("default/", "system/", "migrations/"))
)
assert OURS in files and {BRAND, CHANGE_FILE} <= set(upstream), sorted(files)

# A dependency that cannot be met must be an error, never a half-applied file (#599).
with transaction_rollback():
    problem = apply(OURS)
    print("     reported as:", problem)
    check("authentik's files unknown: ours fails", None if problem else "it applied")
    check("authentik's files unknown: ours leaves nothing behind",
          "a provider exists" if OAuth2Provider.objects.exists() else None)

for path in files:
    announce(path)

with transaction_rollback():
    ours_then_upstream("ours before every upstream file")

with transaction_rollback():
    BlueprintInstance.objects.filter(path=CHANGE_FILE).delete()
    for path in upstream:
        if path != CHANGE_FILE:
            problem = apply(path)
            if problem:
                check(f"setup: {path}", problem)
    check("setup: the password-change flow does not exist yet",
          "it exists" if Flow.objects.filter(slug=CHANGE).exists() else None)
    announce(CHANGE_FILE)
    ours_then_upstream("ours before the password-change file")

for path in upstream:
    problem = apply(path)
    if problem:
        check(f"setup: {path}", problem)
race()

if failed:
    sys.exit(f"{len(failed)} blueprint-order check(s) failed")
print("blueprint order: all checks passed")
