#!/usr/bin/env python3
"""Guard + behavior test for the auth abuse controls (#416, NFR-SEC-1).

Offline and stdlib-only:

1. POSTURE. The two policies in the authentik blueprint only do anything while they are bound
   to the right stage bindings with the right flags, and every way of losing that is silent:
   the login still works, nothing is throttled. Worse, the throttle always answers False, so
   on a binding with no other policy it would SKIP the email stage instead of guarding it:
   the enrollment email binding needs its always-true companion.
2. BEHAVIOR. The policy expressions are lifted out of the blueprint and executed against
   in-memory stand-ins for authentik's event log and flow tokens, so thresholds, windows and
   exemptions are tested as written. The stand-ins cannot prove that authentik calls the
   policies the way we think: infra/ci/authentik-abuse-probe.py proves that live in CI.
3. CLIENT ADDRESSES. The per-IP gateway limits put everyone in one bucket unless the Scaleway
   bring-up asks for PROXY protocol, so the Traefik install runs here with `helm` stubbed (#882).

Run by `task repo:auth-abuse-posture` -> `task repo:lint`.
"""

import re
import subprocess
import sys
import types
import unittest
from datetime import datetime, timedelta, timezone
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
BLUEPRINT = ROOT / "infra/helm/beekeepingit/charts/authentik/files/beekeepingit.blueprint.yaml"
LOCKOUT = "policy-login-lockout"
THROTTLE = "policy-email-send-throttle"
ALWAYS = "policy-always-run"
USER_TYPE = "policy-internal-user-type"
OWN_ACCOUNT = "policy-login-own-account"
NEVER = "policy-never-run"
PASSWORD_RULE = "policy-enrollment-password"
CONFIG_SECRET = ROOT / "infra/helm/beekeepingit/charts/authentik/templates/config-secret.yaml"
THREADS = '  AUTHENTIK_WORKER__THREADS: "1"'
NOW = datetime(2026, 1, 1, 12, 0, tzinfo=timezone.utc)


# --- blueprint reading (no YAML parser: the file carries Helm and !Tags) -----


def entries(text):
    """Every blueprint entry as comment-free text, in file order."""
    live = "\n".join(line for line in text.splitlines() if not line.lstrip().startswith("#"))
    return re.split(r"^  - (?=model:)", live, flags=re.M)[1:]


def field(entry, key):
    found = re.search(rf"^\s+{key}: (.+)$", entry, flags=re.M)
    return found.group(1).strip() if found else None


def expression(text, policy_id):
    for entry in entries(text):
        if field(entry, "id") == policy_id:
            body = re.search(r"^      expression: \|\n((?:        .*\n?|\s*\n)+)", entry, flags=re.M)
            return re.sub(r"^        ", "", body.group(1), flags=re.M)
    raise AssertionError(f"no `{policy_id}` entry in the blueprint")


def problems(text):
    """Everything wrong with the abuse-control wiring in this blueprint text."""
    found = []
    all_entries = entries(text)
    by_id = {field(e, "id"): e for e in all_entries if field(e, "id")}
    bound = {}
    for entry in all_entries:
        if entry.startswith("model: authentik_policies.policybinding"):
            policy = (field(entry, "policy") or "").removeprefix("!KeyOf ")
            target = (field(entry, "target") or "").removeprefix("!KeyOf ")
            bound[(policy, target)] = entry

    def live(entry):
        return "state: absent" not in entry and "enabled: false" not in entry

    def require(policy, target, stage_time=True):
        entry = bound.get((policy, target))
        if entry is None or not live(entry):
            found.append(f"{policy} is not bound to {target}")
            return
        host = by_id.get(target, "")
        if stage_time and field(host, "re_evaluate_policies") != "true":
            found.append(f"{target} must set re_evaluate_policies: true")
        if field(host, "evaluate_on_plan") != "false":
            found.append(f"{target} must set evaluate_on_plan: false")

    for policy in (LOCKOUT, THROTTLE):
        if policy not in by_id or not live(by_id[policy]):
            found.append(f"{policy} is missing")
    require(LOCKOUT, "binding-auth-password")
    require(LOCKOUT, "binding-auth-mfa")
    require(THROTTLE, "binding-enrollment-user-write")

    # Every binding that can send mail carries the throttle — including any added later, such
    # as a password-reset flow.
    email_stages = {
        i for i, e in by_id.items() if e.startswith("model: authentik_stages_email.emailstage")
    }
    for ident, entry in by_id.items():
        if not entry.startswith("model: authentik_flows.flowstagebinding"):
            continue
        if (field(entry, "stage") or "").removeprefix("!KeyOf ") not in email_stages:
            continue
        require(THROTTLE, ident)
        if not [p for (p, t), e in bound.items() if t == ident and p != THROTTLE and live(e)]:
            found.append(f"{ident}: with no other policy, the throttle SKIPS the email stage")
    # Registration must ALWAYS verify, so its companion policy may not depend on anything.
    require(ALWAYS, "binding-enrollment-email")
    if ALWAYS in by_id and expression(text, ALWAYS).strip() != "return True":
        found.append(f"{ALWAYS} must be exactly `return True`")
    # The user-type policy (#895) never votes either, so on the login stage of a returning Google
    # user it needs the same companion, or that person ends up without a session.
    require(USER_TYPE, "binding-auth-email-verification-write")
    require(USER_TYPE, "binding-source-authentication-login")
    require(ALWAYS, "binding-source-authentication-login")
    # Changing a password (#941): authentik's own prompt, with its weaker rule, never shows; ours
    # takes its place, with the registration rule.
    if (NEVER, "binding-password-change-stock-prompt") not in bound or not live(
        bound[NEVER, "binding-password-change-stock-prompt"]
    ):
        found.append(f"{NEVER} is not bound to authentik's own password-change prompt")
    # Either one the wrong way round brings authentik's prompt back, or drops ours.
    if (ALWAYS, "binding-password-change-stock-prompt") in bound:
        found.append(f"{ALWAYS} must not be bound to authentik's own password-change prompt")
    if (NEVER, "binding-password-change-prompt") in bound:
        found.append(f"{NEVER} must not be bound to our password-change prompt")
    # Writing to that row deadlocks with authentik's own files (#953).
    stock = by_id.get("binding-password-change-stock-prompt", "")
    if field(stock, "state") != "created" or "attrs:" in stock:
        found.append("authentik's own password-change binding must be `state: created`, no attrs")
    if NEVER not in by_id or expression(text, NEVER).strip() != "return False":
        found.append(f"{NEVER} must be exactly `return False`")
    ours = by_id.get("binding-password-change-prompt", "")
    if field(ours, "stage") != "!KeyOf stage-password-change-prompt" or not live(ours):
        found.append("our password-change prompt is not bound to the password-change flow")
    if f"- !KeyOf {PASSWORD_RULE}" not in by_id.get("stage-password-change-prompt", ""):
        found.append(f"the password-change prompt does not apply {PASSWORD_RULE}")
    rule = by_id.get(PASSWORD_RULE, "")
    if field(rule, "check_static_rules") != "true" or field(rule, "password_field") != "password":
        found.append(f"{PASSWORD_RULE} must check the length of the `password` field")
    if int(field(rule, "length_min") or 0) < 12:
        found.append(f"{PASSWORD_RULE} must require at least 12 characters")
    # The account page (#816): authentik's prompt is skipped, and ours keeps authentik's own
    # policy, which is what refuses an email change.
    skipped = bound.get((NEVER, "binding-user-settings-stock-prompt"))
    if skipped is None or not live(skipped):
        found.append(f"{NEVER} is not bound to authentik's own account prompt")
    if field(by_id.get("binding-user-settings-stock-prompt", ""), "state") != "created":
        found.append("authentik's own account-prompt binding must be `state: created`")
    settings = by_id.get("stage-user-settings-prompt", "")
    if not re.search(
        r"validation_policies:.*\[name, default-user-settings-authorization\]", settings, re.S
    ):
        found.append("our account prompt does not apply default-user-settings-authorization")
    ours = by_id.get("binding-user-settings-prompt", "")
    if field(ours, "stage") != "!KeyOf stage-user-settings-prompt" or not live(ours):
        found.append("our account prompt is not bound to the user-settings flow")
    # The login stage after an emailed link: the only policy there, and it fails closed.
    for target in ("binding-auth-login", "binding-enrollment-user-login"):
        require(OWN_ACCOUNT, target)
        others = [p for (p, t), e in bound.items() if t == target and p != OWN_ACCOUNT and live(e)]
        if others:
            found.append(f"only {OWN_ACCOUNT} may be bound to {target}, not {others}")
        for flag in ("negate", "failure_result"):
            if field(bound.get((OWN_ACCOUNT, target), ""), flag) == "true":
                found.append(f"{OWN_ACCOUNT} -> {target} must not set {flag}: true")
    # And none of these policies may ever decide that a stage runs.
    for (policy, target), entry in bound.items():
        for flag in ("negate", "failure_result"):
            if policy in (LOCKOUT, THROTTLE, ALWAYS, USER_TYPE, NEVER) and field(entry, flag) == "true":
                found.append(f"{policy} -> {target} must not set {flag}: true")
    return found


# --- in-memory authentik ----------------------------------------------------


class Rows(list):
    def filter(self, **lookups):
        def value(row, path):
            for part in path:
                row = row.get(part) if isinstance(row, dict) else getattr(row, part, None)
            return row

        def matches(row):
            for lookup, wanted in lookups.items():
                path = lookup.split("__")
                op = path.pop() if path[-1] in ("gte", "startswith", "iregex", "iexact") else "exact"
                got = value(row, path)
                ok = {
                    "exact": lambda: got == wanted,
                    "iexact": lambda: str(got).lower() == wanted.lower(),
                    "gte": lambda: got >= wanted,
                    "startswith": lambda: str(got).startswith(wanted),
                    "iregex": lambda: re.search(wanted, str(got or ""), re.I) is not None,
                }[op]()
                if not ok:
                    return False
            return True

        return Rows(row for row in self if matches(row))

    def count(self, *args):
        return super().count(*args) if args else len(self)

    def exists(self):
        return bool(self)

    def first(self):
        return self[0] if self else None


class DenyStage:
    def __init__(self, name="", deny_message=""):
        self.name, self.deny_message = name, deny_message


class Obj(types.SimpleNamespace):
    pass


EVENTS, TOKENS, USERS = Rows(), Rows(), Rows()


def install_stubs():
    modules = {
        "django.utils.timezone": {"now": lambda: NOW},
        "authentik.events.models": {"Event": Obj(objects=EVENTS)},
        "authentik.flows.models": {"FlowToken": Obj(objects=TOKENS)},
        "authentik.stages.deny.models": {"DenyStage": DenyStage},
        "authentik.core.sources.stage": {"PLAN_CONTEXT_SOURCES_CONNECTION": "connection"},
        "authentik.core.models": {"User": Obj(objects=USERS)},
    }
    for name, attrs in modules.items():
        parts = name.split(".")
        for depth in range(1, len(parts) + 1):
            sys.modules.setdefault(".".join(parts[:depth]), types.ModuleType(parts[depth - 1]))
        vars(sys.modules[name]).update(attrs)


class PolicyCase(unittest.TestCase):
    policy = ""

    def setUp(self):
        install_stubs()
        EVENTS.clear()
        TOKENS.clear()
        USERS.clear()

    daily_ceiling = 0

    def run_policy(self, context, ip="203.0.113.1", method="GET", lang="en"):
        """Evaluate the policy the way authentik does; return the resulting deny message.

        None means the original stage still runs. The policy's own result must always be
        False: it shares its binding with the policy that decides whether the stage runs.
        """
        stage = object()
        plan = Obj(context=context, bindings=[Obj(stage=stage)])
        http = Obj(method=method, LANGUAGE_CODE=lang)
        code = "def handler(request, http_request, ak_client_ip, ak_logger):\n" + re.sub(
            r"^", "    ", expression(BLUEPRINT.read_text(encoding="utf-8"), self.policy), flags=re.M
        )
        # The one Helm value inside a policy, filled in as the chart would (#417).
        code = code.replace("{{ .Values.email.dailyCeiling | int }}", str(self.daily_ceiling))
        scope = {}
        exec(compile(code, self.policy, "exec"), scope)  # noqa: S102 - our own blueprint
        request = Obj(context={"flow_plan": plan, **context}, http_request=http)
        logger = Obj(warning=lambda *a, **k: None)
        self.assertIs(scope["handler"](request, http, ip, logger), False)
        after = plan.bindings[0].stage
        return None if after is stage else after.deny_message


class LoginLockout(PolicyCase):
    policy = LOCKOUT

    def failures(self, username="ana", ip="203.0.113.1", times=1, minutes_ago=1):
        for _ in range(times):
            EVENTS.append(
                Obj(
                    action="login_failed",
                    created=NOW - timedelta(minutes=minutes_ago),
                    context={"username": username},
                    client_ip=ip,
                )
            )

    def attempt(self, ip="203.0.113.1", username="ana", pk=7, authenticated=False, lang="en"):
        user = Obj(username=username, pk=pk)
        if authenticated:
            user.backend = "x"
        return self.run_policy({"pending_user": user}, ip=ip, lang=lang)

    def test_ten_failures_from_one_source_lock_that_source(self):
        self.failures(times=9)
        self.assertIsNone(self.attempt())
        self.failures()
        self.assertIn("Too many failed", self.attempt())

    def test_lock_is_per_account_not_per_ip(self):
        self.failures(times=10)
        self.assertIsNone(self.attempt(username="rui", pk=8))
        self.assertIsNone(self.attempt(ip="203.0.113.2"))

    def test_lock_expires_by_itself(self):
        self.failures(times=30, minutes_ago=16)
        self.assertIsNone(self.attempt())

    def test_unknown_username_locks_identically(self):
        self.failures(username="nobody", times=10)
        self.assertIsNotNone(self.attempt(username="nobody", pk=None))
        # A real account matches in any case; an unknown one must too, or the lock would
        # reveal which of them exists.
        self.assertIsNotNone(self.attempt(username="NOBODY", pk=None))

    def spread(self, total):
        for i in range(total):
            self.failures(ip=f"198.51.100.{i}")

    def test_distributed_guessing_locks_new_sources_only(self):
        self.spread(29)
        self.assertIsNone(self.attempt())
        self.spread(1)
        self.assertIsNotNone(self.attempt())
        EVENTS.append(
            Obj(action="login", created=NOW, user={"pk": 7}, client_ip="203.0.113.1", context={})
        )
        self.assertIsNone(self.attempt(), "the owner's known address must stay usable")
        self.assertIsNotNone(self.attempt(ip="203.0.113.9"))

    def test_distributed_guessing_does_not_block_an_authenticated_user_at_mfa(self):
        self.spread(30)
        self.assertIsNone(self.attempt(authenticated=True))
        self.failures(times=10)
        self.assertIsNotNone(self.attempt(authenticated=True))

    def test_portuguese(self):
        self.failures(times=10)
        self.assertIn("Demasiadas", self.attempt(lang="pt"))

    def test_no_pending_user(self):
        self.assertIsNone(self.run_policy({}))


class EmailThrottle(PolicyCase):
    policy = THROTTLE

    def token(self, email="ana@example.org", times=1):
        for _ in range(times):
            TOKENS.append(Obj(identifier="ak-email-stage-x", user=Obj(email=email)))

    def sent(self, to, times=1, hours_ago=1):
        for _ in range(times):
            EVENTS.append(
                Obj(
                    action="email_sent",
                    created=NOW - timedelta(hours=hours_ago),
                    # What Postgres' ->> yields for the JSON list authentik stores.
                    context={"to_email": f'["{to}"]'},
                )
            )

    def send(self, email="ana@example.org", method="GET", **context):
        return self.run_policy({"pending_user": Obj(email=email), **context}, method=method)

    def test_sixth_live_link_is_refused(self):
        self.token(times=4)
        self.assertIsNone(self.send())
        self.token()
        self.assertIn("Too many", self.send())

    def test_other_addresses_are_unaffected(self):
        self.token(times=5)
        self.sent("ana@example.org", times=10)
        self.assertIsNone(self.send("rui@example.org"))
        self.assertIsNone(self.send("a@example.org"))
        self.assertIsNone(self.send("joana@example.org"))
        self.assertIsNone(self.send("ana@example.org.uk"))

    def test_case_and_plus_tags_share_one_budget(self):
        for i in range(5):
            self.token(f"Ana+{i}@Example.org")
        self.assertIsNotNone(self.send("ana@example.org"))
        self.assertIsNotNone(self.send("ANA+new@example.org"))

    def test_quoted_addresses_are_refused(self):
        self.assertIsNotNone(self.send('"ana"@example.org'))
        self.assertIsNotNone(self.send('"a\\na"@example.org'))

    def test_daily_cap(self):
        self.sent("ana@example.org", times=5)
        self.sent("Ana Silva <ana+x@example.org>", times=4)
        self.assertIsNone(self.send())
        self.sent("ana@example.org")
        self.assertIsNotNone(self.send())

    def test_daily_cap_expires(self):
        self.sent("ana@example.org", times=20, hours_ago=25)
        self.assertIsNone(self.send())

    def test_opening_the_link_or_waiting_is_never_blocked(self):
        self.token(times=9)
        self.assertIsNone(self.send(is_restored=object()))
        self.assertIsNone(self.send(email_sent=True))

    def test_resend_button_counts(self):
        self.token(times=5)
        self.assertIsNotNone(self.send(email_sent=True, method="POST"))
        self.assertIsNotNone(self.send(is_restored=object(), method="POST"))

    def test_checked_before_the_account_is_created(self):
        self.token(times=5)
        self.assertIsNotNone(self.run_policy({"prompt_data": {"email": "ana@example.org"}}))
        self.assertIsNone(self.run_policy({"prompt_data": {}}))


class EnvironmentCeiling(PolicyCase):
    """One ceiling over all mailboxes per day (#417), off at 0."""

    policy = THROTTLE
    daily_ceiling = 3

    def sent(self, times, hours_ago=1):
        for i in range(times):
            EVENTS.append(
                Obj(
                    action="email_sent",
                    created=NOW - timedelta(hours=hours_ago),
                    context={"to_email": f'["someone{len(EVENTS)}@example.org"]'},
                )
            )

    def send(self, **context):
        return self.run_policy({"pending_user": Obj(email="ana@example.org"), **context})

    def test_mail_to_other_mailboxes_counts(self):
        self.sent(2)
        self.assertIsNone(self.send())
        self.sent(1)
        message = self.send()
        self.assertIn("Too many verification emails", message)
        self.assertNotIn("this address", message)

    def test_the_ceiling_expires(self):
        self.sent(5, hours_ago=25)
        self.assertIsNone(self.send())

    def test_opening_the_link_is_never_blocked(self):
        self.sent(5)
        self.assertIsNone(self.send(is_restored=object()))

    def test_zero_is_off(self):
        self.daily_ceiling = 0
        self.sent(500)
        self.assertIsNone(self.send())


class VerifiedEmailWrite(PolicyCase):
    """The write after an emailed link holds only what the link proved (NFR-SEC-1)."""

    def decide(self, stored_email="ana@example.org", token_user=7, **context):
        stored = Obj(pk=7, is_superuser=False, email=stored_email, attributes={})
        USERS.append(stored)
        older = Obj(pk=7, email="ana@example.org")
        token = Obj(user_id=token_user, plan=Obj(context={"pending_user": older}))
        context = {"pending_user": older, "is_restored": token, **context}
        code = expression(BLUEPRINT.read_text(encoding="utf-8"), "policy-mark-email-verified")
        scope = {}
        exec("def handler(request):\n" + re.sub(r"^", "    ", code, flags=re.M), scope)  # noqa: S102
        plan = Obj(context=context)
        return scope["handler"](Obj(context={"flow_plan": plan})), context, stored

    def test_the_account_is_written_as_it_is_now_with_nothing_else(self):
        extra = {
            "prompt_data": {"email": "other@example.org", "password": "x"},
            "groups": ["g"],
            "user_type": "internal",
            "user_path": "p",
            "connection": object(),
        }
        result, context, stored = self.decide(**extra)
        self.assertIs(result, True)
        self.assertEqual(sorted(context), ["is_restored", "pending_user", "prompt_data"])
        self.assertIs(context["pending_user"], stored)
        self.assertEqual(
            context["prompt_data"],
            {"attributes.email_verified": True, "attributes.known_emails": ["ana@example.org"]},
        )

    def test_only_the_address_the_link_was_sent_to(self):
        self.assertIs(self.decide(stored_email="new@example.org")[0], False)

    def test_only_the_links_own_account(self):
        self.assertIs(self.decide(token_user=8)[0], False)


class NeedsVerification(PolicyCase):
    def test_a_link_of_another_account_reaches_the_stage_that_refuses_it(self):
        code = expression(
            BLUEPRINT.read_text(encoding="utf-8"), "policy-needs-email-verification"
        )
        scope = {}
        exec("def handler(request):\n" + re.sub(r"^", "    ", code, flags=re.M), scope)  # noqa: S102
        verified = Obj(pk=7, is_superuser=False, attributes={"email_verified": True})
        superuser = Obj(pk=8, is_superuser=True, attributes={})
        for user in (verified, superuser):
            for token_user, runs in ((9, True), (user.pk, False), (None, False)):
                with self.subTest(user=user.pk, token_user=token_user):
                    context = {"pending_user": user}
                    if token_user:
                        context["is_restored"] = Obj(user_id=token_user)
                    plan = Obj(context=context)
                    self.assertIs(scope["handler"](Obj(context={"flow_plan": plan})), runs)


class LoginOwnAccount(PolicyCase):
    policy = OWN_ACCOUNT

    def login(self, context, lang="en"):
        code = expression(BLUEPRINT.read_text(encoding="utf-8"), self.policy)
        stage = object()
        plan = Obj(context=context, bindings=[Obj(stage=stage)])
        scope = {}
        head = "def handler(request, http_request):\n"
        exec(head + re.sub(r"^", "    ", code, flags=re.M), scope)  # noqa: S102
        http = Obj(LANGUAGE_CODE=lang)
        self.assertIs(scope["handler"](Obj(context={"flow_plan": plan}), http), True)
        after = plan.bindings[0].stage
        return None if after is stage else after.deny_message

    def test_a_link_signs_in_its_own_account_only(self):
        token = Obj(user_id=7)
        self.assertIsNone(self.login({"pending_user": Obj(pk=7)}), "no link: not its business")
        self.assertIsNone(self.login({"is_restored": token, "pending_user": Obj(pk=7)}))
        for context in ({"is_restored": token, "pending_user": Obj(pk=8)}, {"is_restored": token}):
            self.assertIn("another account", self.login(context))
        self.assertIn("outra conta", self.login({"is_restored": token}, lang="pt"))


class Posture(unittest.TestCase):
    def setUp(self):
        self.text = BLUEPRINT.read_text(encoding="utf-8")

    def test_blueprint_is_wired(self):
        self.assertEqual(problems(self.text), [])

    def drop(self, policy, target):
        out = []
        for part in re.split(r"^(?=  - model:)", self.text, flags=re.M):
            if f"policy: !KeyOf {policy}" in part and f"target: !KeyOf {target}" in part:
                continue
            out.append(part)
        return "".join(out)

    def test_guard_rejects_each_lost_binding(self):
        for policy, target in (
            (LOCKOUT, "binding-auth-password"),
            (LOCKOUT, "binding-auth-mfa"),
            (THROTTLE, "binding-auth-email-verification"),
            (THROTTLE, "binding-enrollment-user-write"),
            (THROTTLE, "binding-enrollment-email"),
        ):
            with self.subTest(target=target):
                self.assertTrue(problems(self.drop(policy, target)))

    def test_guard_rejects_the_verification_bypass(self):
        self.assertTrue(problems(self.drop(ALWAYS, "binding-enrollment-email")))
        self.assertTrue(problems(self.text.replace("        return True\n", "        return False\n")))

    def test_guard_rejects_a_login_stage_open_to_another_account(self):
        for target in ("binding-auth-login", "binding-enrollment-user-login"):
            with self.subTest(target=target):
                self.assertTrue(problems(self.drop(OWN_ACCOUNT, target)))

    def test_guard_rejects_a_google_sign_in_without_a_login_stage(self):
        self.assertTrue(problems(self.drop(ALWAYS, "binding-source-authentication-login")))
        self.assertTrue(problems(self.drop(USER_TYPE, "binding-source-authentication-login")))
        self.assertTrue(problems(self.drop(USER_TYPE, "binding-auth-email-verification-write")))

    def test_guard_rejects_a_weaker_rule_for_changing_a_password(self):
        self.assertTrue(problems(self.drop(NEVER, "binding-password-change-stock-prompt")))
        for old, new in (
            ("        return False\n  # Authentik's own", "        return True\n  # Authentik's own"),
            ("      length_min: 12\n", "      length_min: 8\n"),
            ("password-change-stock-prompt\n    state: created\n", "password-change-stock-prompt\n"),
            ("      check_static_rules: true\n", "      check_static_rules: false\n"),
            ("      stage: !KeyOf stage-password-change-prompt\n", "      stage: !KeyOf other\n"),
            (
                "        - !KeyOf prompt-enrollment-password-repeat\n      validation_policies:\n"
                "        - !KeyOf policy-enrollment-password\n  # Order 0",
                "        - !KeyOf prompt-enrollment-password-repeat\n  # Order 0",
            ),
        ):
            with self.subTest(old=old):
                self.assertEqual(self.text.count(old), 1)
                self.assertTrue(problems(self.text.replace(old, new)))

    def test_guard_rejects_the_password_prompt_policies_swapped(self):
        for policy, target in (
            (ALWAYS, "binding-password-change-stock-prompt"),
            (NEVER, "binding-password-change-prompt"),
        ):
            with self.subTest(policy=policy):
                extra = (
                    "\n  - model: authentik_policies.policybinding\n    identifiers:\n"
                    f"      policy: !KeyOf {policy}\n      target: !KeyOf {target}\n      order: 5\n"
                )
                self.assertTrue(problems(self.text + extra))

    def test_guard_rejects_an_account_page_that_lets_the_email_change(self):
        for old, new in (
            ("            [name, default-user-settings-authorization],\n", ""),
            ("      stage: !KeyOf stage-user-settings-prompt\n", "      stage: !KeyOf other\n"),
            ("user-settings-stock-prompt\n    state: created\n", "user-settings-stock-prompt\n"),
        ):
            with self.subTest(old=old):
                self.assertEqual(self.text.count(old), 1)
                self.assertTrue(problems(self.text.replace(old, new)))
        self.assertTrue(problems(self.drop(NEVER, "binding-user-settings-stock-prompt")))

    def test_guard_rejects_an_unthrottled_new_email_flow(self):
        recovery = (
            "\n  - model: authentik_flows.flowstagebinding\n    id: binding-recovery-email\n"
            "    identifiers:\n      stage: !KeyOf stage-email-verification\n      order: 20\n"
        )
        self.assertTrue(problems(self.text + recovery))


def thread_problems(text):
    """One worker thread in every environment, or Authentik's tasks can deadlock (#956)."""
    # Above the first Helm block, so that no environment or condition can leave it out.
    always = text.split("\nstringData:\n", 1)[-1].split("\n  {{", 1)[0].splitlines()
    set_lines = [x for x in text.splitlines() if x.lstrip().startswith("AUTHENTIK_WORKER__")]
    if set_lines == [THREADS] and THREADS in always:
        return []
    return [f"config-secret.yaml must set `{THREADS.strip()}` once, outside any Helm block"]


class WorkerThreads(unittest.TestCase):
    def setUp(self):
        self.text = CONFIG_SECRET.read_text(encoding="utf-8")

    def test_one_thread(self):
        self.assertEqual(thread_problems(self.text), [])

    def test_guard_rejects_any_other_setting(self):
        line = THREADS + "\n"
        for name, text in (
            ("removed", self.text.replace(line, "")),
            ("two", self.text.replace(line, '  AUTHENTIK_WORKER__THREADS: "2"\n')),
            ("commented out", self.text.replace(line, "  # " + line.lstrip())),
            ("conditional", self.text.replace(line, "  {{- if .Values.x }}\n" + line)),
            ("set twice", self.text.replace(line, line + '  AUTHENTIK_WORKER__THREADS: "4"\n')),
            ("more processes", self.text.replace(line, line + '  AUTHENTIK_WORKER__PROCESSES: "2"\n')),
        ):
            with self.subTest(name):
                self.assertNotEqual(text, self.text)
                self.assertTrue(thread_problems(text))


class ClientAddresses(unittest.TestCase):
    """The Traefik arguments scw-cluster-prereqs.sh really passes, with the CLIs stubbed."""

    def install(self, setting):
        script = (
            f"set -euo pipefail; unset CF_API_TOKEN TRAEFIK_PROXY_PROTOCOL; {setting}\n"
            "helm() { echo \"helm $*\"; }; flux() { :; }\n"
            ". infra/cluster/scw-cluster-prereqs.sh; install_cluster_prereqs"
        )
        return subprocess.run(["bash", "-c", script], cwd=ROOT, capture_output=True, text=True)

    def traefik(self, setting):
        run = self.install(setting)
        self.assertEqual(run.returncode, 0, run.stderr)
        return next(x for x in run.stdout.splitlines() if "--install traefik" in x)

    def test_real_addresses_are_the_default(self):
        # An unset GitHub variable reaches the script as an empty string.
        for setting in ("", "TRAEFIK_PROXY_PROTOCOL=", "TRAEFIK_PROXY_PROTOCOL=true"):
            with self.subTest(setting=setting):
                args = self.traefik(setting)
                self.assertIn("scw-loadbalancer-proxy-protocol-v2=true", args)
                self.assertIn("ports.web.proxyProtocol.trustedIPs={", args)
                self.assertIn("ports.websecure.proxyProtocol.trustedIPs={", args)

    def test_can_be_switched_off_on_both_ends(self):
        args = self.traefik("TRAEFIK_PROXY_PROTOCOL=false")
        self.assertNotIn("proxy", args.lower())
        self.assertIn("--reset-values", args)

    def test_a_typo_fails_instead_of_picking_a_side(self):
        self.assertNotEqual(self.install("TRAEFIK_PROXY_PROTOCOL=off").returncode, 0)


if __name__ == "__main__":
    unittest.main()
