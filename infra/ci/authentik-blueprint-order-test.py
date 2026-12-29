# Applies our authentik blueprint in the orders a fresh cluster can produce (NFR-SEC-1, NFR-TST-1).
#
# Authentik applies its own files and ours as independent tasks, two at a time, in no fixed
# order. Runs in `ak shell` against an empty, migrated database with NO worker, so nothing but
# this script applies anything: see authentik-blueprint-order-test.sh.
import os
import sys
import threading
import time

from django.apps import apps
from django.contrib.auth.models import AnonymousUser
from django.core.cache import cache
from django.db import connection
from django.db.models.signals import post_save

from authentik.blueprints.models import BlueprintInstance
from authentik.blueprints.v1.importer import Importer, transaction_rollback
from authentik.blueprints.v1.tasks import blueprints_find
from authentik.brands.models import Brand
from authentik.core.api.applications import user_app_cache_key
from authentik.core.management.commands.shell import Command as Shell
from authentik.flows.models import Flow, FlowStageBinding
from authentik.flows.planner import cache_key
from authentik.policies.expression.models import ExpressionPolicy
from authentik.policies.models import PolicyBinding
from authentik.policies.types import PolicyRequest
from authentik.providers.oauth2.models import OAuth2Provider
from authentik.stages.authenticator_validate.models import AuthenticatorValidateStage
from authentik.stages.user_login.models import UserLoginStage

OURS = "mounted/ours/beekeepingit.yaml"
BRAND = "default/default-brand.yaml"
CHANGE_FILE = "default/flow-password-change.yaml"
OOBE = "default/flow-oobe.yaml"
LOGIN_FILE = "default/flow-default-authentication-flow.yaml"
CHANGE = "default-password-change"
LOGIN = "default-authentication-flow"
BRAND_FLOWS = [LOGIN, "default-invalidation-flow", "default-user-settings-flow"]
# Password and enrollment sign-ins, and a returning Google user.
LOGIN_STAGES = ("default-authentication-login", "beekeepingit-source-authentication-login")
# Two-step verification (#896, #964).
GOOGLE = "beekeepingit-source-authentication"
APP, PASSKEY, CODES = (f"default-authenticator-{x}-setup" for x in ("totp", "webauthn", "static"))
SETUP_FILES = [f"default/flow-{flow}.yaml" for flow in (APP, PASSKEY, CODES)]
# (flow, order) -> the set-up stage there, each decided by the one set-up policy.
SET_UPS = {
    (LOGIN, 32): APP,
    (LOGIN, 34): CODES,
    (GOOGLE, -30): APP,
    (GOOGLE, -20): CODES,
    (APP, 0): APP,
    (APP, 10): CODES,
    (PASSKEY, 0): PASSKEY,
    (PASSKEY, 10): CODES,
    (CODES, -5): APP,
    (CODES, 0): CODES,
}

SCENARIO = os.environ.get("SCENARIO", "main")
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
    if [flow and flow.slug for flow in flows] != BRAND_FLOWS:
        return f"the brand's flows are {flows}"
    recovery = brands[0].flow_recovery
    if not recovery or recovery.slug != "beekeepingit-recovery":
        return f"the brand's recovery flow is {recovery}"
    if FlowStageBinding.objects.filter(target=recovery).count() != 4:
        return "the recovery flow does not have its 4 stages"
    current = FlowStageBinding.objects.filter(
        target__slug=CHANGE, stage__name="beekeepingit-current-password"
    )
    if [b.order for b in current] != [-10]:
        return f"the current-password binding is {[b.order for b in current]}"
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
    return two_step_wiring()


def two_step_wiring():
    for (flow, order), stage in SET_UPS.items():
        bindings = FlowStageBinding.objects.filter(target__slug=flow, order=order)
        if [b.stage.name for b in bindings] != [stage]:
            return f"{flow} at {order} is {[b.stage.name for b in bindings]}"
        flags = (bindings[0].evaluate_on_plan, bindings[0].re_evaluate_policies)
        if flags != (False, True):
            return f"{flow} at {order}: evaluate_on_plan, re_evaluate_policies are {flags}"
        if not PolicyBinding.objects.filter(
            target=bindings[0], policy__name="beekeepingit-two-step-setup", enabled=True
        ).exists():
            return f"{flow} at {order} has no set-up policy"
    google = list(
        FlowStageBinding.objects.filter(target__slug=GOOGLE).order_by("order")
    )
    if [b.order for b in google] != [-40, -30, -20, 0]:
        return f"the Google flow's stages are at {[b.order for b in google]}"
    deciding = sorted(
        b.policy.name for b in PolicyBinding.objects.filter(target=google[-1]).select_related("policy")
    )
    if deciding != ["beekeepingit-internal-user-type", "beekeepingit-login-own-account"]:
        return f"the Google login stage has {deciding}"
    if not PolicyBinding.objects.filter(
        target__in=FlowStageBinding.objects.filter(
            target__slug="beekeepingit-source-enrollment", order=100
        ),
        policy__name="beekeepingit-login-own-account",
        enabled=True,
    ).exists():
        return "the Google sign-up login stage has no check"
    validate = AuthenticatorValidateStage.objects
    for name in ("default-authentication-mfa-validation", "beekeepingit-two-step-validate"):
        stage = validate.filter(name=name).first()
        if stage and stage.last_auth_threshold != "seconds=0":
            return f"{name} does not ask every time"
        if not stage or (stage.static_otp_throttling_factor, stage.not_configured_action) != (0, "skip"):
            return f"{name} is not as it must be"
    return None


def ours_then(label, paths):
    check(f"{label}: ours applies", apply(OURS) or wiring())
    for path in paths:
        problem = apply(path)
        if problem:
            check(f"{label}: {path} applies afterwards", problem)
    check(f"{label}: still complete after authentik's own files", wiring())


def broken_brand():
    """The row staging has (#957): not the default, and two flows empty."""
    Brand.objects.update_or_create(
        domain="authentik-default",
        defaults={"default": False, "flow_invalidation": None, "flow_user_settings": None},
    )


def another_default_brand():
    """An operator's own default brand stays the default, unchanged."""
    other = Brand.objects.create(domain="other.example", default=True, branding_title="Other")
    check("another default brand: ours applies", apply(OURS))
    other.refresh_from_db()
    check(
        "another default brand: it stays the default, unchanged",
        None if (other.default, other.branding_title) == (True, "Other") else "it changed",
    )
    ours = Brand.objects.get(domain="authentik-default")
    check("another default brand: ours is not the default", "it is" if ours.default else None)


def login_title():
    """Authentik's login file rewrites the title; a policy on the sign-in page sets it back (#955)."""
    check("login title: ours applies", apply(OURS))
    check("login title: authentik's login file applies", apply(LOGIN_FILE))
    policy = ExpressionPolicy.objects.filter(name="beekeepingit-login-title").first()
    if policy is None:
        check("login title: the policy exists", "it does not")
        return
    bound = PolicyBinding.objects.filter(
        policy=policy,
        enabled=True,
        target_id__in=FlowStageBinding.objects.filter(
            stage__name="beekeepingit-idp-hint-redirect"
        ).values("policybindingmodel_ptr_id"),
    ).exists()
    check("login title: the policy runs on the sign-in page", None if bound else "it is not bound")
    result = policy.passes(PolicyRequest(AnonymousUser()))
    check("login title: the policy never decides", "it passed" if result.passing else None)
    title = Flow.objects.get(slug=LOGIN).title
    check("login title: ours again", None if title == "Sign in" else f"it is {title!r}")


def together(first, second):
    """Run two files at once, each in its own thread, and return what went wrong per file."""
    results = {}

    def run(path, after):
        if after:
            after[1].wait(60)
        try:
            results[path] = apply(path)
        finally:
            connection.close()

    threads = [
        threading.Thread(target=run, args=(path, after), name=path, daemon=True)
        for path, after in (first, second)
    ]
    for thread in threads:
        thread.start()
    for thread in threads:
        thread.join(300)
    return results


def someone_waits_for_a_lock():
    for _ in range(600):
        with connection.cursor() as cursor:
            cursor.execute("select count(*) from pg_locks where not granted")
            if cursor.fetchone()[0]:
                return True
        time.sleep(0.1)
    return False


def first_run_deadlock(label, other):
    """The first-run file takes the login stage and then the password-change write stage;
    `other` takes them the other way round (#956). Forced: both hold their first one."""
    other_has_write, oobe_has_login = threading.Event(), threading.Event()

    def on_save(sender, instance, **_):
        who = threading.current_thread().name
        name = getattr(instance, "name", None)
        if who == other and name == "default-password-change-write":
            other_has_write.set()
            oobe_has_login.wait(60)
        if who == OOBE and name == "default-authentication-login":
            oobe_has_login.set()

    post_save.connect(on_save, weak=False)
    results = together((other, None), (OOBE, (other, other_has_write)))
    post_save.disconnect(on_save)
    failures = {path: why for path, why in results.items() if why}
    print("     reported as:", failures)
    check(
        f"{label}: one of the two is a deadlock victim",
        None
        if len(failures) == 1 and "deadlock detected" in next(iter(failures.values()))
        else f"{results}",
    )
    for path in failures:
        check(f"{label}: {path} applies again", apply(path))


def brand_file_first():
    """Authentik's brand file, with ours started while it holds the password-change flow."""
    brand_has_change = threading.Event()
    overlapped = []

    def on_save(sender, instance, **_):
        if (
            threading.current_thread().name == BRAND
            and isinstance(instance, FlowStageBinding)
            and instance.target.slug == CHANGE
            and not brand_has_change.is_set()
        ):
            brand_has_change.set()
            overlapped.append(someone_waits_for_a_lock())

    post_save.connect(on_save, weak=False)
    results = together((BRAND, None), (OURS, (BRAND, brand_has_change)))
    post_save.disconnect(on_save)
    label = "empty database, the brand file before ours"
    check(f"{label}: they really ran together", None if overlapped == [True] else "they did not")
    for path in (OURS, BRAND):
        check(f"{label}: {path} applies", results.get(path, "did not finish"))
    check(f"{label}: the result is complete", wiring())


def cache_rows():
    """Authentik's cache is rows too, and saving a flow or a policy binding deletes some (#956).

    Ours and the login file, as an upgrade applies them: ours waits after saving the login flow
    until the other one blocks. With warm caches one of them is a deadlock victim; with empty
    ones neither is, so the cache rows are what collides.
    """
    for warm in (True, False):
        cache.clear()
        if warm:
            for flow in Flow.objects.all():
                cache.set(f"{cache_key(flow)}probe", "x", 600)
            cache.set(user_app_cache_key("probe"), "x", 600)
        saved = threading.Event()

        def on_save(sender, instance, **_):
            if (
                threading.current_thread().name == OURS
                and isinstance(instance, Flow)
                and instance.slug == LOGIN
                and not saved.is_set()
            ):
                saved.set()
                someone_waits_for_a_lock()

        post_save.connect(on_save, weak=False)
        results = together((OURS, None), (LOGIN_FILE, (OURS, saved)))
        post_save.disconnect(on_save)
        failures = {path: why for path, why in results.items() if why}
        print("     reported as:", failures)
        if warm:
            check(
                "warm caches: one of the two is a deadlock victim",
                None
                if len(failures) == 1 and "deadlock detected" in next(iter(failures.values()))
                else f"{results}",
            )
            for path in failures:
                check(f"warm caches: {path} applies again", apply(path))
        else:
            check(
                "empty caches: both apply",
                None if results == {OURS: None, LOGIN_FILE: None} else f"{results}",
            )
    check("cache rows: the result is complete", wiring())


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

def finish():
    if failed:
        sys.exit(f"{len(failed)} blueprint-order check(s) failed")
    print(f"blueprint order ({SCENARIO}): all checks passed")


# Files that commit from two threads need an empty database each: the .sh gives them a copy.
if SCENARIO == "brand-first":
    brand_file_first()
    finish()
    sys.exit()
if SCENARIO == "cache-rows":
    for path in [OURS, *upstream]:
        problem = apply(path)
        if problem:
            check(f"setup: {path}", problem)
    cache_rows()
    finish()
    sys.exit()
if SCENARIO in ("oobe-ours", "oobe-brand"):
    first_run_deadlock(SCENARIO, OURS if SCENARIO == "oobe-ours" else BRAND)
    check(f"{SCENARIO}: ours applies afterwards", apply(OURS) or wiring())
    finish()
    sys.exit()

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

with transaction_rollback():
    for path in SETUP_FILES:
        check(f"setup: {path}", apply(path))
    ours_then("authentik's set-up files before ours", [*SETUP_FILES, LOGIN_FILE])

with transaction_rollback():
    broken_brand()
    check("a half-made brand on an empty database: ours applies", apply(OURS) or wiring())

with transaction_rollback():
    another_default_brand()

race("empty database, ours and the brand file together", stop=False)
for path in upstream:
    problem = apply(path)
    if problem:
        check(f"setup: {path}", problem)
race("everything applied, ours and the brand file together", stop=True)

with transaction_rollback():
    broken_brand()
    check("a half-made brand with everything applied: ours applies", apply(OURS) or wiring())

with transaction_rollback():
    Brand.objects.all().delete()
    another_default_brand()

with transaction_rollback():
    login_title()

finish()
