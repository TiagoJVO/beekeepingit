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
SIGNED_OUT = "policy-recovery-signed-out"
SEND = "policy-recovery-send"
PROOF = "policy-recovery-proof"
HAS_PASSWORD = "policy-has-password"
PORTUGUESE = "policy-portuguese-prompt"
RESERVED = "policy-enrollment-reserved-username"
PAGE_TITLE = "policy-page-title"
MAIL_SUBJECT = "policy-mail-subject"
# The steps that send a mail.
MAILS = ("binding-auth-email-verification", "binding-enrollment-email", "binding-recovery-email")
# The pages whose title only PAGE_TITLE sets. The two forms with a Portuguese twin and the
# new-password page are titled by the only policy bound there.
TITLED = (
    "binding-auth-identification",
    "binding-auth-password",
    "binding-auth-mfa",
    "binding-auth-email-verification",
    "binding-enrollment-email",
    "binding-recovery-identification",
    "binding-recovery-email",
    "binding-password-change-current",
)
# authentik's own rows: the policy that decides them is bound by authentik's file, not ours.
STOCK_DECIDED = ("binding-auth-password", "binding-auth-mfa")
TITLES = {
    "default-authentication-flow": "Iniciar sessão",
    "beekeepingit-enrollment": "Criar conta",
    "beekeepingit-recovery": "Redefinir palavra-passe",
    "default-password-change": "Alterar palavra-passe",
}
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


def ref(entry, key):
    return (field(entry, key) or "").removeprefix("!KeyOf ")


def recovery_problems(by_id, bound, require, live):
    """Password reset (#883): what keeps a typed name from being enough to set a password."""
    found = []
    flow = "flow-recovery"
    brand = next(
        (e for e in by_id["__all__"] if e.startswith("model: authentik_brands.brand")), ""
    )
    if field(brand, "flow_recovery") != f"!KeyOf {flow}":
        found.append("the brand has no recovery flow")
    if not any(
        field(e, "recovery_flow") == f"!KeyOf {flow}"
        for e in by_id["__all__"]
        if "name: default-authentication-identification" in e
    ):
        found.append("the sign-in page does not link to the recovery flow")
    if field(by_id.get(flow, ""), "denied_action") != "message":
        found.append("the recovery flow must show why it refuses (denied_action: message)")
    signed_out = bound.get((SIGNED_OUT, flow))
    if signed_out is None or not live(signed_out):
        found.append(f"{SIGNED_OUT} is not bound to the recovery flow")
    identification = by_id.get("stage-recovery-identification", "")
    if field(identification, "pretend_user_exists") != "true" or "password_stage:" in identification:
        found.append("the recovery identification stage must pretend, with no password stage")
    email = by_id.get("stage-recovery-email", "")
    # policy-recovery-proof works out from the expiry when a link was made.
    if field(email, "token_expiry") != "minutes=30":
        found.append("the reset link must be valid for minutes=30, or change policy-recovery-proof")
    if field(email, "activate_user_on_success") != "false":
        found.append("a reset must not re-enable a disabled account")
    if field(email, "template") != "email/password_reset.html":
        found.append("the reset mail must use authentik's built-in template name")
    bindings = {
        "binding-recovery-identification": ("stage-recovery-identification", "10"),
        "binding-recovery-email": ("stage-recovery-email", "20"),
        "binding-recovery-prompt": ("stage-password-change-prompt", "30"),
        "binding-recovery-write": ("stage-email-verification-write", "40"),
    }
    for ident, (stage, order) in bindings.items():
        entry = by_id.get(ident, "")
        if (ref(entry, "target"), ref(entry, "stage"), field(entry, "order")) != (flow, stage, order):
            found.append(f"{ident} must bind {stage} to the recovery flow at {order}")
    if any(
        ref(e, "target") == flow and "user_login" in (field(e, "stage") or "")
        for e in by_id["__all__"]
        if e.startswith("model: authentik_flows.flowstagebinding")
    ):
        found.append("a reset must not sign in by itself")
    require(SEND, "binding-recovery-email")
    require(ALWAYS, "binding-recovery-email")
    for target in ("binding-recovery-prompt", "binding-recovery-write"):
        require(PROOF, target)
        # Any mode: one other passing policy would let the stage run without the proof.
        others = [p for (p, t), e in bound.items() if t == target and p != PROOF and live(e)]
        if others:
            found.append(f"only {PROOF} may be bound to {target}, not {others}")
    return found


def current_password_problems(by_id, bound, require, live):
    """Changing a password asks for the current one (#947)."""
    found = []
    ident = "binding-password-change-current"
    entry = by_id.get(ident, "")
    if (
        "[slug, default-password-change]" not in entry
        or ref(entry, "stage") != "stage-current-password"
        or int(field(entry, "order") or 0) >= 0
    ):
        found.append("the current password is not asked for before the new one")
    stage = by_id.get("stage-current-password", "")
    if not stage.startswith("model: authentik_stages_password.passwordstage"):
        found.append("stage-current-password must be a password stage")
    if field(stage, "backends") != "[authentik.core.auth.InbuiltBackend]" or "configure_flow" in stage:
        found.append("stage-current-password: only the inbuilt backend, and no configure_flow")
    require(HAS_PASSWORD, ident)
    require(LOCKOUT, ident)
    decides = bound.get((HAS_PASSWORD, ident), "")
    if field(decides, "failure_result") != "true":
        found.append(f"{HAS_PASSWORD}: an error must ask for the password (failure_result: true)")
    lockout = bound.get((LOCKOUT, ident), "")
    if int(field(decides, "order") or 0) >= int(field(lockout, "order") or 0):
        found.append(f"{HAS_PASSWORD} names the account, so it must run before {LOCKOUT}")
    return found


def listed(entry, key):
    """The `!KeyOf` ids of a list attribute, in order."""
    found = re.search(rf"^      {key}:\n((?:        - .+\n)+)", entry, flags=re.M)
    return re.findall(r"!KeyOf (\S+)", found.group(1)) if found else []


def portuguese_problems(by_id, bound, require, live):
    """Portuguese field names (#1083): the same form, the same rules, never a skipped step."""
    found = []
    prompts = [f"prompt-enrollment-{x}" for x in ("username", "email", "password", "password-repeat")]
    stages = ("stage-enrollment-prompt", "stage-password-change-prompt")

    def rule(ident, words):
        attrs = by_id.get(ident, "").split("    attrs:\n", 1)[-1].split("\n")
        return sorted(x for x in attrs if x.strip() and x.strip().split(":")[0] not in words)

    # A twin that is removed or absent leaves the English words, or an old rule.
    for twin in [*prompts, PASSWORD_RULE, *stages]:
        entry = by_id.get(f"{twin}-pt", "")
        if not entry or not live(entry):
            found.append(f"{twin}-pt is missing")
    for prompt in prompts:
        english, portuguese = by_id.get(prompt, ""), by_id.get(f"{prompt}-pt", "")
        words = ("name", "label", "placeholder")
        if rule(f"{prompt}-pt", words) != rule(prompt, words):
            found.append(f"{prompt}-pt must differ from {prompt} in its words only")
        if field(portuguese, "name") != f"{field(english, 'name')}-pt":
            found.append(f"{prompt}-pt must be named after {prompt}")

    words = ("name", "error_message")
    if rule(f"{PASSWORD_RULE}-pt", words) != rule(PASSWORD_RULE, words):
        found.append(f"{PASSWORD_RULE}-pt must be the rule of {PASSWORD_RULE}")
    for stage in stages:
        english, portuguese = by_id.get(stage, ""), by_id.get(f"{stage}-pt", "")
        if field(portuguese, "name") != f"{field(english, 'name')}-pt":
            found.append(f"{stage}-pt must be named after {stage}")
        if listed(portuguese, "fields") != [f"{x}-pt" for x in listed(english, "fields")]:
            found.append(f"{stage}-pt must have the fields of {stage}")
        rules = [
            f"{x}-pt" if x == PASSWORD_RULE else x for x in listed(english, "validation_policies")
        ]
        if listed(portuguese, "validation_policies") != rules:
            found.append(f"{stage}-pt must check what {stage} checks")
    if RESERVED not in listed(by_id.get("stage-enrollment-prompt-pt", ""), "validation_policies"):
        found.append(f"the Portuguese sign-up form does not apply {RESERVED}")

    for target in ("binding-enrollment-prompt", "binding-password-change-prompt"):
        require(PORTUGUESE, target)
        entry = bound.get((PORTUGUESE, target), "")
        # An error must leave the English stage in place; without this it skips the step.
        if field(entry, "failure_result") != "true" or field(entry, "negate") == "true":
            found.append(f"{PORTUGUESE} -> {target} must set failure_result: true, and not negate")
        others = [p for (p, t), e in bound.items() if t == target and p != PORTUGUESE and live(e)]
        if others:
            found.append(f"only {PORTUGUESE} may be bound to {target}, not {others}")
    return found


def page_title_problems(text, by_id, bound, require, live):
    """Portuguese page titles: set on the request's own copy of the flow, deciding nothing."""
    found = []
    if PAGE_TITLE not in by_id or not live(by_id[PAGE_TITLE]):
        return [f"{PAGE_TITLE} is missing"]
    code = expression(text, PAGE_TITLE)
    returns = [x.strip() for x in code.splitlines() if re.search(r"\breturn\b", x)]
    if not returns or set(returns) != {"return False"}:
        found.append(f"{PAGE_TITLE} must never vote: every return is `return False`")
    for word in (".save(", ".update(", ".delete(", "objects.", "flow_plan"):
        if word in code:
            found.append(f"{PAGE_TITLE} must not use `{word}`")
    targets = sorted(t for (p, t) in bound if p == PAGE_TITLE)
    if targets != sorted(TITLED):
        found.append(f"{PAGE_TITLE} must be bound to exactly {sorted(TITLED)}, not {targets}")
    silent = (LOCKOUT, THROTTLE, SEND, PAGE_TITLE, MAIL_SUBJECT)
    for target in TITLED:
        require(PAGE_TITLE, target)
        # Any mode: a binding whose policies all answer False skips its stage.
        voters = [p for (p, t), e in bound.items() if t == target and p not in silent and live(e)]
        if not voters and target not in STOCK_DECIDED:
            found.append(f"{target}: with no policy that can vote, {PAGE_TITLE} SKIPS the stage")
    for target in ("binding-auth-identification", "binding-recovery-identification"):
        require(ALWAYS, target)
    # authentik's own sign-in row, claimed: `order` would be a second identification stage.
    claim = by_id.get("binding-auth-identification", "")
    if (
        "[slug, default-authentication-flow]" not in claim
        or "[name, default-authentication-identification]" not in claim
        or field(claim, "order") is not None
    ):
        found.append("binding-auth-identification must claim authentik's row, with no `order`")
    return found


def mail_subject_problems(text, by_id, bound, require, live):
    """The mail's subject in the reader's Portuguese: it changes the subject and decides nothing."""
    if MAIL_SUBJECT not in by_id or not live(by_id[MAIL_SUBJECT]):
        return [f"{MAIL_SUBJECT} is missing"]
    found = []
    code = expression(text, MAIL_SUBJECT)
    returns = [x.strip() for x in code.splitlines() if re.search(r"\breturn\b", x)]
    if not returns or set(returns) != {"return False"}:
        found.append(f"{MAIL_SUBJECT} must never vote: every return is `return False`")
    # What it may set: the subject, and names of its own.
    for changed in re.findall(r"^\s*([\w.\[\]\"']*[.\]][\w\"']*)\s*=[^=]", code, flags=re.M):
        if changed != "stage.subject":
            found.append(f"{MAIL_SUBJECT} must not change `{changed}`")
    for word in (".save(", ".update(", ".delete(", ".pop(", "objects.", "setattr"):
        if word in code:
            found.append(f"{MAIL_SUBJECT} must not use `{word}`")
    targets = sorted(t for (p, t) in bound if p == MAIL_SUBJECT)
    if targets != sorted(MAILS):
        found.append(f"{MAIL_SUBJECT} must be bound to exactly {sorted(MAILS)}, not {targets}")
    for target in MAILS:
        require(MAIL_SUBJECT, target)
    return found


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

    by_id["__all__"] = all_entries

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
        i
        for i, e in by_id.items()
        if i != "__all__" and e.startswith("model: authentik_stages_email.emailstage")
    }
    for ident, entry in by_id.items():
        if ident == "__all__" or not entry.startswith("model: authentik_flows.flowstagebinding"):
            continue
        if (field(entry, "stage") or "").removeprefix("!KeyOf ") not in email_stages:
            continue
        require(THROTTLE, ident)
        others = [p for (p, t), e in bound.items() if t == ident and live(e)]
        if not set(others) - {THROTTLE, PAGE_TITLE, MAIL_SUBJECT}:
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
    found += recovery_problems(by_id, bound, require, live)
    found += current_password_problems(by_id, bound, require, live)
    found += portuguese_problems(by_id, bound, require, live)
    found += page_title_problems(text, by_id, bound, require, live)
    found += mail_subject_problems(text, by_id, bound, require, live)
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
    never_decide = (LOCKOUT, THROTTLE, ALWAYS, USER_TYPE, NEVER, SEND, PAGE_TITLE, MAIL_SUBJECT)
    for (policy, target), entry in bound.items():
        for flag in ("negate", "failure_result"):
            if policy in never_decide and field(entry, flag) == "true":
                found.append(f"{policy} -> {target} must not set {flag}: true")
        # These two decide, and a refusal or an error must never turn into a pass.
        refused = ("negate",) if policy == HAS_PASSWORD else ("negate", "failure_result")
        for flag in refused:
            if policy in (SIGNED_OUT, PROOF, HAS_PASSWORD) and field(entry, flag) == "true":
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
                # No "contains": on a JSON field that is containment, not a text search.
                ops = ("gte", "startswith", "iregex", "iexact", "icontains")
                op = path.pop() if path[-1] in ops else "exact"
                got = value(row, path)
                ok = {
                    "exact": lambda: got == wanted,
                    "iexact": lambda: str(got).lower() == wanted.lower(),
                    "icontains": lambda: wanted.lower() in str(got or "").lower(),
                    "gte": lambda: got >= wanted,
                    "startswith": lambda: str(got).startswith(wanted),
                    "iregex": lambda: re.search(wanted, str(got or ""), re.I) is not None,
                }[op]()
                if not ok:
                    return False
            return True

        return Rows(row for row in self if matches(row))

    def exclude(self, **lookups):
        dropped = self.filter(**lookups)
        return Rows(row for row in self if row not in dropped)

    def count(self, *args):
        return super().count(*args) if args else len(self)

    def exists(self):
        return bool(self)

    def first(self):
        return self[0] if self else None

    def get(self, **lookups):
        (row,) = self.filter(**lookups)
        return row


class DenyStage:
    def __init__(self, name="", deny_message=""):
        self.name, self.deny_message = name, deny_message


class Obj(types.SimpleNamespace):
    pass


class UserWriteStage(Obj):
    pass


class User(Obj):
    """An unsaved account, as authentik makes one for a name it does not know."""

    def __init__(self, **fields):
        fields = {
            "pk": None,
            "is_active": True,
            "is_superuser": False,
            "type": "internal",
            "password_change_date": NOW - timedelta(days=30),
            **fields,
        }
        super().__init__(**fields)


EVENTS, TOKENS, USERS, DELETED, DEVICES = Rows(), Rows(), Rows(), [], Rows()
APP_PASSWORDS = Rows()
User.objects = USERS


class Table:
    """Records who had rows deleted from it."""

    def __init__(self, name):
        self.name = name

    def filter(self, **lookups):
        return Obj(
            delete=lambda: DELETED.append((self.name, lookups)),
            exists=lambda: bool(APP_PASSWORDS.filter(**lookups)),
        )


OWNED = ("Session", "Token", "AuthorizationCode", "AccessToken", "RefreshToken", "DeviceToken")


def model(name):
    return Obj(objects=Table(name))


class PromptStage(types.SimpleNamespace):
    """The stages that exist, looked up by name."""

    names = tuple(
        f"beekeepingit-{form}-prompt{twin}"
        for form in ("enrollment", "password-change")
        for twin in ("", "-pt")
    )
    broken = False

    class objects:  # noqa: N801 - as in Django
        @staticmethod
        def get(name):
            if PromptStage.broken or name not in PromptStage.names:
                raise LookupError(name)
            return PromptStage(name=name)


# The languages the policies switched the request to.
LANGUAGES = []


def install_stubs():
    modules = {
        "django.utils.timezone": {"now": lambda: NOW},
        "django.utils.translation": {"activate": LANGUAGES.append},
        "authentik.events.models": {"Event": Obj(objects=EVENTS)},
        "authentik.flows.models": {"FlowToken": Obj(objects=TOKENS)},
        "authentik.stages.deny.models": {"DenyStage": DenyStage},
        "authentik.stages.user_write.models": {"UserWriteStage": UserWriteStage},
        "authentik.stages.prompt.models": {"PromptStage": PromptStage},
        "authentik.core.models": {
            "User": User,
            "Session": model("Session"),
            "Token": model("Token"),
            "TokenIntents": Obj(INTENT_APP_PASSWORD="app_password"),
        },
        "authentik.providers.oauth2.models": {n: model(n) for n in OWNED[2:]},
        "authentik.stages.password.models": {"PasswordDevice": Obj(objects=DEVICES)},
        "authentik.core.sources.stage": {"PLAN_CONTEXT_SOURCES_CONNECTION": "connection"},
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
        for rows in (EVENTS, TOKENS, USERS, DELETED, DEVICES, APP_PASSWORDS, LANGUAGES):
            rows.clear()

    daily_ceiling = 0
    result = False

    def evaluate(
        self, context, ip="203.0.113.1", method="GET", lang="en", stage=None, signed_in=None,
        no_http=False, view=None,
    ):
        """Run the policy the way authentik does; return its result and the plan after it."""
        stage = stage or Obj(name="stage")
        plan = Obj(context=context, bindings=[Obj(stage=stage)])
        visitor = signed_in or Obj(is_authenticated=False, pk=None)
        http = Obj(method=method, LANGUAGE_CODE=lang, user=visitor)
        # The flow executor's request, whose view holds this request's copy of the flow.
        if view:
            http.parser_context = {"view": view}
        # Outside a web request authentik defines no `http_request` name at all.
        name = "" if no_http else "http_request, "
        code = f"def handler(request, {name}ak_client_ip, ak_logger):\n" + re.sub(
            r"^", "    ", expression(BLUEPRINT.read_text(encoding="utf-8"), self.policy), flags=re.M
        )
        # The one Helm value inside a policy, filled in as the chart would (#417).
        code = code.replace("{{ .Values.email.dailyCeiling | int }}", str(self.daily_ceiling))
        self.messages = []
        scope = {
            "ak_message": self.messages.append,
            "ak_is_group_member": lambda user, name: name in getattr(user, "groups", ()),
        }
        exec(compile(code, self.policy, "exec"), scope)  # noqa: S102 - our own blueprint
        http = None if no_http else http
        request = Obj(context={"flow_plan": plan, **context}, http_request=http)
        self.warnings = []
        logger = Obj(warning=lambda *a, **k: self.warnings.append(a))
        given = () if no_http else (http,)
        return scope["handler"](request, *given, ip, logger), plan

    def run_policy(self, context, **kwargs):
        """The deny message the policy put in place of the stage, or None if the stage runs.

        For a policy that never votes: it shares its binding with the one that decides.
        """
        stage = Obj(name=kwargs.pop("stage_name", "stage"))
        result, plan = self.evaluate(context, stage=stage, **kwargs)
        self.assertIs(result, False)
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

    def test_linked_source_mails_leave_the_allowance_alone(self):
        link_mail = expression(BLUEPRINT.read_text(encoding="utf-8"), "policy-source-linked-mail")
        subject = re.search(r'^subject = "(.+)"$', link_mail, flags=re.M).group(1)
        self.sent("ana@example.org", times=10)
        for event in EVENTS:
            event.context["subject"] = subject
        self.assertIsNone(self.send())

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


RECOVERY_STAGE = "beekeepingit-recovery-email"


def account(**fields):
    fields = {"pk": 7, "username": "ana", "email": "ana@example.org", "groups": (), **fields}
    user = User(**fields)
    USERS.append(user)
    return user


def signed_in():
    return Obj(is_authenticated=True, pk=9)


class ResetThrottle(PolicyCase):
    """A refusal would name the accounts that exist, so a reset only pretends (#883)."""

    policy = THROTTLE

    def test_a_full_mailbox_is_answered_like_an_unknown_name(self):
        for _ in range(5):
            TOKENS.append(Obj(identifier="ak-email-stage-x", user=Obj(email="ana@example.org")))
        context = {"pending_user": account()}
        self.assertIsNone(self.run_policy(context, stage_name=RECOVERY_STAGE))
        self.assertIsNone(context["pending_user"].pk, "no mail goes to an unsaved account")
        self.assertEqual(context["pending_user"].email, "ana@example.org")

    def test_the_daily_limit_of_the_environment_is_answered_the_same(self):
        self.daily_ceiling = 1
        EVENTS.append(Obj(action="email_sent", created=NOW, context={"to_email": '["a@b.c"]'}))
        context = {"pending_user": account()}
        self.assertIsNone(self.run_policy(context, stage_name=RECOVERY_STAGE))
        self.assertIsNone(context["pending_user"].pk, "no mail goes to an unsaved account")

    def test_a_free_mailbox_is_left_alone(self):
        user = account()
        context = {"pending_user": user}
        self.assertIsNone(self.run_policy(context, stage_name=RECOVERY_STAGE))
        self.assertIs(context["pending_user"], user)


class ResetsDoNotCount(PolicyCase):
    """A reset is mailed only to a real account: counting it elsewhere would name them (#883)."""

    policy = THROTTLE

    def reset_traffic(self):
        for _ in range(5):
            TOKENS.append(
                Obj(
                    identifier="ak-email-stage-x",
                    user=Obj(email="ana@example.org"),
                    flow=Obj(slug="beekeepingit-recovery"),
                )
            )
        for _ in range(10):
            EVENTS.append(
                Obj(
                    action="email_sent",
                    created=NOW - timedelta(hours=1),
                    context={
                        "to_email": '["ana@example.org"]',
                        "body": '<a href="https://a.example/if/flow/beekeepingit-recovery/?x">',
                    },
                )
            )

    def test_registration_and_sign_in_ignore_them(self):
        self.reset_traffic()
        context = {"pending_user": Obj(email="ana@example.org")}
        self.assertIsNone(self.run_policy(context))
        self.daily_ceiling = 3
        self.assertIsNone(self.run_policy(context))

    def test_a_reset_still_counts_them(self):
        self.reset_traffic()
        context = {"pending_user": account()}
        self.assertIsNone(self.run_policy(context, stage_name=RECOVERY_STAGE))
        self.assertIsNone(context["pending_user"].pk)


class ResetSend(PolicyCase):
    policy = SEND

    def send(self, user, **context):
        context = {"pending_user": user, **context}
        message = self.run_policy(context, stage_name=RECOVERY_STAGE)
        self.assertIsNone(message)
        return context["pending_user"]

    def test_an_ordinary_account_gets_the_mail(self):
        for fields in ({}, {"type": "external"}):
            user = account(**fields)
            self.assertIs(self.send(user), user)

    def test_accounts_a_mailbox_must_not_open_are_pretended(self):
        for name, fields in (
            ("disabled", {"is_active": False}),
            ("superuser", {"is_superuser": True}),
            ("operator", {"groups": ("platform-operator",)}),
            ("service account", {"type": "service_account"}),
            ("no address", {"email": ""}),
        ):
            with self.subTest(name):
                self.assertIsNone(self.send(account(**fields)).pk)

    def test_the_link_sets_its_own_account_back(self):
        """A later request in the same browser must not spoil an earlier, valid link."""
        owner = account()
        token = Obj(user=owner, user_id=owner.pk)
        self.assertIs(self.send(User(username="x", email="x@example.org"), is_restored=token), owner)

    def test_signed_in_is_told_to_sign_out(self):
        for lang, words in (("en", "Sign out first"), ("pt", "Termine a sessão")):
            context = {"pending_user": account(), "is_restored": object()}
            message = self.run_policy(context, signed_in=signed_in(), lang=lang)
            self.assertIn(words, message)


class ResetSignedOut(PolicyCase):
    policy = SIGNED_OUT

    def test_only_a_signed_out_visitor(self):
        self.assertIs(self.evaluate({})[0], True)
        for lang, words in (("en", "Sign out first"), ("pt", "Termine a sessão")):
            self.assertIs(self.evaluate({}, signed_in=signed_in(), lang=lang)[0], False)
            self.assertIn(words, self.messages[0])


class ResetProof(PolicyCase):
    """The only thing that opens the new-password step: the emailed link, for this account."""

    policy = PROOF

    def link(self, user, minutes=5):
        expires = NOW + timedelta(minutes=minutes)
        return Obj(user=user, user_id=user.pk, expires=expires, identifier="link")

    def write(self, user, data, **context):
        context = {
            "pending_user": user,
            "is_restored": self.link(user),
            "prompt_data": data,
            "password_asked": "link",
            **context,
        }
        return context, self.check(context, stage=UserWriteStage(name="write"))

    def test_the_write_holds_the_new_password_and_nothing_else(self):
        data = {"password": "n", "password_repeat": "n", "email": "other@example.org"}
        context, message = self.write(account(), data, groups=["g"], user_path="p", user_type="x")
        self.assertIsNone(message)
        self.assertEqual(context["prompt_data"], {"password": "n"})
        self.assertFalse({"groups", "user_path", "user_type"} & set(context))

    def test_no_write_unless_the_new_password_page_was_shown_for_this_link(self):
        for asked in (None, "another link"):
            with self.subTest(asked=asked):
                _, message = self.write(account(), {"password": "n"}, password_asked=asked)
                self.assertIn("no longer valid", message)
        self.assertEqual(DELETED, [])

    def test_no_password_no_write(self):
        _, message = self.write(account(), {"email": "other@example.org"})
        self.assertIn("no longer valid", message)
        self.assertEqual(DELETED, [])

    def test_the_new_password_page_starts_empty(self):
        user = account()
        context = {"pending_user": user, "is_restored": self.link(user)}
        context["prompt_data"] = {"email": "other@example.org"}
        self.assertIsNone(self.check(context))
        self.assertEqual(context["prompt_data"], {})

    def test_a_password_changed_after_the_link_was_made_ends_it(self):
        # The link was made 31 minutes before it expires: here, 26 minutes ago.
        user = account(password_change_date=NOW - timedelta(minutes=25))
        context = {"pending_user": user, "is_restored": self.link(user)}
        self.assertIn("no longer valid", self.check(context))
        user.password_change_date = NOW - timedelta(minutes=27)
        self.assertIsNone(self.check({"pending_user": user, "is_restored": self.link(user)}))

    def check(self, context, stage=None, **kwargs):
        stage = stage or Obj(name="beekeepingit-password-change-prompt")
        result, plan = self.evaluate(context, stage=stage, **kwargs)
        # It decides, so a refusal replaces the stage: False would skip it without a word.
        self.assertIs(result, True)
        after = plan.bindings[0].stage
        return None if after is stage else after.deny_message

    def test_the_link_opens_the_step_with_the_account_as_it_is_now(self):
        current = account()
        old = User(pk=current.pk, username="ana", email="old@example.org")
        context = {"pending_user": old, "is_restored": self.link(old)}
        self.assertIsNone(self.check(context))
        self.assertIs(context["pending_user"], current)
        self.assertEqual(DELETED, [], "nothing ends before the new password is written")

    def test_no_proof(self):
        user, other = account(), account(pk=8, username="rui")
        for name, context in (
            ("no link", {"pending_user": user}),
            ("no account", {"is_restored": self.link(user)}),
            ("another account's link", {"pending_user": user, "is_restored": self.link(other)}),
            ("unknown name", {"pending_user": User(username="x"), "is_restored": self.link(user)}),
            ("expired", {"pending_user": user, "is_restored": self.link(user, minutes=-1)}),
        ):
            with self.subTest(name):
                self.assertIn("no longer valid", self.check(context, stage=UserWriteStage(name="w")))
        self.assertEqual(DELETED, [])

    def test_an_account_changed_after_the_request_is_refused(self):
        for name, fields in (
            ("disabled", {"is_active": False}),
            ("superuser", {"is_superuser": True}),
            ("operator", {"groups": ("platform-operator",)}),
        ):
            with self.subTest(name):
                USERS.clear()
                account(**fields)
                pickled = User(pk=7, username="ana", email="ana@example.org")
                context = {"pending_user": pickled, "is_restored": self.link(pickled)}
                self.assertIn("no longer valid", self.check(context))

    def test_signed_in_is_told_to_sign_out(self):
        user = account()
        context = {"pending_user": user, "is_restored": self.link(user)}
        self.assertIn("Sign out first", self.check(context, signed_in=signed_in()))
        self.assertIn("Termine a sessão", self.check(context, signed_in=signed_in(), lang="pt"))

    def test_everything_that_signs_the_account_in_ends_before_the_write(self):
        user = account()
        context = {
            "pending_user": user,
            "is_restored": self.link(user),
            "prompt_data": {"password": "n"},
            "password_asked": "link",
        }
        self.assertIsNone(self.check(context, stage=UserWriteStage(name="write")))
        self.assertEqual(sorted(name for name, _ in DELETED), sorted(OWNED))
        for name, lookups in DELETED:
            self.assertIn(user, lookups.values(), name)
        tokens = next(lookups for name, lookups in DELETED if name == "Token")
        self.assertIs(tokens["managed__isnull"], True, "authentik's own tokens stay")


class PortugueseResetPage(ResetProof):
    """The page is chosen inside the proof, after its checks (#1083)."""

    def opened(self, lang, user=None):
        user = user or account()
        stage = Obj(name="beekeepingit-password-change-prompt")
        context = {"pending_user": user, "is_restored": self.link(user)}
        result, plan = self.evaluate(context, stage=stage, lang=lang)
        self.assertIs(result, True)
        return context, plan.bindings[0].stage

    def test_portuguese_and_english(self):
        for lang, name in (
            ("pt", "beekeepingit-password-change-prompt-pt"),
            ("pt-pt", "beekeepingit-password-change-prompt-pt"),
            ("en", "beekeepingit-password-change-prompt"),
        ):
            with self.subTest(lang=lang):
                context, stage = self.opened(lang)
                self.assertEqual(stage.name, name)
                self.assertEqual(context["password_asked"], "link")

    def test_the_page_follows_a_change_of_language(self):
        user = account()
        context = {"pending_user": user, "is_restored": self.link(user)}
        english = "beekeepingit-password-change-prompt"
        stage = Obj(name=english)
        for lang, name in (("pt", f"{english}-pt"), ("en", english), ("pt", f"{english}-pt")):
            with self.subTest(lang=lang):
                _, plan = self.evaluate(context, stage=stage, lang=lang)
                stage = plan.bindings[0].stage
                self.assertEqual(stage.name, name)

    def test_an_error_keeps_the_english_page(self):
        PromptStage.broken = True
        self.addCleanup(setattr, PromptStage, "broken", False)
        _, stage = self.opened("pt")
        self.assertEqual(stage.name, "beekeepingit-password-change-prompt")

    def test_no_proof_no_page_in_portuguese_either(self):
        stage = Obj(name="beekeepingit-password-change-prompt")
        message = self.check({"pending_user": account()}, stage=stage, lang="pt")
        self.assertIn("já não é válida", message)


    def test_outside_a_web_request_nothing_opens(self):
        user = account()
        context = {"pending_user": user, "is_restored": self.link(user)}
        # It stops at the signed-out check: the binding's failure_result, false, opens nothing.
        with self.assertRaises(NameError):
            self.evaluate(context, no_http=True)
        self.assertNotIn("password_asked", context)
        self.assertEqual(DELETED, [])


class PortugueseStage(PolicyCase):
    """Sign-up and change of password: the stage is swapped on its own binding (#1083)."""

    policy = PORTUGUESE

    def stage(self, name, lang):
        result, plan = self.evaluate({}, stage=Obj(name=name), lang=lang)
        self.assertIs(result, True, "it never takes the step away")
        return plan.bindings[0].stage.name

    def test_portuguese_and_english(self):
        for name in ("beekeepingit-enrollment-prompt", "beekeepingit-password-change-prompt"):
            with self.subTest(name):
                self.assertEqual(self.stage(name, "pt"), f"{name}-pt")
                self.assertEqual(self.stage(f"{name}-pt", "pt"), f"{name}-pt")
                # The language picker, after the Portuguese form was saved with the plan.
                self.assertEqual(self.stage(f"{name}-pt", "en"), name)
                self.assertEqual(self.stage(name, "en"), name)
                self.assertEqual(self.stage(name, None), name)

    def test_outside_a_web_request_it_is_english(self):
        stage = Obj(name="beekeepingit-enrollment-prompt")
        result, plan = self.evaluate({}, stage=stage, no_http=True)
        self.assertIs(result, True)
        self.assertIs(plan.bindings[0].stage, stage)

    def test_an_error_keeps_the_stage_and_is_only_logged(self):
        PromptStage.broken = True
        self.addCleanup(setattr, PromptStage, "broken", False)
        stage = Obj(name="beekeepingit-enrollment-prompt")
        result, plan = self.evaluate({}, stage=stage, lang="pt")
        self.assertIs(result, True)
        self.assertIs(plan.bindings[0].stage, stage)
        self.assertEqual(len(self.warnings), 1)
        # In the language of the stage there is nothing to load.
        self.evaluate({}, stage=stage, lang="en")
        self.assertEqual(self.warnings, [])


def view_of(slug):
    return Obj(flow=Obj(slug=slug, title="English title"))


class BrokenView:
    @property
    def flow(self):
        raise RuntimeError("no flow")


class PageTitle(PolicyCase):
    """The title policy: the request's own flow object, and no vote."""

    policy = PAGE_TITLE

    def title(self, view, lang="pt", **kwargs):
        result, plan = self.evaluate({}, lang=lang, view=view, **kwargs)
        self.assertIs(result, False)
        self.assertEqual(plan.bindings[0].stage.name, "stage")
        return view.flow.title if view and not isinstance(view, BrokenView) else None

    def test_portuguese(self):
        for slug, title in TITLES.items():
            for lang in ("pt", "pt-pt"):
                with self.subTest(slug=slug, lang=lang):
                    self.assertEqual(self.title(view_of(slug), lang), title)
        self.assertEqual(set(LANGUAGES), {"pt-pt"})

    def test_the_language_authentiks_page_asks_for(self):
        self.title(view_of("default-authentication-flow"), "pt-br")
        self.assertEqual(LANGUAGES, ["pt-pt"])

    def test_english_and_other_flows_keep_the_row_title(self):
        for slug in TITLES:
            for lang in ("en", None):
                with self.subTest(slug=slug, lang=lang):
                    self.assertEqual(self.title(view_of(slug), lang), "English title")
        self.assertEqual(LANGUAGES, [])
        self.assertEqual(self.title(view_of("default-user-settings-flow")), "English title")

    def test_nothing_is_raised(self):
        self.title(None)  # a plain request has no parser_context
        self.title(BrokenView())
        self.title(None, no_http=True)


class MailSubject(PolicyCase):
    """The subject follows the reader; the stage and the vote do not change."""

    policy = MAIL_SUBJECT

    def subject(self, name, saved, lang, before="Account Confirmation"):
        user = Obj(pk=1, locale=lambda http: saved or http.LANGUAGE_CODE)
        stage = Obj(name=name, subject=before)
        result, plan = self.evaluate({"pending_user": user}, stage=stage, lang=lang)
        self.assertIs(result, False)
        self.assertIs(plan.bindings[0].stage, stage)
        return stage.subject

    def test_words(self):
        for name, english, portuguese in (
            ("beekeepingit-email-verification", "Account Confirmation", "Confirmação de Conta"),
            ("beekeepingit-recovery-email", "Password Reset", "Redefinição de Palavra-Passe"),
        ):
            for saved, lang, want in (
                ("", "pt-br", portuguese),
                ("", "pt-pt", portuguese),
                ("", "en-gb", english),
                ("pt-BR", "en-gb", portuguese),
                ("pt_PT", "en-gb", portuguese),
                ("en", "pt-br", english),
            ):
                with self.subTest(name=name, saved=saved, lang=lang):
                    self.assertEqual(self.subject(name, saved, lang), want)
            # Sent in Portuguese, then again in English: the plan holds the first one.
            self.assertEqual(self.subject(name, "", "en-gb", portuguese), english)

    def test_nothing_is_raised(self):
        self.assertEqual(self.subject("another-stage", "", "pt-br", "Kept"), "Kept")
        for context in ({}, {"pending_user": None}, {"pending_user": Obj()}):
            result, _ = self.evaluate(context, stage=Obj(name="beekeepingit-recovery-email"))
            self.assertIs(result, False)
        result, _ = self.evaluate({}, no_http=True)
        self.assertIs(result, False)


class PortugueseTitles(PolicyCase):
    """The forms with a Portuguese twin, and the new-password page, title themselves."""

    def test_forms(self):
        self.policy = PORTUGUESE
        for slug, name in (
            ("beekeepingit-enrollment", "beekeepingit-enrollment-prompt"),
            ("default-password-change", "beekeepingit-password-change-prompt"),
        ):
            for lang, title in (("pt", TITLES[slug]), ("en", "English title")):
                with self.subTest(slug=slug, lang=lang):
                    view = view_of(slug)
                    result, _ = self.evaluate({}, stage=Obj(name=name), lang=lang, view=view)
                    self.assertIs(result, True)
                    self.assertEqual(view.flow.title, title)
            with self.subTest("an error in the title leaves the form's language", slug=slug):
                _, plan = self.evaluate({}, stage=Obj(name=name), lang="pt", view=BrokenView())
                self.assertEqual(plan.bindings[0].stage.name, f"{name}-pt")
                self.assertEqual(self.warnings, [])

    def test_new_password_page(self):
        self.policy = PROOF
        user = account()
        link = ResetProof.link(self, user)
        slug = "beekeepingit-recovery"
        for lang, title in (("pt", TITLES[slug]), ("en", "English title")):
            with self.subTest(lang=lang):
                view = view_of(slug)
                stage = Obj(name="beekeepingit-password-change-prompt")
                context = {"pending_user": user, "is_restored": link}
                result, _ = self.evaluate(context, stage=stage, lang=lang, view=view)
                self.assertIs(result, True)
                self.assertEqual(view.flow.title, title)
        context = {"pending_user": user, "is_restored": link}
        result, plan = self.evaluate(context, stage=stage, lang="pt", view=BrokenView())
        self.assertIs(result, True)
        self.assertEqual(plan.bindings[0].stage.name, "beekeepingit-password-change-prompt-pt")


class ReservedUsername(PolicyCase):
    policy = RESERVED

    def test_refused_in_both_languages(self):
        for lang, words in (("en", "This username is reserved."), ("pt", "está reservado")):
            with self.subTest(lang=lang):
                context = {"prompt_data": {"username": " Platform-Operator "}}
                result, _ = self.evaluate(context, lang=lang)
                self.assertIs(result, False)
                self.assertIn(words, self.messages[0])
                result, _ = self.evaluate({"prompt_data": {"username": "ana"}}, lang=lang)
                self.assertIs(result, True)


    def test_outside_a_web_request_it_is_english(self):
        for username, allowed in (("Platform-Operator", False), ("ana", True)):
            with self.subTest(username):
                context = {"prompt_data": {"username": username}}
                result, _ = self.evaluate(context, no_http=True)
                self.assertIs(result, allowed)


class HasPassword(PolicyCase):
    policy = HAS_PASSWORD

    def ask(self, password, usable=True):
        USERS.clear()
        user = account(password=password, has_usable_password=lambda: usable)
        context = {}
        result, _ = self.evaluate(context, signed_in=Obj(is_authenticated=True, pk=user.pk))
        # The password stage needs a pending user, also when the address is opened directly.
        self.assertIs(context["pending_user"], user)
        return result

    def test_asked_only_of_an_account_with_a_password(self):
        self.assertIs(self.ask("argon2$x"), True)
        self.assertIs(self.ask("!unusable", usable=False), False)
        self.assertIs(self.ask(""), False)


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
        stored = Obj(
            pk=7, is_superuser=False, email=stored_email, attributes={}, _state=Obj(fields_cache={})
        )
        USERS.append(stored)
        checked = {"password_device": "as checked at sign-in"}
        older = Obj(pk=7, email="ana@example.org", _state=Obj(fields_cache=checked))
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
        self.assertEqual(stored._state.fields_cache, {"password_device": "as checked at sign-in"})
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
    """The only policy on the login stage (NFR-SEC-1, #883)."""

    policy = OWN_ACCOUNT

    def login(self, context, lang="en"):
        stage = Obj(name="login")
        result, plan = self.evaluate(context, stage=stage, lang=lang)
        self.assertIs(result, True)
        after = plan.bindings[0].stage
        return None if after is stage else after.deny_message

    def person(self, pk=7, **cached):
        return Obj(pk=pk, _state=Obj(fields_cache=cached))

    def test_a_link_signs_in_its_own_account_only(self):
        token = Obj(user_id=7)
        self.assertIsNone(self.login({"pending_user": self.person()}), "no link: not its business")
        self.assertIsNone(self.login({"is_restored": token, "pending_user": self.person()}))
        for context in ({"is_restored": token, "pending_user": self.person(8)}, {"is_restored": token}):
            self.assertIn("another account", self.login(context))
        self.assertIn("outra conta", self.login({"is_restored": token}, lang="pt"))

    def test_only_the_current_password_finishes(self):
        DEVICES.append(Obj(user_id=7, password="new"))
        current = self.person(password_device=Obj(password="new"))
        self.assertIsNone(self.login({"pending_user": current}))
        old = self.person(password_device=Obj(password="old"))
        for lang, words in (("en", "sign in again"), ("pt", "Inicie")):
            self.assertIn(words, self.login({"pending_user": old}, lang))

    def test_only_an_app_password_that_still_exists_finishes(self):
        APP_PASSWORDS.append(Obj(pk="aa", user_id=7, intent="app_password"))
        for pk, refused in (("aa", False), ("bb", True), (None, True)):
            with self.subTest(pk=pk):
                args = {"token": {"pk": pk}} if pk else {}
                context = {
                    "pending_user": self.person(),
                    "auth_method": "token",
                    "auth_method_args": args,
                }
                message = self.login(context)
                self.assertEqual(message is not None, refused, message)

    def test_google_and_accounts_without_a_password_are_left_alone(self):
        DEVICES.append(Obj(user_id=7, password="new"))
        self.assertIsNone(self.login({"pending_user": self.person()}), "no password was checked")
        DEVICES.clear()
        self.assertIsNone(self.login({"pending_user": self.person(password_device=None)}))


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

    def test_guard_rejects_a_page_title_that_could_change_a_gate(self):
        for target in TITLED:
            with self.subTest("unbound", target=target):
                self.assertTrue(problems(self.drop(PAGE_TITLE, target)))
        for target in ("binding-auth-identification", "binding-recovery-identification"):
            with self.subTest("skipped identification", target=target):
                self.assertTrue(problems(self.drop(ALWAYS, target)))
        code = "\n            pass\n        return False\n"
        extra = (
            "\n  - model: authentik_policies.policybinding\n    identifiers:\n"
            "      policy: !KeyOf policy-page-title\n      target: !KeyOf binding-{}\n"
            "      order: 20\n"
        )
        entry = f"policy: !KeyOf {PAGE_TITLE}\n      target: !KeyOf binding-auth-password\n"
        for name, text in (
            ("votes yes", self.text.replace(code, code.replace("False", "True"))),
            ("saves", self.text.replace(code, "\n            flow.save()" + code)),
            ("reads the plan", self.text.replace(code, "\n            flow_plan = 1" + code)),
            ("on the login stage", self.text + extra.format("auth-login")),
            ("on a form", self.text + extra.format("enrollment-prompt")),
            (
                "an error passes",
                self.text.replace(
                    entry + "      order: 20\n",
                    entry + "      order: 20\n    attrs:\n      failure_result: true\n",
                ),
            ),
        ):
            with self.subTest(name):
                self.assertNotEqual(text, self.text)
                self.assertTrue(problems(text))

    def test_guard_rejects_a_mail_subject_that_could_change_a_gate(self):
        for target in MAILS:
            with self.subTest("unbound", target=target):
                self.assertTrue(problems(self.drop(MAIL_SUBJECT, target)))
        line = '                stage.subject = portuguese if language.startswith("pt") else english\n'
        end = line + "        except Exception:\n            pass\n        return False\n"
        extra = (
            "\n  - model: authentik_policies.policybinding\n    identifiers:\n"
            "      policy: !KeyOf policy-mail-subject\n      target: !KeyOf binding-auth-login\n"
            "      order: 30\n"
        )
        for name, text in (
            ("votes yes", self.text.replace(end, end.replace("False", "True"))),
            ("saves", self.text.replace(line, line + "                stage.save()\n")),
            ("another account", self.text.replace(line, line + '                flow_plan.context["pending_user"] = user\n')),
            ("another stage", self.text.replace(line, line + "                flow_plan.bindings[0].stage = user\n")),
            ("another setting", self.text.replace(line, line + "                stage.activate_user_on_success = True\n")),
            ("on the login stage", self.text + extra),
        ):
            with self.subTest(name):
                self.assertNotEqual(text, self.text)
                self.assertTrue(problems(text))

    def test_guard_rejects_a_google_sign_in_without_a_login_stage(self):
        self.assertTrue(problems(self.drop(ALWAYS, "binding-source-authentication-login")))
        self.assertTrue(problems(self.drop(USER_TYPE, "binding-source-authentication-login")))
        self.assertTrue(problems(self.drop(USER_TYPE, "binding-auth-email-verification-write")))

    def test_guard_rejects_a_weaker_rule_for_changing_a_password(self):
        self.assertTrue(problems(self.drop(NEVER, "binding-password-change-stock-prompt")))
        for old, new in (
            ("        return False\n  # Authentik's own", "        return True\n  # Authentik's own"),
            (
                "      length_min: 12\n      error_message: Password",
                "      length_min: 8\n      error_message: Password",
            ),
            ("password-change-stock-prompt\n    state: created\n", "password-change-stock-prompt\n"),
            (
                "check_static_rules: true\n      length_min: 12\n      error_message: Password",
                "check_static_rules: false\n      length_min: 12\n      error_message: Password",
            ),
            (
                "      stage: !KeyOf stage-password-change-prompt\n      order: 0\n",
                "      stage: !KeyOf other\n      order: 0\n",
            ),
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

    def test_guard_rejects_a_weaker_password_reset(self):
        for policy, target in (
            (SIGNED_OUT, "flow-recovery"),
            (SEND, "binding-recovery-email"),
            (THROTTLE, "binding-recovery-email"),
            (ALWAYS, "binding-recovery-email"),
            (PROOF, "binding-recovery-prompt"),
            (PROOF, "binding-recovery-write"),
        ):
            with self.subTest(policy=policy, target=target):
                self.assertTrue(problems(self.drop(policy, target)))
        for old, new in (
            ("      flow_recovery: !KeyOf flow-recovery\n", ""),
            ("      recovery_flow: !KeyOf flow-recovery\n", ""),
            ("      denied_action: message\n", ""),
            ("      pretend_user_exists: true\n", "      pretend_user_exists: false\n"),
            ("      activate_user_on_success: false\n", "      activate_user_on_success: true\n"),
            ("      template: email/password_reset.html\n", "      template: email/none.html\n"),
        ):
            with self.subTest(old=old):
                self.assertEqual(self.text.count(old), 1)
                self.assertTrue(problems(self.text.replace(old, new)))
        extra = (
            "\n  - model: authentik_policies.policybinding\n    identifiers:\n"
            f"      policy: !KeyOf {ALWAYS}\n      target: !KeyOf binding-recovery-prompt\n"
            "      order: 5\n"
        )
        self.assertTrue(problems(self.text + extra))

    def test_guard_rejects_a_password_change_without_the_current_one(self):
        ident = "binding-password-change-current"
        self.assertTrue(problems(self.drop(HAS_PASSWORD, ident)))
        self.assertTrue(problems(self.drop(LOCKOUT, ident)))
        for old, new in (
            ("      order: -10\n", "      order: 5\n"),
            (
                f"binding-password-change-current\n      order: 0\n    attrs:\n"
                "      failure_result: true\n",
                "binding-password-change-current\n      order: 0\n",
            ),
            ("      backends: [authentik.core.auth.InbuiltBackend]\n", "      backends: []\n"),
        ):
            with self.subTest(old=old):
                self.assertEqual(self.text.count(old), 1)
                self.assertTrue(problems(self.text.replace(old, new)))

    def test_guard_rejects_a_portuguese_form_that_differs(self):
        for target in ("binding-enrollment-prompt", "binding-password-change-prompt"):
            with self.subTest(target=target):
                self.assertTrue(problems(self.drop(PORTUGUESE, target)))
                failure = f"{target}\n      order: 0\n    attrs:\n      failure_result: true\n"
                self.assertEqual(self.text.count(failure), 1)
                lost = self.text.replace(failure, f"{target}\n      order: 0\n")
                self.assertTrue(problems(lost))
        for old, new in (
            (
                "      length_min: 12\n      error_message: A palavra",
                "      length_min: 8\n      error_message: A palavra",
            ),
            (
                "        - !KeyOf policy-enrollment-password-pt\n"
                "        - !KeyOf policy-enrollment-reserved-username\n",
                "        - !KeyOf policy-enrollment-password-pt\n",
            ),
            ("        - !KeyOf prompt-enrollment-email-pt\n", ""),
            (
                "      name: beekeepingit-enrollment-field-email-pt\n",
                "      name: beekeepingit-enrollment-field-email-pt\n      initial_value: x\n",
            ),
            (
                "      name: beekeepingit-enrollment-field-password-pt\n",
                "      name: beekeepingit-enrollment-field-password-pt\n      sub_text: x\n",
            ),
            (
                "    id: prompt-enrollment-username-pt\n",
                "    id: prompt-enrollment-username-pt\n    state: absent\n",
            ),
            (
                "    id: stage-password-change-prompt-pt\n",
                "    id: stage-password-change-prompt-pt\n    state: absent\n",
            ),
        ):
            with self.subTest(old=old):
                self.assertEqual(self.text.count(old), 1)
                self.assertTrue(problems(self.text.replace(old, new)))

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
