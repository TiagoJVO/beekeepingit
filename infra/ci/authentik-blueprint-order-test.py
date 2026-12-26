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
from authentik.brands.models import Brand
from authentik.core.management.commands.shell import Command as Shell
from authentik.flows.models import Flow, FlowStageBinding
from authentik.policies.models import PolicyBinding
from authentik.providers.oauth2.models import OAuth2Provider
from authentik.stages.user_login.models import UserLoginStage

OURS = "mounted/ours/beekeepingit.yaml"
BRAND = "default/default-brand.yaml"
CHANGE_FILE = "default/flow-password-change.yaml"
LOGIN_FILE = "default/flow-default-authentication-flow.yaml"
CHANGE = "default-password-change"
LOGIN = "default-authentication-flow"
# Password and enrollment sign-ins, and a returning Google user.
LOGIN_STAGES = ("default-authentication-login", "beekeepingit-source-authentication-login")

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


def wiring():
    """What is wrong with the applied result, or None."""
    providers = OAuth2Provider.objects.filter(name__startswith="beekeepingit-")
    if providers.count() != 2:
        return f"{providers.count()} providers"
    for provider in providers:
        if not (provider.signing_key and provider.authorization_flow and provider.invalidation_flow):
            return f"{provider.name} has an empty reference"
    brands = Brand.objects.filter(default=True)
    if [b.branding_title for b in brands] != ["BeekeepingIT"]:
        return f"default brands are {[b.branding_title for b in brands]}"
    flows = (brands[0].flow_authentication, brands[0].flow_invalidation, brands[0].flow_user_settings)
    if not all(flows) or flows[0].slug != LOGIN:
        return f"the brand's flows are {flows}"
    prompts = FlowStageBinding.objects.filter(target__slug=CHANGE, order=0)
    names = sorted(p.stage.name for p in prompts)
    if names != ["beekeepingit-password-change-prompt", "default-password-change-prompt"]:
        return f"password-change prompts are {names}"
    stock = next(p for p in prompts if p.stage.name.startswith("default-"))
    if not PolicyBinding.objects.filter(
        target=stock, policy__name="beekeepingit-never-run", enabled=True
    ).exists():
        return "authentik's own password prompt is not skipped"
    for name in LOGIN_STAGES:
        durations = [s.session_duration for s in UserLoginStage.objects.filter(name=name)]
        if durations != ["hours=8"]:
            return f"{name} has session_duration {durations}"
    return None


def ours_then(label, paths):
    check(f"{label}: ours applies", apply(OURS) or wiring())
    for path in paths:
        problem = apply(path)
        if problem:
            check(f"{label}: {path} applies afterwards", problem)
    check(f"{label}: still complete after authentik's own files", wiring())


def race(label, stop):
    """Authentik's brand file, started once ours holds the login flow. With `stop`, ours also waits
    there until the brand file holds the password-change flow, which it takes first."""
    ours_has_login, brand_has_change = threading.Event(), threading.Event()
    overlapped = []
    results = {}

    def on_save(sender, instance, **_):
        who = threading.current_thread().name
        if who == OURS and isinstance(instance, Flow) and instance.slug == LOGIN:
            first = not ours_has_login.is_set()
            ours_has_login.set()
            if first:
                overlapped.append(brand_has_change.wait(60) if stop else True)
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
        threading.Thread(target=run, args=(OURS,), name=OURS, daemon=True),
        threading.Thread(target=run, args=(BRAND, ours_has_login), name=BRAND, daemon=True),
    ]
    for thread in threads:
        thread.start()
    for thread in threads:
        thread.join(300)
    post_save.disconnect(on_save)
    check(f"{label}: they really ran together", None if overlapped == [True] else "they did not")
    for path in (OURS, BRAND):
        check(f"{label}: {path} applies", results.get(path, "did not finish"))
    check(f"{label}: the result is complete", wiring())


apps.get_app_config("authentik_crypto").self_signed()  # what every authentik process does at boot
files = {file.path: file for file in blueprints_find()}
upstream = sorted(
    path for path in files if path.startswith(("default/", "system/", "migrations/"))
)
assert OURS in files and {BRAND, CHANGE_FILE} <= set(upstream), sorted(files)

post_save.disconnect(Shell.post_save_handler)  # `ak shell` logs an event per save: slow, not needed

# A dependency that cannot be met must be an error, never a half-applied file (#599).
with transaction_rollback():
    BlueprintInstance.objects.filter(path__in=upstream).delete()
    problem = apply(OURS)
    print("     reported as:", problem)
    check("authentik's files are unknown: ours fails", None if problem else "it applied")

with transaction_rollback():
    ours_then("ours before all of authentik's files", upstream)

with transaction_rollback():
    row = BlueprintInstance.objects.get(path=CHANGE_FILE)
    BlueprintInstance.objects.filter(pk=row.pk).delete()
    check("setup: the login file applies", apply(LOGIN_FILE))
    check("setup: the password-change flow does not exist yet",
          "it exists" if Flow.objects.filter(slug=CHANGE).exists() else None)
    row.save(force_insert=True)
    ours_then("ours before the password-change file", [CHANGE_FILE, LOGIN_FILE, BRAND])

race("empty database, ours and the brand file together", stop=False)
for path in upstream:
    problem = apply(path)
    if problem:
        check(f"setup: {path}", problem)
race("everything applied, ours and the brand file together", stop=True)

if failed:
    sys.exit(f"{len(failed)} blueprint-order check(s) failed")
print("blueprint order: all checks passed")
