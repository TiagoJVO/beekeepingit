# What people see when they sign in, sign up and sign out, and how every session is ended
# (#981, #856, #816, #980; FR-ONB-1, FR-UX-1, NFR-SEC-1). Also resetting a forgotten password
# (#883) and changing one (#947), and the page titles and mails in the reader's language.
# And two-step verification (#896, #964).
#
# Drives authentik's real views and flow executor with the blueprint applied, from `ak shell`
# against an empty, migrated database: see authentik-blueprint-order-test.sh.
import base64
import contextlib
import hashlib
import json
import os
import re
import subprocess
import sys
import time
from unittest import mock
from urllib.parse import parse_qs, quote, unquote, urlencode, urlsplit
from uuid import uuid4

from django.apps import apps
from django.core.cache import cache
from django.db.models.signals import post_save
from django.template.exceptions import TemplateDoesNotExist
from django.test import Client
from django.utils.timezone import now
from authentik.admin.models import SystemSettings
from authentik.blueprints.models import BlueprintInstance
from authentik.blueprints.v1.importer import Importer
from authentik.blueprints.v1.tasks import blueprints_find
from authentik.core.management.commands.shell import Command as Shell
from authentik.events.models import Event, EventAction
from authentik.flows.models import Flow, FlowStageBinding
from authentik.core.models import (
    AuthenticatedSession,
    Group,
    Token,
    TokenIntents,
    User,
    UserTypes,
)
from authentik.flows.models import FlowToken
from authentik.policies.models import PolicyBinding
from authentik.policies.expression.models import ExpressionPolicy
from authentik.policies.types import PolicyRequest
from authentik.providers.oauth2.models import AuthorizationCode, OAuth2Provider, RefreshToken
from authentik.sources.oauth.views.callback import OAuthCallback
from authentik.stages.authenticator.oath import totp
from authentik.stages.authenticator_static.models import (
    AuthenticatorStaticStage,
    StaticDevice,
    StaticToken,
)
from authentik.stages.authenticator_totp.models import AuthenticatorTOTPStage, TOTPDevice
from authentik.stages.authenticator_webauthn.models import (
    AuthenticatorWebAuthnStage,
    WebAuthnDevice,
)
from authentik.stages.email.models import EmailStage
from authentik.stages.password.models import PasswordDevice
from authentik.stages.prompt.models import PromptStage

OURS = "mounted/ours/beekeepingit.yaml"
AUTH = "auth.beekeepingit.local:8443"
APP = "https://app.beekeepingit.local:8443"
ADMIN = "https://admin.beekeepingit.local:8443"
EMAIL = "test.beekeeper@beekeepingit.local"
PASSWORD = "dev-password123"
LOGIN = "default-authentication-flow"
ENROLL = "beekeepingit-enrollment"
SETTINGS = "default-user-settings-flow"
RECOVERY = "beekeepingit-recovery"
CHANGE = "default-password-change"
NEW_PASSWORD = "a-brand-new-password"
SIGN_OUT_FIRST = "Sign out first"
# The field names, and our own refusals, as the app words them (#1083).
NAMES = {
    "en-GB": {
        "username": "Username",
        "email": "Email",
        "password": "Password",
        "password_repeat": "Password (repeat)",
    },
    "pt-PT": {
        "username": "Nome de utilizador",
        "email": "Email",
        "password": "Palavra-passe",
        "password_repeat": "Repetir palavra-passe",
    },
}
TOO_SHORT = {
    "en-GB": "Password must be at least 12 characters long.",
    "pt-PT": "A palavra-passe tem de ter pelo menos 12 caracteres.",
}
RESERVED = {
    "en-GB": "This username is reserved.",
    "pt-PT": "Este nome de utilizador está reservado.",
}
NOT_VALID = "no longer valid"
# The flow pages' titles. The rows hold the English ones.
TITLES = {
    "en-GB": {
        LOGIN: "Sign in",
        ENROLL: "Create your account",
        RECOVERY: "Reset your password",
        CHANGE: "Change password",
    },
    "pt-PT": {
        LOGIN: "Iniciar sessão",
        ENROLL: "Criar conta",
        RECOVERY: "Redefinir palavra-passe",
        CHANGE: "Alterar palavra-passe",
    },
}
# A folder where every captured mail is left, to look at it (authentik-blueprint-order-test.sh).
KEEP_MAILS = os.environ.get("KEEP_MAILS")
END_SESSIONS = "/blueprints/mounted/ours/authentik-end-sessions.py"
CLIENTS = {
    "pwa": ("beekeepingit-pwa", APP),
    "admin": ("beekeepingit-admin", ADMIN),
}

failed = []


def check(label, problem):
    print(("ok   " if not problem else "FAIL ") + label + (f" -- {problem}" if problem else ""))
    if problem:
        failed.append(label)


def account(name, password=PASSWORD, **fields):
    """A verified person with a password of their own."""
    user = User.objects.create(
        username=name,
        email=fields.pop("email", f"{name}@example.test"),
        name=name,
        attributes={"email_verified": True, "upn": f"upn-{name}"},
        **fields,
    )
    if password:
        PasswordDevice.set_password(user, password, signal=False)
    return user


@contextlib.contextmanager
def outbox():
    """The mail the email stage hands to the worker."""
    sent = []
    with mock.patch("authentik.stages.email.stage.send_mails", lambda _, m: sent.append(m)):
        yield sent
    keep(sent)


def keep(mails):
    for mail in mails if KEEP_MAILS else []:
        name = f"{KEEP_MAILS}/{len(os.listdir(KEEP_MAILS)):04d}"
        with open(f"{name}.html", "w", encoding="utf-8") as html:
            html.write(mail.alternatives[0][0] if mail.alternatives else "")
        with open(f"{name}.txt", "w", encoding="utf-8") as text:
            text.write(f"{mail.subject}\n\n{mail.body}")


def refusal(page):
    return str(page.get("error_message")) if page["component"] == "ak-stage-access-denied" else ""


def ask_reset(browser, name, query=""):
    """"Forgot password?": the name, then whatever the next page is."""
    page = browser.flow(RECOVERY, query)
    if page["component"] != "ak-stage-identification":
        return page
    body = {"component": page["component"], "uid_field": name}
    return browser.flow(RECOVERY, query, body)


def link_of(user):
    token = FlowToken.objects.filter(user=user, flow__slug=RECOVERY).order_by("expires").last()
    return token.key if token else None


def open_link(browser, key, query=""):
    """Open the emailed link and get past authentik's guard against mail scanners."""
    page = browser.flow(RECOVERY, "&".join(filter(None, [query, urlencode({"flow_token": key})])))
    if page["component"] == "ak-stage-consent":
        body = {"component": "ak-stage-consent", "token": page["token"]}
        page = browser.flow(RECOVERY, query, body)
    return page


def choose(browser, slug, query="", password=NEW_PASSWORD):
    body = {"component": "ak-stage-prompt", "password": password, "password_repeat": password}
    return browser.flow(slug, query, body)


def works(user, password):
    return User.objects.get(pk=user.pk).check_password(password)


def forget_authentik_limit():
    """Authentik's own 5 sends in 5 minutes per address would hide the limit of ours."""
    cache.delete_many(cache.keys("goauthentik.io/stages/email/stage/*"))


def answer(browser, slug, data):
    """One answer, without following the redirect to the next stage."""
    url = f"/api/v3/flows/executor/{slug}/?query="
    browser.http.post(url, json.dumps(data), content_type="application/json", secure=True)


def type_password(browser, password=NEW_PASSWORD):
    """The new password, stopping before it is written."""
    body = {"component": "ak-stage-prompt", "password": password, "password_repeat": password}
    answer(browser, RECOVERY, body)


def shape(page):
    """What a visitor can tell from a page."""
    return {k: v for k, v in page.items() if k not in ("flow_info", "response_errors")}


class Browser:
    def __init__(self):
        self.http = Client(HTTP_HOST=AUTH, **{"wsgi.url_scheme": "https"})

    def get(self, url, **kwargs):
        return self.http.get(url, secure=True, **kwargs)

    def flow(self, slug, query="", data=None):
        """One step of the flow executor, following its own redirects."""
        url = f"/api/v3/flows/executor/{slug}/?query={quote(query, safe='')}"
        if data is None:
            response = self.get(url)
        else:
            response = self.http.post(
                url, json.dumps(data), content_type="application/json", secure=True
            )
        while response.status_code == 302 and "/api/v3/flows/executor/" in response.url:
            response = self.get(response.url)
        if response.status_code == 302:
            return {"component": "xak-flow-redirect", "to": response.url}
        if response.get("Content-Type", "").startswith("application/json"):
            return response.json()
        return {"component": f"http {response.status_code}", "body": response.content[:200]}

    def signed_in(self):
        return self.get("/api/v3/core/users/me/").status_code == 200

    def sign_in(self, query, email=EMAIL, password=PASSWORD):
        """Answer the login flow opened with `query`. Returns where it sends the browser."""
        challenge = self.flow(LOGIN, query)
        if challenge["component"] != "ak-stage-identification":
            raise AssertionError(f"no identification stage: {challenge}")
        challenge = self.flow(LOGIN, query, {"component": challenge["component"], "uid_field": email})
        if challenge["component"] == "ak-stage-password":
            challenge = self.flow(
                LOGIN, query, {"component": challenge["component"], "password": password}
            )
        if challenge["component"] != "xak-flow-redirect":
            raise AssertionError(f"not signed in: {challenge}")
        return challenge["to"]

    def authorize(self, app):
        """The app's own sign-in: authorize with PKCE, then the code for tokens."""
        client_id, redirect_uri = CLIENTS[app]
        verifier = base64.urlsafe_b64encode(os.urandom(40)).rstrip(b"=").decode()
        challenge = base64.urlsafe_b64encode(hashlib.sha256(verifier.encode()).digest())
        url = "/application/o/authorize/?" + urlencode(
            {
                "client_id": client_id,
                "redirect_uri": redirect_uri,
                "response_type": "code",
                "scope": "openid profile email offline_access",
                "state": "s",
                "code_challenge": challenge.rstrip(b"=").decode(),
                "code_challenge_method": "S256",
            }
        )
        target = self.get(url).url
        if f"/if/flow/{LOGIN}/" in target:
            url = self.sign_in(urlsplit(target).query)
            target = self.get(url).url
        if "/if/flow/" in target:
            slug = urlsplit(target).path.split("/")[3]
            target = self.flow(slug, urlsplit(target).query)["to"]
        code = parse_qs(urlsplit(target).query)["code"][0]
        response = self.http.post(
            "/application/o/token/",
            {
                "grant_type": "authorization_code",
                "client_id": client_id,
                "redirect_uri": redirect_uri,
                "code": code,
                "code_verifier": verifier,
            },
            secure=True,
        )
        return response.json()


def refresh(app, token):
    return (
        Browser()
        .http.post(
            "/application/o/token/",
            {"grant_type": "refresh_token", "client_id": CLIENTS[app][0], "refresh_token": token},
            secure=True,
        )
        .status_code
    )


def end_session(hint, back):
    """The address both apps sign out through: the PWA application's end-session."""
    query = {"id_token_hint": hint, "post_logout_redirect_uri": back}
    return "/application/o/beekeepingit/end-session/?" + urlencode(query)


def sign_out(browser, hint, back):
    """Sign out the way the apps do (cancel, then end-session). Returns the first page shown."""
    response = browser.get("/flows/-/cancel/?" + urlencode({"next": end_session(hint, back)}))
    response = browser.get(response.url)
    if response.status_code != 302:
        return {"component": f"http {response.status_code}", "body": response.content[:200]}
    target = urlsplit(response.url)
    return browser.flow(target.path.split("/")[3], target.query)


def redirected_to(challenge, target):
    if challenge.get("component") == "xak-flow-redirect" and challenge.get("to") == target:
        return None
    return f"got {challenge.get('component')} {challenge.get('to', challenge.get('enroll_url', ''))}"


def signed_out_after_the_session_ended():
    """#981: no login page, and so no token in a "Sign up" link or a confirmation email.

    Authentik does it by itself from 2026.8: no policy of ours is left (#1003).
    """
    check(
        "session ended: no policy of ours is involved",
        "it exists"
        if ExpressionPolicy.objects.filter(name="beekeepingit-signed-out-redirect").exists()
        else None,
    )
    pwa = Browser().authorize("pwa")["id_token"]
    admin = Browser().authorize("admin")["id_token"]
    browser = Browser()
    check(
        "session ended: sign-out of the field app returns to it",
        redirected_to(sign_out(browser, pwa, CLIENTS["pwa"][1]), CLIENTS["pwa"][1]),
    )
    check(
        "session ended: then the admin app, in the same browser",
        redirected_to(sign_out(browser, admin, ADMIN), ADMIN),
    )
    # Not sticky: the next sign-in in that browser is the ordinary one.
    page = browser.flow(LOGIN, "")
    check(
        "session ended: the next sign-in page is the ordinary one",
        None if page["component"] == "ak-stage-identification" else f"{page}",
    )

    # An error page: neither the address nor the login page, which would carry the token.
    forged = pwa[:-8] + ("AAAAAAAA" if not pwa.endswith("AAAAAAAA") else "BBBBBBBB")
    refused = {
        "a forged return address": (pwa, "https://evil.example/"),
        "a refused hint": (forged, CLIENTS["pwa"][1]),
        "no hint": ("", CLIENTS["pwa"][1]),
    }
    for label, (hint, back) in refused.items():
        page = sign_out(Browser(), hint, back)
        check(
            f"{label}: an error page, no redirect and no login page",
            None if page["component"] == "http 400" else f"{page}",
        )

    browser = Browser()
    tokens = browser.authorize("pwa")
    challenge = sign_out(browser, tokens["id_token"], CLIENTS["pwa"][1])
    check(
        "session open: sign-out returns to the app",
        None if challenge.get("to", "").startswith(APP) else f"{challenge}",
    )
    check("session open: it ended", "still signed in" if browser.signed_in() else None)


def claims(token):
    body = token.split(".")[1]
    return json.loads(base64.urlsafe_b64decode(body + "=" * (-len(body) % 4)))


def token_claims():
    """No avatar in a token: authentik's own `profile` mapping would send one (NFR-SEC-1, #1003)."""
    settings = SystemSettings.objects.all()
    before = settings.get().avatars
    # An avatar that needs no network, which the stock mapping would put in `picture`.
    settings.update(avatars="attributes.avatar")
    user = User.objects.get(email=EMAIL)
    user.attributes["avatar"] = "https://example.test/avatar.png"
    user.save()
    expected = {
        "name": user.name,
        "given_name": user.name,
        "preferred_username": user.username,
        "nickname": user.username,
        "groups": sorted(group.name for group in user.groups.all()),
    }
    for app in CLIENTS:
        tokens = Browser().authorize(app)
        for kind in ("access_token", "id_token"):
            got = claims(tokens[kind])
            check(f"{app} {kind}: no picture", got.get("picture"))
            profile = {key: got.get(key) for key in expected}
            profile["groups"] = sorted(profile["groups"] or [])
            check(
                f"{app} {kind}: the profile claims",
                None if profile == expected and "family_name" not in got else f"{got}",
            )
    settings.update(avatars=before)


def reused_refresh_tokens():
    """A rotated refresh token used again ends the sign-in, on both apps' providers (#1003)."""
    providers = OAuth2Provider.objects.filter(name__startswith="beekeepingit-")
    providers.update(refresh_token_revoke_family_on_reuse=False)
    importer = Importer.from_string(BlueprintInstance(path=OURS).retrieve())
    check("reuse: ours applies", None if importer.apply() else "did not apply")
    values = sorted(providers.values_list("refresh_token_revoke_family_on_reuse", flat=True))
    check("reuse: revocation is on for both providers", None if values == [True, True] else values)

    old = Browser().authorize("pwa")["refresh_token"]
    response = Browser().http.post(
        "/application/o/token/",
        {"grant_type": "refresh_token", "client_id": CLIENTS["pwa"][0], "refresh_token": old},
        secure=True,
    )
    new = response.json()["refresh_token"]
    # Without the 30 seconds in which a retry is still answered.
    providers.update(refresh_token_reuse_grace_period="seconds=0")
    time.sleep(1)
    status = refresh("pwa", old)
    check("reuse: the spent token is refused", None if status == 400 else f"HTTP {status}")
    status = refresh("pwa", new)
    check("reuse: so is the newest one", None if status == 400 else f"HTTP {status}")
    providers.update(refresh_token_reuse_grace_period="seconds=30")


def register(browser, query, username):
    challenge = browser.flow(ENROLL, query)
    if challenge["component"] != "ak-stage-prompt":
        return f"no sign-up form: {challenge}"
    password = "a-long-throwaway-password"
    challenge = browser.flow(
        ENROLL,
        query,
        {
            "component": "ak-stage-prompt",
            "username": username,
            "email": f"{username}@example.test",
            "password": password,
            "password_repeat": password,
        },
    )
    if challenge["component"] != "ak-stage-email":
        return f"no email stage: {challenge}"
    token = FlowToken.objects.get(user__username=username)
    challenge = browser.flow(ENROLL, f"{query}&{urlencode({'flow_token': token.key})}".lstrip("&"))
    if challenge["component"] == "ak-stage-consent":  # authentik's guard against mail scanners
        body = {"component": "ak-stage-consent", "token": challenge["token"]}
        challenge = browser.flow(ENROLL, query, body)
    if challenge["component"] != "xak-flow-redirect":
        return f"the emailed link did not finish: {challenge}"
    return None if browser.signed_in() else "not signed in"


def create_account_with_an_old_login():
    """#856: the old login ends and the sign-up form shows."""
    browser = Browser()
    browser.authorize("pwa")
    check("old login: setup", None if browser.signed_in() else "not signed in")
    page = browser.flow(ENROLL, "next=%2F")
    check(
        "old login: the sign-up form shows",
        None if page["component"] == "ak-stage-prompt" else f"{page}",
    )
    check("old login: it has ended", "still signed in" if browser.signed_in() else None)
    check("old login: a new account can be made", register(browser, "next=%2F", "after-old-login"))
    check("no old login: registration works as before", register(Browser(), "", "fresh-visitor"))


def account_page():
    """#816: no username field, and a submitted one changes nothing."""
    browser = Browser()
    browser.sign_in("")
    user = User.objects.get(email=EMAIL)
    before = (user.username, user.attributes.get("upn"))
    page = browser.flow(SETTINGS)
    fields = {f["field_key"]: f for f in page.get("fields", [])}
    shown = sorted(key for key, f in fields.items() if f["type"] != "hidden")
    check(
        "account page: name, email and locale, no username",
        None if shown == ["attributes.settings.locale", "email", "name"] else f"shows {shown}",
    )
    body = {"component": "ak-stage-prompt", "name": "Renamed", "email": user.email}
    body["attributes.settings.locale"] = "pt_PT"
    result = browser.flow(SETTINGS, data={**body, "username": "chosen-by-me"})
    check(
        "account page: name and locale save",
        None if result["component"] == "xak-flow-redirect" else f"{result}",
    )
    user.refresh_from_db()
    after = (user.username, user.attributes.get("upn"))
    check("account page: username and upn unchanged", None if after == before else f"{after}")
    saved = (user.name, user.attributes.get("settings", {}).get("locale"))
    check("account page: the change is stored", None if saved == ("Renamed", "pt_PT") else f"{saved}")
    browser.flow(SETTINGS)
    result = browser.flow(SETTINGS, data={**body, "email": "other@example.test"})
    errors = str(result.get("response_errors", ""))
    check(
        "account page: an email change is still refused",
        None if "change email" in errors else f"{result}",
    )


def run_end_sessions(who="", **flags):
    """As the runbook does it: the file piped to `ak shell`."""
    with open(END_SESSIONS) as script:
        return subprocess.run(
            ["ak", "shell", "-c", script.read()],
            env={**os.environ, "END_SESSIONS_FOR": who, **flags},
            capture_output=True,
            text=True,
        )


def session_of(name, email, password=PASSWORD):
    """A browser signed in, its refresh token, and what else gets a person in."""
    user = User.objects.get(email=email)
    browser = Browser()
    browser.sign_in("", email=name, password=password)
    refresh_token = browser.authorize("pwa")["refresh_token"]
    serial = uuid4().hex[:8]
    app_password = Token.objects.create(
        identifier=f"app-password-{serial}",
        user=user,
        intent=TokenIntents.INTENT_APP_PASSWORD,
    )
    recovery = Token.objects.create(
        identifier=f"recovery-{serial}", user=user, intent=TokenIntents.INTENT_RECOVERY
    )
    return user, browser, refresh_token, app_password, recovery


def refused(label, session):
    user, browser, refresh_token, app_password, recovery = session
    check(f"{label}: the login session is over", "signed in" if browser.signed_in() else None)
    status = refresh("pwa", refresh_token)
    check(f"{label}: the old refresh token is refused", None if status == 400 else f"HTTP {status}")
    check(
        f"{label}: the app password is gone",
        "it works" if Token.objects.filter(pk=app_password.pk).exists() else None,
    )
    anonymous = Browser()
    anonymous.get(f"/recovery/use-token/{recovery.key}/")
    check(f"{label}: the recovery link is refused", "signed in" if anonymous.signed_in() else None)
    left = (
        AuthenticatedSession.objects.filter(user=user).count()
        + RefreshToken.objects.filter(user=user).count()
        + AuthorizationCode.objects.filter(user=user).count()
    )
    check(f"{label}: nothing is left", f"{left} rows" if left else None)


def late_token(user):
    """A refresh in flight saves a token just after the first pass."""
    late = []

    def save_one(_seconds):
        if not late:
            late.append(
                Token.objects.create(
                    identifier="saved-late", user=user, intent=TokenIntents.INTENT_APP_PASSWORD
                )
            )

    with open(END_SESSIONS) as script, mock.patch.object(time, "sleep", save_one):
        code = compile(script.read(), END_SESSIONS, "exec")
        with mock.patch.dict(os.environ, {"END_SESSIONS_FOR": user.username}):
            exec(code, {"__name__": "__main__"})  # noqa: S102
    check(
        "a token saved after the first pass is deleted too",
        None
        if late and not Token.objects.filter(pk=late[0].pk).exists()
        else ("it is still there" if late else "the script did not wait"),
    )


def end_every_session():
    """#980: one person, then everybody. Service and managed tokens stay."""
    if not os.path.exists(END_SESSIONS):
        check("end sessions: the script exists", "it does not")
        return
    other_email = "other-person@example.test"
    other = User.objects.create(username="other-person", email=other_email, name="Other")
    other.attributes = {"email_verified": True, "upn": "other-upn"}
    other.save()
    PasswordDevice.set_password(other, PASSWORD)
    robot = User.objects.create(username="robot", type=UserTypes.SERVICE_ACCOUNT)
    kept = [
        Token.objects.create(identifier="robot-token", user=robot, intent=TokenIntents.INTENT_API),
        Token.objects.create(
            identifier="managed-token", user=other, managed="goauthentik.io/test"
        ),
        Token.objects.create(identifier="authentik-bootstrap-token", user=other),
    ]
    one = session_of(EMAIL, EMAIL)
    two = session_of(other_email, other_email)

    for who in ("", "nobody@example.test", "test", "everybody"):
        result = run_end_sessions(who)
        check(f"end sessions: {who!r} stops", "it succeeded" if result.returncode == 0 else None)
    both = run_end_sessions(one[0].username, END_SESSIONS_EVERYBODY="yes")
    check("end sessions: a name and everybody stops", None if both.returncode else "it succeeded")

    # Somebody holds another account's email as username, or its name in other letter case.
    for held, asked in ((other_email, other_email), ("Other-Person", other.username)):
        impostor = User.objects.create(username=held, email="impostor@example.test")
        result = run_end_sessions(asked)
        check(
            f"end sessions: {asked!r} with another account holding it stops",
            "it succeeded" if result.returncode == 0 else None,
        )
        impostor.delete()
    check(
        "end sessions: nothing was deleted",
        None if one[1].signed_in() and two[1].signed_in() else "signed out",
    )

    result = run_end_sessions(one[0].username)
    print(result.stdout[-600:], result.stderr[-600:] if result.returncode else "")
    check("one person: the script succeeds", None if result.returncode == 0 else "it failed")
    matched = [str(one[0].pk), one[0].username, one[0].email]
    check(
        "one person: the script prints who it matched",
        None if all(value in result.stdout for value in matched) else result.stdout[-300:],
    )
    refused("one person", one)
    check("one person: the other stays signed in", None if two[1].signed_in() else "signed out")
    status = refresh("pwa", two[2])
    check("one person: the other's refresh token works", None if status == 200 else f"HTTP {status}")

    two = session_of(other_email, other_email)
    result = run_end_sessions(END_SESSIONS_EVERYBODY="yes")
    check("everybody: the script succeeds", None if result.returncode == 0 else result.stderr[-600:])
    refused("everybody", two)
    missing = [t.identifier for t in kept if not Token.objects.filter(pk=t.pk).exists()]
    check("everybody: service, managed and bootstrap tokens stay", f"{missing}" if missing else None)
    late_token(User.objects.get(pk=other.pk))
    tokens = Browser().authorize("pwa")
    check("everybody: people can sign in again", None if "refresh_token" in tokens else f"{tokens}")


def reset_reveals_nothing():
    """#883: every name is answered alike, and only an ordinary account is mailed."""
    known = account("reset-known")
    admin = account("reset-admin")
    Group.objects.create(name="reset-superusers", is_superuser=True).users.add(admin)
    operator = account("reset-operator")
    Group.objects.get(name="platform-operator").users.add(operator)
    disabled = account("reset-disabled", is_active=False)
    robot = account("reset-robot", type=UserTypes.SERVICE_ACCOUNT)

    with outbox() as sent:
        unknown = ask_reset(Browser(), "nobody-at-all@example.test")
        check(
            "reset: an unknown name is told the mail was sent",
            None if unknown["component"] == "ak-stage-email" and not sent else f"{unknown}",
        )
        for label, user, name in (
            ("by email", known, known.email),
            ("by username", known, known.username),
        ):
            page = ask_reset(Browser(), name)
            check(
                f"reset {label}: the same page as an unknown name",
                None if shape(page) == shape(unknown) else f"{page} vs {unknown}",
            )
        check("reset: the account is mailed", None if len(sent) == 2 else f"{len(sent)} mails")
        for user in (admin, operator, disabled, robot):
            sent.clear()
            page = ask_reset(Browser(), user.username)
            check(
                f"reset of {user.username}: the same page, and no mail or link",
                None
                if shape(page) == shape(unknown) and not sent and not link_of(user)
                else f"{page}, {len(sent)} mails, link {link_of(user)}",
            )
        # Past the mailbox limit the answer stays the same: a refusal would name the account.
        crowded = account("reset-crowded")
        pages = []
        for _ in range(7):
            forget_authentik_limit()
            pages.append(ask_reset(Browser(), crowded.email))
        links = FlowToken.objects.filter(user=crowded).count()
        check(
            "reset: a full mailbox is answered like any other",
            None if all(shape(p) == shape(unknown) for p in pages) else f"{pages[-1]}",
        )
        check("reset: and gets no more than 5 links", None if links == 5 else f"{links}")


def reset_at_the_daily_limit():
    """The environment's daily limit (#417): a reset says the mail was sent and sends nothing."""
    person = account("reset-daily-limit")
    policy = ExpressionPolicy.objects.get(name="beekeepingit-email-send-throttle")
    original = policy.expression
    # The harness renders dev, which has no limit: set one that is already reached.
    full = original.replace("MAX_ALL_PER_DAY = 0", "MAX_ALL_PER_DAY = 1")
    check("daily limit: setup", None if full != original else "no limit to set in the policy")
    Event.new(EventAction.EMAIL_SENT, to_email=["someone@example.test"], body="another").save()
    ExpressionPolicy.objects.filter(pk=policy.pk).update(expression=full)
    try:
        with outbox() as sent:
            page = ask_reset(Browser(), person.email)
        check(
            "daily limit: a reset says the mail was sent",
            None if page["component"] == "ak-stage-email" else f"{page}",
        )
        check(
            "daily limit: and sends none, with no link",
            None if not sent and not link_of(person) else f"{len(sent)} mails, {link_of(person)}",
        )
    finally:
        ExpressionPolicy.objects.filter(pk=policy.pk).update(expression=original)


def reset_mail():
    generated = account("federated-0123456789abcdef", email="generated@example.test")
    generated.name = "Maria Silva"
    generated.save()
    with outbox() as sent:
        ask_reset(Browser(), generated.email)
    both = (sent[0].alternatives[0][0], sent[0].body) if sent else ()
    check(
        "reset mail: a generated username is not shown, the name is",
        None
        if both and all("Maria Silva" in p and "federated-" not in p for p in both)
        else (sent[0].body[:200] if sent else "no mail"),
    )
    person = account("reset-mail")
    for language, words in (("en", "Reset password"), ("pt-PT", "Redefinir palavra-passe")):
        browser = Browser()
        browser.http.defaults["HTTP_ACCEPT_LANGUAGE"] = language
        with outbox() as sent:
            ask_reset(browser, person.email)
        if not sent:
            check(f"reset mail {language}", "nothing was sent")
            continue
        html, text = sent[0].alternatives[0][0], sent[0].body
        check(
            f"reset mail {language}: our design, its words and the link",
            None if "#FCAE1A" in html and words in html and "flow_token=" in html else html[:300],
        )
        leak = [p for p in (html, text) if re.search(r"authentik|\{[#%{]", p, re.I)]
        check(
            f"reset mail {language}: neither part names another product or shows template code",
            None if not leak and person.username in text and "flow_token=" in text else text[:300],
        )


def reset_password():
    """#883: the link sets the password, ends what was signed in, and leaves the person out."""
    person = account("reset-me")
    old = session_of(person.username, person.email)
    api_token = Token.objects.create(
        identifier="reset-me-api", user=person, intent=TokenIntents.INTENT_API
    )
    query = urlencode({"next": "/if/user/"})
    browser = Browser()
    with outbox() as sent:
        ask_reset(browser, person.email, query)
    check("reset: the link is mailed", None if sent and link_of(person) else "no mail")
    key = link_of(person)

    page = Browser()
    page.sign_in("", email=person.username)
    refused_page = page.flow(RECOVERY, query)
    check(
        "signed in: the reset page says to sign out first",
        None if SIGN_OUT_FIRST in refusal(refused_page) else f"{refused_page}",
    )

    page = open_link(browser, key, query)
    check(
        "reset: the link asks for the new password",
        None if page["component"] == "ak-stage-prompt" else f"{page}",
    )
    page = choose(browser, RECOVERY, query, "too-short")
    check(
        "reset: a short password is refused",
        None if "at least 12" in str(page.get("response_errors")) else f"{page}",
    )
    page = choose(browser, RECOVERY, query)
    check("reset: then back to where sign-in was asked for", redirected_to(page, "/if/user/"))
    check("reset: not signed in by it", "signed in" if browser.signed_in() else None)
    check("reset: the new password works", None if works(person, NEW_PASSWORD) else "it does not")
    check("reset: the old one does not", "it works" if works(person, PASSWORD) else None)
    refused("reset", old)
    check(
        "reset: an API token made before is gone",
        "it works" if Token.objects.filter(pk=api_token.pk).exists() else None,
    )
    page = open_link(Browser(), key)
    check(
        "reset: the link works once",
        None if page["component"] != "ak-stage-prompt" else f"{page}",
    )
    sign_in = Browser()
    sign_in.sign_in("", email=person.email, password=NEW_PASSWORD)
    check("reset: sign-in with the new password", None if sign_in.signed_in() else "refused")


def reset_without_a_password():
    """#92: an account the database runbook leaves without a password, after a leak or recreated
    after a restore, gets one by "Forgot password?"."""
    revoked = account("revoked-password")
    PasswordDevice.set_password(revoked, None)
    for label, person in (
        ("a removed password", revoked),
        ("a recreated account", account("recreated", password=None)),
    ):
        browser = Browser()
        with outbox() as sent:
            ask_reset(browser, person.email)
        check(f"reset with {label}: mailed", None if sent and link_of(person) else "no mail")
        open_link(browser, link_of(person))
        choose(browser, RECOVERY)
        check(f"reset with {label}: set", None if works(person, NEW_PASSWORD) else "not set")


def reset_refusals():
    """#883: who the link must not work for."""
    person = account("reset-signed-in")
    browser = Browser()
    browser.sign_in("", email=person.username)
    anonymous = Browser()
    with outbox():
        ask_reset(anonymous, person.email)
    page = open_link(browser, link_of(person))
    check(
        "signed in: the emailed link says to sign out first",
        None if SIGN_OUT_FIRST in refusal(page) else f"{page}",
    )
    check("signed in: the password is unchanged", None if works(person, PASSWORD) else "changed")

    # The link carries the account as it was when it was asked for.
    late = account("reset-disabled-later")
    browser = Browser()
    with outbox():
        ask_reset(browser, late.email)
    User.objects.filter(pk=late.pk).update(is_active=False)
    page = open_link(browser, link_of(late))
    check("disabled afterwards: refused", None if NOT_VALID in refusal(page) else f"{page}")
    late.refresh_from_db()
    check("disabled afterwards: still disabled", "enabled again" if late.is_active else None)
    check("disabled afterwards: password unchanged", None if works(late, PASSWORD) else "changed")

    # Disabled or made an operator while the new-password page is open.
    mid = account("reset-operator-later")
    browser = Browser()
    with outbox():
        ask_reset(browser, mid.email)
    open_link(browser, link_of(mid))
    Group.objects.get(name="platform-operator").users.add(mid)
    page = choose(browser, RECOVERY)
    check("made an operator meanwhile: refused", None if NOT_VALID in refusal(page) else f"{page}")
    check("made an operator meanwhile: unchanged", None if works(mid, PASSWORD) else "changed")

    # A later request in the same browser must not spoil an earlier link.
    for label, later in (("another account", "reset-second"), ("an unknown name", None)):
        first = account(f"reset-first-{later or 'unknown'}")
        other = account(later) if later else None
        browser = Browser()
        with outbox():
            ask_reset(browser, first.email)
            browser.http.get("/flows/-/cancel/", secure=True)
            ask_reset(browser, other.email if other else "nobody@example.test")
        check(
            f"after asking for {label}: setup",
            None if not other or link_of(other) else "the second request was not made",
        )
        page = open_link(browser, link_of(first))
        check(
            f"after asking for {label}, the earlier link still opens",
            None if page["component"] == "ak-stage-prompt" else f"{page}",
        )
        choose(browser, RECOVERY)
        check(
            f"after asking for {label}, it sets its own account's password only",
            None
            if works(first, NEW_PASSWORD) and (not other or works(other, PASSWORD))
            else "wrong account",
        )

    # If the email step were ever skipped, a typed name must not be enough.
    victim = account("reset-no-mail")
    deciding = PolicyBinding.objects.filter(
        policy__name="beekeepingit-always-run",
        target_id__in=FlowStageBinding.objects.filter(
            target__slug=RECOVERY, stage__name="beekeepingit-recovery-email"
        ).values("policybindingmodel_ptr_id"),
    )
    check("skipped mail step: setup", None if deciding.count() == 1 else f"{deciding.count()}")
    deciding.update(enabled=False)
    try:
        browser = Browser()
        page = ask_reset(browser, victim.email)
        check(
            "skipped mail step: the new password is refused",
            None if NOT_VALID in refusal(page) else f"{page}",
        )
        choose(browser, RECOVERY)
        check("skipped mail step: unchanged", None if works(victim, PASSWORD) else "changed")
    finally:
        deciding.update(enabled=True)


def registration_after_resets():
    """A reset is mailed only to a real account, so it must not count against a sign-up."""
    real = account("reset-counted")
    unverified = account("reset-unverified")
    unverified.attributes = {"upn": "upn-reset-unverified"}
    unverified.save()
    ghost = "reset-ghost@example.test"
    with outbox():
        for address in (real.email, unverified.email, ghost):
            for _ in range(5):
                forget_authentik_limit()
                ask_reset(Browser(), address)
        links = FlowToken.objects.filter(user=real).count()
        check("sign-up after resets: setup", None if links == 5 else f"{links} links")
        pages = {}
        for name, address in (("real", real.email), ("ghost", ghost)):
            forget_authentik_limit()
            browser = Browser()
            browser.flow(ENROLL)
            pages[name] = browser.flow(
                ENROLL,
                data={
                    "component": "ak-stage-prompt",
                    "username": f"after-resets-{name}",
                    "email": address,
                    "password": NEW_PASSWORD,
                    "password_repeat": NEW_PASSWORD,
                },
            )
            check(
                f"sign-up after resets for a {name} address: accepted",
                None if pages[name]["component"] == "ak-stage-email" else f"{pages[name]}",
            )
        forget_authentik_limit()
        browser = Browser()
        browser.flow(LOGIN)
        browser.flow(LOGIN, data={"component": "ak-stage-identification", "uid_field": unverified.username})
        page = browser.flow(LOGIN, data={"component": "ak-stage-password", "password": PASSWORD})
        check(
            "sign-in after resets: the verification mail is still sent",
            None if page["component"] == "ak-stage-email" else f"{page}",
        )


def other_reset(user, password):
    """Reset `user`'s password in a browser of its own."""
    browser = Browser()
    with outbox():
        ask_reset(browser, user.email)
    open_link(browser, link_of(user))
    choose(browser, RECOVERY, password=password)


def reset_write():
    """#883: what the write itself refuses, and what it leaves out."""
    # A sign-up form sent from the same browser and left there.
    person = account("reset-only-password")
    browser = Browser()
    with outbox():
        ask_reset(browser, person.email)
    key = link_of(person)
    browser.flow(ENROLL)
    answer(browser, ENROLL, {
        "component": "ak-stage-prompt",
        "username": "typed-in-sign-up",
        "email": "typed-in-sign-up@example.test",
        "password": PASSWORD,
        "password_repeat": PASSWORD,
    })
    open_link(browser, key)
    choose(browser, RECOVERY)
    person.refresh_from_db()
    got = (person.username, person.email, person.attributes.get("upn"))
    want = ("reset-only-password", "reset-only-password@example.test", "upn-reset-only-password")
    check("reset: the write changes the password only", None if got == want else f"{got}")
    check("reset: and it does change it", None if works(person, NEW_PASSWORD) else "it did not")

    # Changed after the new password was typed and before it is written.
    for label, change in (
        ("made an operator", lambda u: Group.objects.get(name="platform-operator").users.add(u)),
        ("disabled", lambda u: User.objects.filter(pk=u.pk).update(is_active=False)),
    ):
        user = account(f"reset-write-{label.split()[-1]}")
        browser = Browser()
        with outbox():
            ask_reset(browser, user.email)
        open_link(browser, link_of(user))
        app_password = Token.objects.create(
            identifier=f"write-{user.pk}", user=user, intent=TokenIntents.INTENT_APP_PASSWORD
        )
        type_password(browser)
        change(user)
        page = browser.flow(RECOVERY)
        check(f"{label} before the write: refused", None if NOT_VALID in refusal(page) else f"{page}")
        check(f"{label} before the write: unchanged", None if works(user, PASSWORD) else "changed")
        if label == "made an operator":
            check(
                f"{label} before the write: nothing ended",
                None if Token.objects.filter(pk=app_password.pk).exists() else "it was deleted",
            )

    # A link already open when the password is reset through a newer one.
    for label, stop_before_write in (("at the new password", False), ("before the write", True)):
        user = account(f"reset-open-{int(stop_before_write)}")
        browser = Browser()
        with outbox():
            ask_reset(browser, user.email)
        open_link(browser, link_of(user))
        if stop_before_write:
            type_password(browser, "the-password-from-before")
        other_reset(user, NEW_PASSWORD)
        if stop_before_write:
            page = browser.flow(RECOVERY)
        else:
            page = choose(browser, RECOVERY, password="the-password-from-before")
        check(
            f"an older open link, {label}: refused",
            None if NOT_VALID in refusal(page) else f"{page}",
        )
        check(
            f"an older open link, {label}: the newer password stays",
            None if works(user, NEW_PASSWORD) else "overwritten",
        )


def reset_with_the_page_skipped():
    """If the new-password page were skipped, a password left in the session must not be written."""
    person = account("reset-page-skipped")
    browser = Browser()
    with outbox():
        ask_reset(browser, person.email)
    key = link_of(person)
    browser.flow(ENROLL)
    form = {"component": "ak-stage-prompt", "username": "left-behind", "email": "l@example.test"}
    form["password"] = form["password_repeat"] = "a-password-left-behind"
    answer(browser, ENROLL, form)
    page_policy = PolicyBinding.objects.filter(
        target_id__in=FlowStageBinding.objects.filter(
            target__slug=RECOVERY, stage__name="beekeepingit-password-change-prompt"
        ).values("policybindingmodel_ptr_id"),
    )
    proof = page_policy.get().policy_id
    page_policy.update(policy=ExpressionPolicy.objects.get(name="beekeepingit-never-run"))
    try:
        page = open_link(browser, key)
        check("skipped password page: refused", None if NOT_VALID in refusal(page) else f"{page}")
        check("skipped password page: unchanged", None if works(person, PASSWORD) else "changed")
    finally:
        page_policy.update(policy=proof)


def old_password_left_unfinished():
    """A sign-in that passed the password, left before its last step, ends with a reset."""
    for label, reset in (("unchanged password", False), ("password reset since", True)):
        user = account(f"reset-held-{int(reset)}")
        browser = Browser()
        browser.flow(LOGIN)
        browser.flow(LOGIN, data={"component": "ak-stage-identification", "uid_field": user.username})
        answer(browser, LOGIN, {"component": "ak-stage-password", "password": PASSWORD})
        check(f"held sign-in, {label}: setup", "signed in" if browser.signed_in() else None)
        if reset:
            other_reset(user, NEW_PASSWORD)
        page = browser.flow(LOGIN)
        if reset:
            check(
                f"held sign-in, {label}: it does not sign in",
                None if not browser.signed_in() and "sign in again" in refusal(page) else f"{page}",
            )
        else:
            check(f"held sign-in, {label}: it signs in", None if browser.signed_in() else f"{page}")

    # An app password signs in on the same page, and a reset deletes it.
    for label, reset in (("kept", False), ("deleted by a reset", True)):
        user = account(f"reset-app-password-{int(reset)}")
        app_password = Token.objects.create(
            identifier=f"held-{user.pk}", user=user, intent=TokenIntents.INTENT_APP_PASSWORD
        )
        browser = Browser()
        browser.flow(LOGIN)
        browser.flow(LOGIN, data={"component": "ak-stage-identification", "uid_field": user.username})
        answer(browser, LOGIN, {"component": "ak-stage-password", "password": app_password.key})
        check(f"held app password, {label}: setup", "signed in" if browser.signed_in() else None)
        if reset:
            other_reset(user, NEW_PASSWORD)
        page = browser.flow(LOGIN)
        if reset:
            check(
                f"held app password, {label}: it does not sign in",
                None if not browser.signed_in() and "sign in again" in refusal(page) else f"{page}",
            )
        else:
            check(f"held app password, {label}: it signs in", None if browser.signed_in() else f"{page}")

    # The same after an emailed link was opened: the write has loaded the account again.
    user = account("reset-held-link")
    user.attributes = {"upn": "upn-reset-held-link"}
    user.save()
    browser = Browser()
    key = emailed_link(browser, user)
    page = browser.flow(LOGIN, urlencode({"flow_token": key}))
    check("held link: setup", None if page["component"] == "ak-stage-consent" else f"{page}")
    answer(browser, LOGIN, {"component": "ak-stage-consent", "token": page["token"]})
    for _stage in ("email", "write"):
        browser.get(f"/api/v3/flows/executor/{LOGIN}/?query=")
    check("held link: not signed in yet", "signed in" if browser.signed_in() else None)
    other_reset(user, NEW_PASSWORD)
    page = browser.flow(LOGIN)
    check(
        "held link, password reset since: it does not sign in",
        None if not browser.signed_in() and "sign in again" in refusal(page) else f"{page}",
    )


def change_password():
    """#947: the current password, for whoever has one."""
    person = account("change-me")
    browser = Browser()
    browser.sign_in("", email=person.username)
    page = browser.flow(CHANGE)
    check(
        "change: the current password is asked for",
        None if page["component"] == "ak-stage-password" else f"{page}",
    )
    choose(browser, CHANGE)
    check("change: not without it", None if works(person, PASSWORD) else "changed")
    browser.flow(CHANGE)
    page = browser.flow(CHANGE, data={"component": "ak-stage-password", "password": "not-it-at-all"})
    check(
        "change: a wrong one is refused",
        None if page["component"] == "ak-stage-password" else f"{page}",
    )
    page = browser.flow(CHANGE, data={"component": "ak-stage-password", "password": PASSWORD})
    check(
        "change: the right one leads to the new password",
        None if page["component"] == "ak-stage-prompt" else f"{page}",
    )
    page = choose(browser, CHANGE)
    check(
        "change: and it is changed",
        None
        if page["component"] == "xak-flow-redirect" and works(person, NEW_PASSWORD)
        else f"{page}",
    )

    guessed = account("change-guessed")
    browser = Browser()
    browser.sign_in("", email=guessed.username)
    wrong = {"component": "ak-stage-password", "password": "not-it-at-all"}
    pages = []
    for _ in range(11):
        browser.flow(CHANGE)
        pages.append(browser.flow(CHANGE, data=wrong))
    check(
        "change: the first 10 wrong passwords are not locked",
        None if not any("Too many failed" in refusal(p) for p in pages[:10]) else f"{pages[:10]}",
    )
    check(
        "change: the 11th is",
        None if "Too many failed" in refusal(pages[10]) else f"{pages[10]}",
    )

    for label, strip in (
        ("an unusable password", lambda u: PasswordDevice.set_unusable_password(u)),
        ("no password at all", lambda u: PasswordDevice.objects.filter(user=u).delete()),
    ):
        google = account(f"federated-{label.split()[0]}")
        browser = Browser()
        browser.sign_in("", email=google.username)
        strip(google)
        page = browser.flow(CHANGE)
        check(
            f"change with {label}: straight to the new password",
            None if page["component"] == "ak-stage-prompt" else f"{page}",
        )
        choose(browser, CHANGE)
        check(f"change with {label}: set", None if works(google, NEW_PASSWORD) else "not set")

    page = Browser().flow(CHANGE)
    check(
        "change: nothing for a visitor who is not signed in",
        None if page["component"] == "ak-stage-access-denied" else f"{page}",
    )


def speaking(language):
    browser = Browser()
    browser.http.defaults["HTTP_ACCEPT_LANGUAGE"] = language
    return browser


def misnamed(page, language):
    """Every field of the page, by label and placeholder, in that language."""
    fields = page.get("fields", [])
    shown = {f["field_key"]: (f["label"], f["placeholder"]) for f in fields}
    words = {key: (NAMES[language].get(key),) * 2 for key in shown}
    return None if shown and shown == words else f"{page}"


def refused_with(page, *messages):
    errors = str(page.get("response_errors"))
    return None if all(message in errors for message in messages) else f"{page}"


def sign_up(browser, username, password):
    body = {"component": "ak-stage-prompt", "username": username}
    body["email"] = f"{username.lower()}@example.test"
    body["password"] = body["password_repeat"] = password
    return browser.flow(ENROLL, "", body)


def new_password_pages(name, language):
    """The reset page, from its emailed link, and the change-password page."""
    person = account(f"{name}-reset")
    browser = speaking(language)
    with outbox():
        ask_reset(browser, person.email)
    yield "reset", RECOVERY, browser, open_link(browser, link_of(person)), person
    person = account(f"{name}-change")
    browser = speaking(language)
    browser.sign_in("", email=person.username)
    browser.flow(CHANGE)
    page = browser.flow(CHANGE, data={"component": "ak-stage-password", "password": PASSWORD})
    yield "change", CHANGE, browser, page, person


def field_names_by_language():
    """#1083: the same pages and the same rules, with the fields named in the browser's language."""
    for language in NAMES:
        forget_authentik_limit()
        browser = speaking(language)
        page = browser.flow(ENROLL)
        check(f"{language} sign-up: field names", misnamed(page, language))
        page = sign_up(browser, "Platform-Operator", "abcdefghijk")
        check(
            f"{language} sign-up: 11 characters and a reserved name are refused",
            refused_with(page, TOO_SHORT[language], RESERVED[language]),
        )
        page = sign_up(browser, f"named-{language}", "abcdefghijkl")
        check(
            f"{language} sign-up: 12 characters are enough",
            None if page["component"] == "ak-stage-email" else f"{page}",
        )
        for label, slug, browser, page, person in new_password_pages(language, language):
            check(f"{language} {label}: field names", misnamed(page, language))
            page = choose(browser, slug, password="abcdefghijk")
            check(
                f"{language} {label}: 11 characters are refused",
                refused_with(page, TOO_SHORT[language]),
            )
            choose(browser, slug, password="abcdefghijkl")
            check(
                f"{language} {label}: 12 characters are set",
                None if works(person, "abcdefghijkl") else "not set",
            )


def the_language_changes_on_an_open_form():
    """The language picker reloads the flow: the saved form must follow, both ways."""

    def switched(label, slug, browser, page):
        check(f"language change, {label}: Portuguese first", misnamed(page, "pt-PT"))
        for language in ("en-GB", "pt-PT"):
            browser.http.defaults["HTTP_ACCEPT_LANGUAGE"] = language
            check(f"language change, {label}: then {language}", misnamed(browser.flow(slug), language))

    forget_authentik_limit()
    browser = speaking("pt-PT")
    switched("sign-up", ENROLL, browser, browser.flow(ENROLL))
    for label, slug, browser, page, _person in new_password_pages("switch", "pt-PT"):
        switched(label, slug, browser, page)


def the_language_choice_fails():
    """An error in it gives the English page, with its rules, and never skips the step."""
    names = ["beekeepingit-enrollment-prompt-pt", "beekeepingit-password-change-prompt-pt"]
    found = sum(PromptStage.objects.filter(name=n).update(name=f"{n}-gone") for n in names)
    check("language error: setup", None if found == 2 else f"{found} Portuguese stages")
    try:
        forget_authentik_limit()
        browser = speaking("pt-PT")
        check("language error, sign-up: English", misnamed(browser.flow(ENROLL), "en-GB"))
        page = sign_up(browser, "nobody-yet", "abcdefghijk")
        check("language error, sign-up: the rule holds", refused_with(page, TOO_SHORT["en-GB"]))
        for label, slug, browser, page, person in new_password_pages("error", "pt-PT"):
            check(f"language error, {label}: English", misnamed(page, "en-GB"))
            page = choose(browser, slug, password="abcdefghijk")
            check(
                f"language error, {label}: the rule holds",
                refused_with(page, TOO_SHORT["en-GB"]),
            )
            check(
                f"language error, {label}: the password stays",
                None if works(person, PASSWORD) else "changed",
            )
    finally:
        for n in names:
            PromptStage.objects.filter(name=f"{n}-gone").update(name=n)


def verification_writes_only_what_it_proved():
    """The emailed link marks its own account verified and changes nothing else (NFR-SEC-1)."""
    user = User.objects.create(username="not-verified", email="not-verified@example.test")
    user.save()
    PasswordDevice.set_password(user, PASSWORD)
    browser = Browser()
    browser.flow(LOGIN, "")
    browser.flow(LOGIN, "", {"component": "ak-stage-identification", "uid_field": user.email})
    page = browser.flow(LOGIN, "", {"component": "ak-stage-password", "password": PASSWORD})
    check("verification: setup", None if page["component"] == "ak-stage-email" else f"{page}")
    token = FlowToken.objects.get(user=user)

    # A sign-up form sent from the same browser and left there.
    browser.flow(ENROLL, "")
    form = {
        "component": "ak-stage-prompt",
        "username": "typed-elsewhere",
        "email": "typed-elsewhere@example.test",
        "password": "a-long-throwaway-password",
        "password_repeat": "a-long-throwaway-password",
    }
    url = f"/api/v3/flows/executor/{ENROLL}/?query="
    browser.http.post(url, json.dumps(form), content_type="application/json", secure=True)

    page = browser.flow(LOGIN, urlencode({"flow_token": token.key}))
    if page["component"] == "ak-stage-consent":
        body = {"component": "ak-stage-consent", "token": page["token"]}
        browser.flow(LOGIN, "", body)
    user.refresh_from_db()
    check(
        "verification: the link verifies its account",
        None if user.attributes.get("email_verified") is True else f"{user.attributes}",
    )
    got = (user.username, user.email, user.attributes.get("known_emails"))
    want = ("not-verified", "not-verified@example.test", ["not-verified@example.test"])
    check("verification: and writes nothing else", None if got == want else f"{got}")
    check(
        "verification: the password is unchanged",
        None if user.check_password(PASSWORD) else "changed",
    )


def person(name, verified=True):
    user = User.objects.create(username=name, email=f"{name}@example.test")
    user.attributes = {"upn": f"upn-{name}", **({"email_verified": True} if verified else {})}
    user.save()
    PasswordDevice.set_password(user, PASSWORD)
    return user


def left_at_password(browser, user):
    """A sign-in for `user`, left at the password step."""
    browser.http.get("/flows/-/cancel/", secure=True)
    browser.flow(LOGIN, "")
    browser.flow(LOGIN, "", {"component": "ak-stage-identification", "uid_field": user.username})


def emailed_link(browser, user, password=PASSWORD):
    """A sign-in by an unverified `user` mails a link; returns its key."""
    left_at_password(browser, user)
    page = browser.flow(LOGIN, "", {"component": "ak-stage-password", "password": password})
    if page["component"] != "ak-stage-email":
        raise AssertionError(f"no email stage: {page}")
    return FlowToken.objects.filter(user=user).order_by("expires").last().key


def follow(browser, slug, key):
    page = browser.flow(slug, urlencode({"flow_token": key}))
    if page["component"] == "ak-stage-consent":
        body = {"component": "ak-stage-consent", "token": page["token"]}
        page = browser.flow(slug, "", body)
    return page


def signed_in_as(browser):
    response = browser.get("/api/v3/core/users/me/")
    return response.json()["user"]["username"] if response.status_code == 200 else None


def a_link_signs_in_only_its_own_account():
    """An emailed link never gives a session for another account (NFR-SEC-1)."""
    verified = person("other-verified")
    superuser = person("other-superuser")
    Group.objects.create(name="link-superusers", is_superuser=True).users.add(superuser)
    for number, other in enumerate((verified, superuser)):
        mine = person(f"link-owner-{number}", verified=False)
        browser = Browser()
        key = emailed_link(browser, mine)
        left_at_password(browser, other)
        page = follow(browser, LOGIN, key)
        who = signed_in_as(browser)
        check(
            f"sign-in link, with {other.username} pending: no session for them",
            None if who != other.username else f"signed in as {who}",
        )
        check(
            f"sign-in link, with {other.username} pending: refused",
            None if page["component"] == "ak-stage-access-denied" and not who else f"{page}",
        )

    browser = Browser()
    browser.flow(ENROLL, "")
    form = {"component": "ak-stage-prompt", "username": "link-signup", "email": "s@example.test"}
    form["password"] = form["password_repeat"] = "a-long-throwaway-password"
    browser.flow(ENROLL, "", form)
    key = FlowToken.objects.get(user__username="link-signup").key
    left_at_password(browser, verified)
    follow(browser, ENROLL, key)
    who = signed_in_as(browser)
    check("sign-up link with another account pending: no session", f"{who}" if who else None)

    # Its own pending sign-in does not get in the way.
    mine = person("link-own", verified=False)
    browser = Browser()
    key = emailed_link(browser, mine)
    follow(browser, LOGIN, key)
    check("sign-in link: signs its own account in", None if signed_in_as(browser) == mine.username else "no")


def an_older_copy_of_the_account_is_not_written():
    """The verification write starts from the account as it is now (NFR-SEC-1)."""
    user = person("changed-since", verified=False)
    old = Browser()
    left_at_password(old, user)
    user.email = "changed-since.new@example.test"
    user.save()
    PasswordDevice.set_password(user, PASSWORD + "-new")
    key = emailed_link(Browser(), user, PASSWORD + "-new")
    follow(old, LOGIN, key)
    user = User.objects.get(pk=user.pk)
    check(
        "older copy: the email stays the current one",
        None if user.email == "changed-since.new@example.test" else user.email,
    )
    check(
        "older copy: the password stays the current one",
        None if user.check_password(PASSWORD + "-new") else "the old one is back",
    )
    known = user.attributes.get("known_emails")
    check(
        "older copy: the current address is the verified one",
        None if known == ["changed-since.new@example.test"] else f"{known}",
    )

    # A link sent to an address the account no longer has proves nothing about the new one.
    user = person("moved-since", verified=False)
    browser = Browser()
    key = emailed_link(browser, user)
    User.objects.filter(pk=user.pk).update(email="moved-since.new@example.test")
    follow(browser, LOGIN, key)
    user = User.objects.get(pk=user.pk)
    check(
        "address changed after the link: not marked verified",
        None if user.attributes.get("email_verified") is not True else f"{user.attributes}",
    )
    check(
        "address changed after the link: the new address stays",
        None if user.email == "moved-since.new@example.test" else user.email,
    )


def title_of(page):
    return page.get("flow_info", {}).get("title")


def titled(label, language, slug, page, component):
    got = (page.get("component"), title_of(page))
    want = (component, TITLES[language][slug])
    check(f"{language} title, {label}", None if got == want else f"{got}, want {want}")


def with_device(name):
    """An account that signs in with a code, and one code for it."""
    user = account(name)
    device = StaticDevice.objects.create(user=user, name="codes", confirmed=True)
    code = uuid4().hex[:12]
    StaticToken.objects.create(device=device, token=code)
    return user, code


def walk_sign_in(name, language="pt-PT"):
    """Name, a wrong password, the right one, a wrong code, the right one: each page met."""
    user, code = with_device(name)
    browser = speaking(language)
    pages = [browser.flow(LOGIN)]
    for component, field, value in (
        ("ak-stage-identification", "uid_field", user.username),
        ("ak-stage-password", "password", "not-the-password"),
        ("ak-stage-password", "password", PASSWORD),
        ("ak-stage-authenticator-validate", "code", "000000000000"),
        ("ak-stage-authenticator-validate", "code", code),
    ):
        if value == code:
            time.sleep(2)  # the device refuses a code right after a wrong one
        pages.append(browser.flow(LOGIN, data={"component": component, field: value}))
    return [p["component"] for p in pages], browser.signed_in(), [title_of(p) for p in pages[:-1]]


def page_titles_by_language():
    """Every flow page is titled in the reader's language, and nothing is stored."""
    for language in TITLES:
        forget_authentik_limit()
        name = f"titles-{language}"

        browser = speaking(language)
        page = browser.flow(ENROLL)
        titled("sign-up", language, ENROLL, page, "ak-stage-prompt")
        page = sign_up(browser, f"{name}-new", "abcdefghijkl")
        titled("sign-up, check your email", language, ENROLL, page, "ak-stage-email")

        person = account(f"{name}-reset")
        browser = speaking(language)
        page = browser.flow(RECOVERY)
        titled("reset, the name", language, RECOVERY, page, "ak-stage-identification")
        with outbox():
            page = ask_reset(browser, person.email)
        titled("reset, check your email", language, RECOVERY, page, "ak-stage-email")
        page = open_link(browser, link_of(person))
        titled("reset, the new password", language, RECOVERY, page, "ak-stage-prompt")

        person = account(f"{name}-change")
        browser = speaking(language)
        browser.sign_in("", email=person.username)
        page = browser.flow(CHANGE)
        titled("change, the current one", language, CHANGE, page, "ak-stage-password")
        data = {"component": "ak-stage-password", "password": PASSWORD}
        page = browser.flow(CHANGE, data=data)
        titled("change, the new one", language, CHANGE, page, "ak-stage-prompt")

        unverified = account(f"{name}-unverified")
        unverified.attributes = {"upn": f"upn-{name}-unverified"}
        unverified.save()
        browser = speaking(language)
        browser.flow(LOGIN)
        identify = {"component": "ak-stage-identification", "uid_field": unverified.username}
        browser.flow(LOGIN, data=identify)
        with outbox():
            page = browser.flow(LOGIN, data=data)
        titled("sign-in, check your email", language, LOGIN, page, "ak-stage-email")

        components, signed_in, titles = walk_sign_in(f"{name}-code", language)
        want = [
            "ak-stage-identification",
            "ak-stage-password",
            "ak-stage-password",
            "ak-stage-authenticator-validate",
            "ak-stage-authenticator-validate",
            "xak-flow-redirect",
        ]
        check(
            f"{language} sign-in with a code: every step is asked, and it signs in",
            None if components == want and signed_in else f"{components}, {signed_in}",
        )
        check(
            f"{language} title, sign-in pages",
            None if set(titles) == {TITLES[language][LOGIN]} else f"{titles}",
        )

    browser = speaking("pt-PT")
    check("title: Portuguese first", None if title_of(browser.flow(LOGIN)) == "Iniciar sessão" else "no")
    browser.http.defaults["HTTP_ACCEPT_LANGUAGE"] = "en-GB"
    page = browser.flow(LOGIN)
    check("title: then English on the same flow", None if title_of(page) == "Sign in" else f"{page}")

    stored = dict(Flow.objects.filter(slug__in=TITLES["en-GB"]).values_list("slug", "title"))
    check("titles: the rows keep the English ones", None if stored == TITLES["en-GB"] else f"{stored}")


def the_title_policy_decides_nothing():
    """The same sign-in, as shipped and with the title policy failing: the same pages and end."""
    policy = ExpressionPolicy.objects.get(name="beekeepingit-page-title")
    original = policy.expression
    shipped = walk_sign_in("gates-shipped")
    ExpressionPolicy.objects.filter(pk=policy.pk).update(expression="raise ValueError('broken')")
    try:
        broken = walk_sign_in("gates-broken")
    finally:
        ExpressionPolicy.objects.filter(pk=policy.pk).update(expression=original)
    check(
        "title policy failing: the same pages in the same order, and the same end",
        None if broken[:2] == shipped[:2] and shipped[1] else f"{shipped[:2]} vs {broken[:2]}",
    )
    check(
        "title policy failing: the titles are English",
        None if set(broken[2]) == {TITLES["en-GB"][LOGIN]} else f"{broken[2]}",
    )


def our_mail(label, language, sent, words):
    """One mail: our frame and words in both parts, and no other name or template code.

    `words`: the subject, the heading, the button and a phrase of the text part.
    """
    if len(sent) != 1:
        check(f"{label} {language}", f"{len(sent)} mails")
        return None
    html, text = sent[0].alternatives[0][0], sent[0].body
    subject, heading, button, in_text = words
    check(
        f"{label} {language}: subject, frame, language and words",
        None
        if str(sent[0].subject) == subject
        and f'<html lang="{language}" dir="ltr">' in html
        and "/brand/email-logo.png" in html
        and "prefers-color-scheme: dark" in html
        and heading in html
        and button in html
        and in_text in text
        else f"{sent[0].subject!r} {text[:200]!r} {html[:200]!r}",
    )
    leak = [p for p in (html, text) if re.search(r"authentik|\{[#%{]|__APP_ORIGIN__", p, re.I)]
    check(
        f"{label} {language}: neither part names another product or shows template code",
        None if not leak else leak[0][:300],
    )
    links = re.findall(r"^https?://\S+$", text, re.M)
    check(
        f"{label} {language}: the text part has the link on its own line, unescaped",
        None if len(links) == 1 and "&amp;" not in text else text[:400],
    )
    return urlsplit(links[0]) if len(links) == 1 else None


def mails_by_language():
    """Confirmation and reset: the link taken from the text part opens its flow."""
    words = {
        "en-GB": (
            (
                "Account Confirmation",
                "Confirm your email address",
                "Confirm email address",
                "confirm that this email address is yours",
            ),
            ("Password Reset", "Reset your password", "Reset password", "choose a new password"),
        ),
        "pt-PT": (
            (
                "Confirmação de Conta",
                "Confirme o seu endereço de email",
                "Confirmar endereço de email",
                "confirme que este endereço de email é seu",
            ),
            (
                "Redefinição de Palavra-Passe",
                "Redefinir palavra-passe",
                "Redefinir palavra-passe",
                "escolher uma nova palavra-passe",
            ),
        ),
    }
    query = urlencode({"next": "/if/user/"})
    # What Authentik's own page asks for in a Portuguese browser: it has no European Portuguese.
    for asked, language in (("en-GB", "en-GB"), ("pt-PT", "pt-PT"), ("pt-BR", "pt-PT")):
        confirmation, reset = words[language]
        forget_authentik_limit()
        person = account(f"d'avila-{asked}", email=f"avila-{asked}@example.test")
        browser = speaking(asked)
        with outbox() as sent:
            ask_reset(browser, person.email, query)
        link = our_mail("reset mail", language, sent, reset)
        check(
            f"reset mail {language}: a name with an apostrophe arrives intact",
            None if sent and person.username in sent[0].body else "changed",
        )
        if link:
            page = follow(browser, RECOVERY, parse_qs(link.query)["flow_token"][0])
            check(
                f"reset mail {language}: the link of the text part opens the new password",
                None if page["component"] == "ak-stage-prompt" else f"{page}",
            )

        browser = speaking(asked)
        browser.flow(ENROLL, query)
        form = {"component": "ak-stage-prompt", "username": f"confirm-{asked}"}
        form["email"] = f"confirm-{asked}@example.test"
        form["password"] = form["password_repeat"] = "a-long-throwaway-password"
        with outbox() as sent:
            browser.flow(ENROLL, query, form)
        link = our_mail("confirmation mail", language, sent, confirmation)
        if link:
            follow(browser, ENROLL, parse_qs(link.query)["flow_token"][0])
            check(
                f"confirmation mail {language}: the link of the text part signs in",
                None if browser.signed_in() else "not signed in",
            )


def mail_follows_the_saved_language():
    """The subject follows the saved language, like the body, and a resend after a change of it."""
    forget_authentik_limit()
    person = account("saved-language")
    person.attributes["settings"] = {"locale": "pt-BR"}
    person.save()
    browser = speaking("en-GB")
    with outbox() as sent:
        ask_reset(browser, person.email)
        person.attributes["settings"] = {"locale": "en"}
        person.save()
        browser = speaking("pt-BR")
        ask_reset(browser, person.email)
    got = [str(mail.subject) for mail in sent]
    want = ["Redefinição de Palavra-Passe", "Password Reset"]
    check("mail subject: the saved language wins", None if got == want else f"{got}")

    person = account("resend-language")
    browser = speaking("pt-BR")
    with outbox() as sent:
        ask_reset(browser, person.email)
        browser.http.defaults["HTTP_ACCEPT_LANGUAGE"] = "en-GB"
        browser.flow(RECOVERY, data={"component": "ak-stage-email"})
    got = [str(mail.subject) for mail in sent]
    check("mail subject: a resend follows the new language", None if got == want else f"{got}")

    names = ("beekeepingit-email-verification", "beekeepingit-recovery-email")
    stored = sorted(EmailStage.objects.filter(name__in=names).values_list("subject", flat=True))
    check(
        "mail subject: the rows keep the English ones",
        None if stored == ["Account Confirmation", "Password Reset"] else f"{stored}",
    )


def server_texts_are_european():
    """Authentik's own refusals, in the words of its `pt_PT` catalogue and not of `pt_BR`."""
    forget_authentik_limit()
    person = account("european-texts")
    browser = speaking("pt-BR")
    browser.flow(LOGIN)
    browser.flow(LOGIN, data={"component": "ak-stage-identification", "uid_field": person.username})
    page = browser.flow(LOGIN, data={"component": "ak-stage-password", "password": "wrong"})
    check("pt-BR asked: a wrong password", refused_with(page, "Palavra-passe inválida"))

    mismatch = "As palavras-passe não correspondem."
    different = {"component": "ak-stage-prompt", "password": "abcdefghijkl"}
    different["password_repeat"] = "abcdefghijkm"
    for name, slug, browser, _, _ in new_password_pages("european", "pt-BR"):
        page = browser.flow(slug, data=different)
        check(f"pt-BR asked: two different passwords, {name}", refused_with(page, mismatch))
    browser = speaking("pt-BR")
    browser.flow(ENROLL)
    form = different | {"username": "european-new", "email": "european-new@example.test"}
    page = browser.flow(ENROLL, data=form)
    check("pt-BR asked: two different passwords, sign-up", refused_with(page, mismatch))

    # The same process answers the next person in their own language.
    browser = speaking("en-GB")
    browser.flow(LOGIN)
    browser.flow(LOGIN, data={"component": "ak-stage-identification", "uid_field": person.username})
    page = browser.flow(LOGIN, data={"component": "ak-stage-password", "password": "wrong"})
    check("then an English browser: a wrong password", refused_with(page, "Invalid password"))


def linked_method_mail():
    """#1084: framed, and the plain words still go out if the design cannot be rendered."""
    policy = ExpressionPolicy.objects.get(name="beekeepingit-source-linked-mail")

    def run(name):
        user = account(name)
        event = Event(
            action=EventAction.SOURCE_LINKED,
            user={"pk": user.pk},
            context={"source": {"name": "Google"}, "http_request": {"path": "/api/v3/flows/executor/x/"}},
            created=now(),
        )
        request = PolicyRequest(user)
        request.context = {"event": event}
        sent = []
        with mock.patch("authentik.stages.email.tasks.send_mails", lambda _, m: sent.append(m)):
            policy.passes(request)
        keep(sent)
        return sent, event.created.strftime("%Y-%m-%d %H:%M UTC")

    framed, when = run("linked-framed")
    sentences = (f"Google was linked on {when}.", f"Google foi associado em {when}.")
    html = framed[0].alternatives[0][0] if framed and framed[0].alternatives else ""
    check(
        "linked mail: one, in our frame, with both sentences",
        None
        if len(framed) == 1
        and "/brand/email-logo.png" in html
        and all(s in html and s in framed[0].body for s in sentences)
        and not re.search(r"authentik|\{[#%{]|__APP_ORIGIN__", html + framed[0].body, re.I)
        else f"{len(framed)} mails: {html[:300]!r}",
    )
    missing = mock.patch(
        "authentik.stages.email.utils.render_to_string",
        side_effect=TemplateDoesNotExist("email/source_linked.html"),
    )
    with missing:
        plain, when_plain = run("linked-plain")
    check(
        "linked mail without its design: one plain mail",
        None if len(plain) == 1 and not plain[0].alternatives else f"{len(plain)} mails",
    )
    same = framed and plain and framed[0].body.strip().replace(when, when_plain) == plain[0].body
    check(
        "linked mail: the text part holds the same words as the plain mail",
        None if same else f"{[m.body for m in framed + plain]}",
    )


def dark_theme():
    """#1082: the brand asks for the dark theme in the form authentik reads."""
    brand = Browser().get("/api/v3/core/brands/current/").json()
    check(
        "the sign-in pages are dark whatever the device asks",
        None if brand["ui_theme"] == "dark" else brand["ui_theme"],
    )


# === Two-step verification (#896, #964, NFR-SEC-1) ==============================================
#
# Both ways in, by password and through Google (the stand-in source, its upstream answers
# replaced). "Operator" is a member of `platform-operator`.

GOOGLE = "beekeepingit-source-authentication"
TOTP_SETUP = "default-authenticator-totp-setup"
WEBAUTHN_SETUP = "default-authenticator-webauthn-setup"
STATIC_SETUP = "default-authenticator-static-setup"
SETUP_STAGES = {
    TOTP_SETUP: AuthenticatorTOTPStage,
    WEBAUTHN_SETUP: AuthenticatorWebAuthnStage,
    STATIC_SETUP: AuthenticatorStaticStage,
}
CODE_PAGE = "ak-stage-authenticator-validate"
APP_PAGE = "ak-stage-authenticator-totp"
CODES_PAGE = "ak-stage-authenticator-static"
SIGNED_IN = "xak-flow-redirect"
NEEDS_TWO_STEPS = "needs two-step verification"
SETUP_TITLES = {"en-GB": "Two-step verification", "pt-PT": "Verificação em dois passos"}


def operator(name):
    user = account(name)
    user.groups.add(Group.objects.get(name="platform-operator"))
    return user


def with_app(user):
    return TOTPDevice.objects.create(user=user, name="app", confirmed=True)


def with_codes(user, count=2):
    device = StaticDevice.objects.create(user=user, name="codes", confirmed=True)
    codes = [uuid4().hex[:12] for _ in range(count)]
    for code in codes:
        StaticToken.objects.create(device=device, token=code)
    return codes


def with_passkey(user):
    return WebAuthnDevice.objects.create(
        user=user,
        name="passkey",
        public_key="cGs",
        credential_id=uuid4().hex,
        sign_count=0,
        rp_id="auth.beekeepingit.local",
        confirmed=True,
    )


def app_code(device):
    """A code the app would show now. Forgets the last one used, so one can be typed at once."""
    TOTPDevice.objects.filter(pk=device.pk).update(last_t=-1)
    return f"{totp(device.bin_key):06d}"


def secret_of(page):
    secret = parse_qs(urlsplit(page["config_url"]).query)["secret"][0]
    return base64.b32decode(secret + "=" * (-len(secret) % 8))


def apps_of(user):
    return TOTPDevice.objects.filter(user=user, confirmed=True).count()


def codes_of(user):
    return StaticToken.objects.filter(device__user=user, device__confirmed=True).count()


def by_password(browser, user, password=PASSWORD):
    """Name and password; returns the page that follows."""
    browser.flow(LOGIN)
    page = browser.flow(LOGIN, data={"component": "ak-stage-identification", "uid_field": user.username})
    if page["component"] == "ak-stage-password":
        page = browser.flow(LOGIN, data={"component": "ak-stage-password", "password": password})
    return page


def back_from_google(browser, sub, email, slug):
    """The upstream sign-in answers with `email`; authentik sends the browser to flow `slug`."""
    info = {
        "sub": sub,
        "email": email,
        "email_verified": True,
        "name": "Somebody",
        "preferred_username": "upstream",
    }

    class Upstream:
        def get_access_token(self, **_):
            return {"access_token": "token"}

        def get_profile_info(self, _token):
            return info

    with mock.patch.object(OAuthCallback, "get_client", lambda *_, **__: Upstream()):
        response = browser.get("/source/oauth/callback/federation-stub/")
    if response.status_code != 302 or f"/if/flow/{slug}/" not in response.url:
        raise AssertionError(f"no {slug}: {response.status_code} {response.get('Location')}")


def by_google(browser, user, follow_on=True):
    """Back from the upstream sign-in with `user`'s address; returns the page that follows."""
    user.refresh_from_db()
    user.attributes.setdefault("known_emails", [user.email])
    user.save()
    back_from_google(browser, f"sub-{user.pk}", user.email, GOOGLE)
    return browser.flow(GOOGLE) if follow_on else None


def one_step(browser, slug):
    """One stage of the flow, without following the redirect to the next."""
    browser.http.get(f"/api/v3/flows/executor/{slug}/?query=", secure=True)


PATHS = (("password", LOGIN, by_password), ("Google", GOOGLE, by_google))


def type_code(browser, slug, code):
    return browser.flow(slug, data={"component": CODE_PAGE, "code": code})


def confirm_app(browser, slug, key):
    return browser.flow(slug, data={"component": APP_PAGE, "code": f"{totp(key):06d}"})


def keep_codes(browser, slug):
    return browser.flow(slug, data={"component": CODES_PAGE})


def offered(page):
    return sorted(c["device_class"] for c in page.get("device_challenges", []))


def is_page(label, page, component):
    check(label, None if page["component"] == component else f"{page}")


def not_in(label, browser):
    check(f"{label}: no session", "signed in" if browser.signed_in() else None)


def is_in(label, browser):
    check(f"{label}: signed in", None if browser.signed_in() else "not signed in")


def configure(browser, slug):
    """"Enrol" on the account page: authentik plans the set-up flow for the signed-in person."""
    stage = SETUP_STAGES[slug].objects.get(name=slug)
    response = browser.get(f"/flows/-/configure/{stage.pk}/")
    if response.status_code != 302:
        raise AssertionError(f"configure: {response.status_code}")
    return browser.flow(slug)


def two_step_is_asked_of_whoever_has_it():
    """#896: nothing changes without a device; with one, both ways in ask for it."""
    for how, slug, start in PATHS:
        browser = Browser()
        start(browser, account(f"none-{how}"))
        is_in(f"{how}, no device", browser)

        user = account(f"app-{how}")
        device = with_app(user)
        browser = Browser()
        page = start(browser, user)
        is_page(f"{how}, with an app: the code is asked for", page, CODE_PAGE)
        not_in(f"{how}, with an app, before the code", browser)
        wrong = f"{(int(app_code(device)) + 500000) % 1000000:06d}"
        page = type_code(browser, slug, wrong)
        is_page(f"{how}, a wrong code: asked again", page, CODE_PAGE)
        not_in(f"{how}, a wrong code", browser)
        time.sleep(2)  # the device refuses a code right after a wrong one
        page = type_code(browser, slug, app_code(device))
        # No codes yet, and still not shown any: only a set-up or a privileged account is.
        is_page(f"{how}, the right code", page, SIGNED_IN)
        is_in(f"{how}, the right code", browser)


def privileged_accounts_set_up_an_app():
    """#964: no session before an app is set up; then the codes, then the usual code page."""
    child = Group.objects.create(name="operator-helpers")
    child.parents.add(Group.objects.get(name="platform-operator"))
    helper = account("through-a-child-group")
    helper.groups.add(child)
    superuser = account("a-superuser")
    Group.objects.create(name="two-step-superusers", is_superuser=True).users.add(superuser)
    cases = [(how, slug, start, operator(f"setup-{how}")) for how, slug, start in PATHS]
    cases.append(("child group", LOGIN, by_password, helper))
    cases.append(("superuser", LOGIN, by_password, superuser))
    for how, slug, start, user in cases:
        browser = Browser()
        page = start(browser, user)
        is_page(f"{how}: the app set-up comes first", page, APP_PAGE)
        if page["component"] != APP_PAGE:
            continue
        key = secret_of(page)
        page = browser.flow(slug, data={"component": APP_PAGE, "code": f"{(int(f'{totp(key):06d}') + 500000) % 1000000:06d}"})
        is_page(f"{how}: a wrong set-up code", page, APP_PAGE)
        check(f"{how}: no device yet", f"{apps_of(user)}" if apps_of(user) else None)
        not_in(f"{how}: a wrong set-up code", browser)
        time.sleep(2)  # the device refuses a code right after a wrong one
        page = confirm_app(browser, slug, key)
        is_page(f"{how}: then the recovery codes", page, CODES_PAGE)
        check(f"{how}: six codes", None if len(page.get("codes", [])) == 6 else f"{page}")
        page = keep_codes(browser, slug)
        is_in(how, browser)
        check(f"{how}: one app, six codes", None if (apps_of(user), codes_of(user)) == (1, 6) else f"{apps_of(user)}, {codes_of(user)}")

    for how, slug, start in PATHS:
        user = User.objects.get(username=f"setup-{how}")
        device = TOTPDevice.objects.get(user=user)
        recovery = StaticToken.objects.filter(device__user=user).first().token
        browser = Browser()
        page = start(browser, user)
        check(f"{how}, next time: app or code", None if offered(page) == ["static", "totp"] else f"{page}")
        type_code(browser, slug, app_code(device))
        is_in(f"{how}, next time, the app", browser)
        browser = Browser()
        start(browser, user)
        type_code(browser, slug, recovery)
        is_in(f"{how}, a recovery code", browser)
        browser = Browser()
        start(browser, user)
        page = type_code(browser, slug, recovery)
        is_page(f"{how}, the same code again", page, CODE_PAGE)
        not_in(f"{how}, the same code again", browser)

    user = operator("leaves-the-set-up")
    browser = Browser()
    by_password(browser, user)
    browser.get("/flows/-/cancel/")
    not_in("set-up left half-way", browser)
    check("set-up left half-way: no device", f"{apps_of(user)}" if apps_of(user) else None)


def privileged_accounts_without_codes_are_offered_them():
    for how, slug, start in PATHS:
        user = operator(f"closed-codes-{how}")
        device = with_app(user)
        browser = Browser()
        start(browser, user)
        page = type_code(browser, slug, app_code(device))
        is_page(f"{how}, operator without codes: offered", page, CODES_PAGE)
        keep_codes(browser, slug)
        is_in(f"{how}, operator without codes", browser)

        user = operator(f"last-code-{how}")
        with_app(user)
        [last] = with_codes(user, 1)
        browser = Browser()
        start(browser, user)
        page = type_code(browser, slug, last)
        is_page(f"{how}, the last code used: new ones", page, CODES_PAGE)
        keep_codes(browser, slug)
        is_in(f"{how}, the last code used", browser)
        check(f"{how}, the last code used: six new", None if codes_of(user) == 6 else f"{codes_of(user)}")


def codes_and_passkeys_for_privileged_accounts():
    for how, slug, start in PATHS:
        for count, then in ((2, SIGNED_IN), (1, CODES_PAGE)):
            user = operator(f"codes-only-{how}-{count}")
            codes = with_codes(user, count)
            browser = Browser()
            page = start(browser, user)
            check(f"{how}, codes only: a code is asked for", None if offered(page) == ["static"] else f"{page}")
            page = type_code(browser, slug, codes[0])
            is_page(f"{how}, codes only: then an app must be set up", page, APP_PAGE)
            not_in(f"{how}, codes only, after the code", browser)
            if page["component"] != APP_PAGE:
                continue
            page = confirm_app(browser, slug, secret_of(page))
            is_page(f"{how}, codes only, {count} held: after the set-up", page, then)

        user = operator(f"unconfirmed-{how}")
        TOTPDevice.objects.create(user=user, name="half", confirmed=False)
        page = start(Browser(), user)
        is_page(f"{how}, an unconfirmed app does not count", page, APP_PAGE)

        user = operator(f"passkey-{how}")
        with_passkey(user)
        page = start(Browser(), user)
        check(
            f"{how}, a passkey is enough: asked for it, not for an app",
            None if page["component"] == CODE_PAGE and offered(page) == ["webauthn"] else f"{page}",
        )


def recovery_codes_still_work_after_many_app_codes():
    """Authentik tries a typed code on the codes first, and would slow them down for it."""
    for how, slug, start in PATHS:
        user = account(f"months-{how}")
        device = with_app(user)
        codes = with_codes(user)
        for _ in range(8):
            browser = Browser()
            start(browser, user)
            type_code(browser, slug, app_code(device))
        browser = Browser()
        start(browser, user)
        type_code(browser, slug, codes[0])
        is_in(f"{how}: a recovery code after eight app sign-ins", browser)


@contextlib.contextmanager
def broken(name, before=None, after=""):
    """`name`'s expression with `before` replaced by `after`, or raising altogether."""
    policy = ExpressionPolicy.objects.get(name=name)
    original = policy.expression
    if before and before not in original:
        raise AssertionError(f"{name} has no {before!r}")
    expression = original.replace(before, after) if before else "raise ValueError('broken')"
    ExpressionPolicy.objects.filter(pk=policy.pk).update(expression=expression)
    cache.clear()
    try:
        yield
    finally:
        ExpressionPolicy.objects.filter(pk=policy.pk).update(expression=original)
        cache.clear()


def the_login_stage_refuses_without_a_second_step():
    """#964: whatever was skipped before it, the login stage holds."""
    with broken("beekeepingit-two-step-setup"):
        for how, _, start in PATHS:
            browser = Browser()
            page = start(browser, operator(f"no-set-up-{how}"))
            check(f"{how}, set-up policy broken: refused in words", None if NEEDS_TWO_STEPS in refusal(page) else f"{page}")
            not_in(f"{how}, set-up policy broken", browser)
            browser = Browser()
            start(browser, account(f"ordinary-no-set-up-{how}"))
            is_in(f"{how}, set-up policy broken, an ordinary person", browser)
        browser = speaking("pt-PT")
        page = by_password(browser, operator("sem-configurar"))
        check("refused in Portuguese", None if "verificação em dois passos" in refusal(page) else f"{page}")

    # A module of authentik's renamed by a version bump: only the privileged are refused.
    with broken(
        "beekeepingit-login-own-account",
        "authenticator_totp.models import TOTPDevice",
        "authenticator_totp.models import Renamed",
    ):
        for how, slug, start in PATHS:
            user = operator(f"renamed-{how}")
            device = with_app(user)
            with_codes(user)
            browser = Browser()
            start(browser, user)
            page = type_code(browser, slug, app_code(device))
            check(f"{how}, the check errors: an operator is refused in words", None if "not available" in refusal(page) else f"{page}")
            not_in(f"{how}, the check errors", browser)
            browser = Browser()
            start(browser, account(f"ordinary-renamed-{how}"))
            is_in(f"{how}, the check errors, an ordinary person", browser)

    # A sign-in begun before these stages were there.
    added = FlowStageBinding.objects.filter(target__slug=LOGIN, order__in=(32, 34))
    ids, flow = list(added.values_list("pk", flat=True)), Flow.objects.get(slug=LOGIN)
    check("old plan: setup", None if len(ids) == 2 else f"{ids}")
    for name, person, holds in (("operator", operator("old-plan-operator"), False), ("person", account("old-plan-person"), True)):
        browser = Browser()
        FlowStageBinding.objects.filter(pk__in=ids).update(target=Flow.objects.get(slug=CHANGE))
        cache.clear()
        try:
            browser.flow(LOGIN)
            browser.flow(LOGIN, data={"component": "ak-stage-identification", "uid_field": person.username})
        finally:
            FlowStageBinding.objects.filter(pk__in=ids).update(target=flow)
            cache.clear()
        page = browser.flow(LOGIN, data={"component": "ak-stage-password", "password": PASSWORD})
        if holds:
            is_in(f"a sign-in begun before the deploy, {name}", browser)
        else:
            check(f"a sign-in begun before the deploy, {name}: refused", None if NEEDS_TWO_STEPS in refusal(page) else f"{page}")
            not_in(f"a sign-in begun before the deploy, {name}", browser)


def the_owner_enrolls_while_a_stranger_waits():
    """Somebody with the password, parked at the set-up page, gains nothing once the owner has one."""
    for how, slug, start in PATHS:
        for with_recovery in (False, True):
            label = f"{how}, parked at the set-up{', owner has codes' if with_recovery else ''}"
            user = operator(f"parked-{how}-{int(with_recovery)}")
            browser = Browser()
            page = start(browser, user)
            is_page(f"{label}: setup", page, APP_PAGE)
            key = secret_of(page)
            with_app(user)
            if with_recovery:
                with_codes(user)
            page = confirm_app(browser, slug, key)
            check(f"{label}: no codes shown", f"{page}" if page["component"] == CODES_PAGE else None)
            not_in(label, browser)
            check(f"{label}: only the owner's app", None if apps_of(user) == 1 else f"{apps_of(user)}")
            check(f"{label}: no codes made", None if codes_of(user) == (2 if with_recovery else 0) else f"{codes_of(user)}")


def an_app_added_since_is_asked_for():
    """A sign-in begun before the person added an app was asked for none: it does not finish."""
    for how, slug, start in PATHS:
        user = account(f"added-since-{how}")
        browser = Browser()
        if how == "password":
            browser.flow(LOGIN)
            browser.flow(LOGIN, data={"component": "ak-stage-identification", "uid_field": user.username})
            answer(browser, LOGIN, {"component": "ak-stage-password", "password": PASSWORD})
        else:
            by_google(browser, user, follow_on=False)
        one_step(browser, slug)  # the code page: nothing to ask for yet
        with_app(user)
        page = browser.flow(slug)
        check(f"{how}, an app added mid sign-in: refused", None if NEEDS_TWO_STEPS in refusal(page) else f"{page}")
        not_in(f"{how}, an app added mid sign-in", browser)

    user = person("added-before-the-link", verified=False)
    browser = Browser()
    key = emailed_link(browser, user)
    with_app(user)
    page = follow(browser, LOGIN, key)
    check("an app added before the emailed link: refused", None if NEEDS_TWO_STEPS in refusal(page) else f"{page}")
    not_in("an app added before the emailed link", browser)


def a_noted_secret_opens_nothing():
    """Somebody with the password notes the secret in a shared browser and leaves; the owner gets another."""
    for how, slug, start in PATHS:
        user = operator(f"noted-{how}")
        browser = Browser()
        noted = secret_of(start(browser, user))
        browser.get("/flows/-/cancel/")
        page = start(browser, user)
        check(f"{how}: another secret at the next sign-in", None if secret_of(page) != noted else "the same")
        check(f"{how}: the same after a reload", None if secret_of(browser.flow(slug)) == secret_of(page) else "another")
        confirm_app(browser, slug, secret_of(page))
        keep_codes(browser, slug)
        is_in(f"{how}: the owner's own set-up", browser)


def an_unsaved_secret_stays_with_its_account():
    """A secret left in the browser's session is never saved from another account's set-up page."""
    for how, _, start in PATHS:
        for via, open_set_up in (("its address", lambda b: b.flow(TOTP_SETUP)), ("Enrol", lambda b: configure(b, TOTP_SETUP))):
            label = f"{how}, then another account's set-up by {via}"
            name = f"{how}-{via.split()[-1]}"
            victim = operator(f"secret-victim-{name}")
            mine = account(f"secret-stranger-{name}")
            browser = Browser()
            key = secret_of(start(browser, victim))
            with_app(victim)
            browser.get("/flows/-/cancel/")
            by_password(browser, mine)
            is_in(f"{label}: setup", browser)
            # A code posted at once, before the page is opened again.
            stage = AuthenticatorTOTPStage.objects.get(name=TOTP_SETUP)
            browser.get(f"/flows/-/configure/{stage.pk}/")
            confirm_app(browser, TOTP_SETUP, key)
            check(f"{label}: nothing saved for the first account", None if apps_of(victim) == 1 else f"{apps_of(victim)}")
            browser.get("/flows/-/cancel/")
            page = open_set_up(browser)
            is_page(f"{label}: the page", page, APP_PAGE)
            check(f"{label}: another secret", "the same" if secret_of(page) == key else None)

    # A shared browser: the next person gets a secret and codes of their own.
    first, second = operator("shared-first"), operator("shared-second")
    browser = Browser()
    key = secret_of(by_password(browser, first))
    browser.get("/flows/-/cancel/")
    page = by_password(browser, second)
    check("shared browser: another secret", None if page["component"] == APP_PAGE and secret_of(page) != key else f"{page}")
    first_codes = confirm_app(browser, LOGIN, secret_of(page)).get("codes")
    browser.get("/flows/-/cancel/")
    third = operator("shared-third")
    device = with_app(third)
    by_password(browser, third)
    page = type_code(browser, LOGIN, app_code(device))
    check("shared browser: other codes", None if page.get("codes") and page["codes"] != first_codes else f"{page}")


def a_deleted_device_proves_nothing():
    """A device removed between the code and the login stage is no proof."""
    for how, slug, start in PATHS:
        for replaced in (False, True):
            label = f"{how}, app removed{' and replaced' if replaced else ''} before the sign-in ends"
            user = operator(f"removed-{how}-{int(replaced)}")
            device = with_app(user)
            with_codes(user)
            browser = Browser()
            start(browser, user)
            answer(browser, slug, {"component": CODE_PAGE, "code": app_code(device)})
            not_in(f"{label}: setup", browser)
            TOTPDevice.objects.filter(user=user).delete()
            if replaced:
                with_app(user)
            page = browser.flow(slug)
            check(f"{label}: not signed in", f"{page}" if browser.signed_in() else None)


def a_new_superuser_is_judged_as_one():
    """A plan keeps the account as it was read; the privilege is asked again."""
    group = Group.objects.create(name="late-superusers", is_superuser=True)

    user = account("late-parked")
    browser = Browser()
    browser.flow(LOGIN)
    browser.flow(LOGIN, data={"component": "ak-stage-identification", "uid_field": user.username})
    answer(browser, LOGIN, {"component": "ak-stage-password", "password": PASSWORD})
    group.users.add(user)
    browser.flow(LOGIN)
    not_in("made a superuser mid sign-in", browser)

    for label, make in (
        ("a superuser", lambda u: group.users.add(u)),
        ("an operator", lambda u: Group.objects.get(name="platform-operator").users.add(u)),
    ):
        user = person(f"late-link-{label.split()[-1]}", verified=False)
        browser = Browser()
        key = emailed_link(browser, user)
        make(user)
        page = follow(browser, LOGIN, key)
        check(f"made {label} before the emailed link: refused", None if NEEDS_TWO_STEPS in refusal(page) else f"{page}")
        not_in(f"made {label} before the emailed link", browser)

    # A sign-up link opened after the account was made an operator.
    browser = Browser()
    browser.flow(ENROLL)
    with outbox():
        sign_up(browser, "late-sign-up", "a-long-throwaway-password")
    user = User.objects.get(username="late-sign-up")
    Group.objects.get(name="platform-operator").users.add(user)
    page = follow(browser, ENROLL, FlowToken.objects.get(user=user).key)
    check("made an operator before the sign-up link: refused", None if NEEDS_TWO_STEPS in refusal(page) else f"{page}")
    not_in("made an operator before the sign-up link", browser)


def a_google_sign_up_made_an_operator_is_judged_as_one():
    browser, email = Browser(), "late-google@example.invalid"
    back_from_google(browser, "sub-late-google", email, "beekeepingit-source-enrollment")
    for _ in range(5):
        if User.objects.filter(email=email).exists():
            break
        one_step(browser, "beekeepingit-source-enrollment")
    User.objects.get(email=email).groups.add(Group.objects.get(name="platform-operator"))
    not_in("Google sign-up made an operator: setup", browser)
    page = browser.flow("beekeepingit-source-enrollment")
    check("Google sign-up made an operator: refused", None if NEEDS_TWO_STEPS in refusal(page) else f"{page}")
    not_in("Google sign-up made an operator", browser)

    browser = Browser()
    back_from_google(browser, "sub-new-google", "new-google@example.invalid", "beekeepingit-source-enrollment")
    browser.flow("beekeepingit-source-enrollment")
    is_in("an ordinary Google sign-up", browser)


def set_up_from_the_account_page():
    """Codes follow the first app; they are never the only second step."""
    for via, open_set_up in (("its address", lambda b, s: b.flow(s)), ("Enrol", configure)):
        user = account(f"own-app-{via.split()[-1]}")
        browser = Browser()
        by_password(browser, user)
        page = open_set_up(browser, TOTP_SETUP)
        is_page(f"account page by {via}: the app", page, APP_PAGE)
        page = confirm_app(browser, TOTP_SETUP, secret_of(page))
        is_page(f"account page by {via}: then codes", page, CODES_PAGE)
        keep_codes(browser, TOTP_SETUP)
        check(f"account page by {via}: saved", None if (apps_of(user), codes_of(user)) == (1, 6) else f"{apps_of(user)}, {codes_of(user)}")
        page = open_set_up(browser, TOTP_SETUP)
        page = confirm_app(browser, TOTP_SETUP, secret_of(page))
        check(f"account page by {via}: a second app, no new codes", f"{page}" if page["component"] == CODES_PAGE else None)
        page = open_set_up(browser, STATIC_SETUP)
        is_page(f"account page by {via}: new codes on request", page, CODES_PAGE)

        user = account(f"codes-first-{via.split()[-1]}")
        browser = Browser()
        by_password(browser, user)
        page = open_set_up(browser, STATIC_SETUP)
        is_page(f"account page by {via}: codes alone are not offered", page, APP_PAGE)
        if page["component"] != APP_PAGE:
            continue
        page = confirm_app(browser, STATIC_SETUP, secret_of(page))
        is_page(f"account page by {via}: after the app, the codes", page, CODES_PAGE)
        keep_codes(browser, STATIC_SETUP)
        check(f"account page by {via}: app and codes", None if (apps_of(user), codes_of(user)) == (1, 6) else f"{apps_of(user)}, {codes_of(user)}")

        browser = Browser()
        by_password(browser, account(f"own-passkey-{via.split()[-1]}"))
        page = open_set_up(browser, WEBAUTHN_SETUP)
        is_page(f"account page by {via}: a passkey", page, "ak-stage-authenticator-webauthn")


def the_app_entry_names_the_environment():
    """#1159: the name an authenticator app saves, and nothing else, says which environment it is."""
    named = "BeekeepingIT (dev)"

    def check_entry(what, page, user):
        address = urlsplit(page.get("config_url", ""))
        saved = (unquote(address.path).strip("/"), parse_qs(address.query).get("issuer"))
        check(f"app entry, {what}", None if saved == (f"{named}:{user.username}", [named]) else f"{saved}")

    for how, slug, start in PATHS:
        user = operator(f"entry-{how}")
        browser = Browser()
        page = start(browser, user)
        check_entry(f"{how} sign-in", page, user)
        page = browser.flow(slug, data={"component": APP_PAGE, "code": "000000"})
        check_entry(f"{how} sign-in, after a wrong code", page, user)

    for slug in (TOTP_SETUP, STATIC_SETUP):
        user = account(f"entry-{slug}")
        browser = Browser()
        by_password(browser, user)
        check_entry(slug, browser.flow(slug), user)
        # Authentik keeps the brand in memory and gives the same one to every request.
        title = Browser().get("/api/v3/core/brands/current/").json()["branding_title"]
        check(f"after {slug}: the pages keep their name", None if title == "BeekeepingIT" else title)
        page = browser.flow(WEBAUTHN_SETUP)
        name = page.get("registration", {}).get("rp", {}).get("name")
        check(f"after {slug}: a passkey keeps its name", None if name == "BeekeepingIT" else f"{name}")


def a_password_reset_keeps_the_second_step():
    user = account("reset-with-app")
    device = with_app(user)
    with_codes(user)
    other_reset(user, NEW_PASSWORD)
    check("reset: the password changed", None if works(user, NEW_PASSWORD) else "it did not")
    check("reset: the app and codes stay", None if (apps_of(user), codes_of(user)) == (1, 2) else f"{apps_of(user)}, {codes_of(user)}")
    browser = Browser()
    page = by_password(browser, user, NEW_PASSWORD)
    is_page("reset: the next sign-in asks for the code", page, CODE_PAGE)
    type_code(browser, LOGIN, app_code(device))
    is_in("reset, then the code", browser)


def an_app_password_is_no_second_step():
    for label, device, want in (("with an app", True, CODE_PAGE), ("without one", False, APP_PAGE)):
        user = operator(f"app-password-{int(device)}")
        if device:
            with_app(user)
        token = Token.objects.create(
            identifier=f"two-step-{user.pk}", user=user, intent=TokenIntents.INTENT_APP_PASSWORD
        )
        browser = Browser()
        page = by_password(browser, user, token.key)
        is_page(f"operator's app password, {label}", page, want)
        not_in(f"operator's app password, {label}", browser)


def the_google_second_step_is_locked_out_too():
    user = account("google-wrong-passwords")
    for _ in range(11):
        by_password(Browser(), user, "wrong")
    browser = Browser()
    by_google(browser, user)
    is_in("Google after eleven wrong passwords from the same address", browser)

    user = account("google-guessed")
    with_app(user)
    browser = Browser()
    page = by_google(browser, user)
    is_page("Google lockout: setup", page, CODE_PAGE)
    for _ in range(10):
        page = type_code(browser, GOOGLE, "000000")
    page = browser.flow(GOOGLE)
    check("Google: ten wrong codes lock the address", None if "Too many failed" in refusal(page) else f"{page}")


def open_sessions_go_on():
    """A refresh runs no flow: turning two-step verification on ends nothing."""
    user = account("already-in")
    browser = Browser()
    by_password(browser, user)
    token = browser.authorize("pwa")["refresh_token"]
    with_app(user)
    with_codes(user)
    status = refresh("pwa", token)
    check("a device added later: the refresh token works", None if status == 200 else f"HTTP {status}")
    user = operator("admin-already-in")
    device = with_app(user)
    with_codes(user)
    browser = Browser()
    by_password(browser, user)
    type_code(browser, LOGIN, app_code(device))
    token = browser.authorize("admin")["refresh_token"]
    TOTPDevice.objects.filter(user=user).delete()
    status = refresh("admin", token)
    check("an operator's admin refresh token too", None if status == 200 else f"HTTP {status}")


def two_step_page_titles():
    for language in TITLES:
        name = f"two-step-{language}"
        sign_in = TITLES[language][LOGIN]
        user = account(f"{name}-app")
        device = with_app(user)
        for how, _, start in PATHS:
            page = start(speaking(language), user)
            check(f"{language} title, {how} code page", None if title_of(page) == sign_in else f"{title_of(page)}")
            page = start(speaking(language), operator(f"{name}-{how}"))
            check(f"{language} title, {how} set-up page", None if title_of(page) == sign_in else f"{title_of(page)}")
        browser = speaking(language)
        by_password(browser, user)
        type_code(browser, LOGIN, app_code(device))
        for slug in (TOTP_SETUP, WEBAUTHN_SETUP, STATIC_SETUP):
            page = browser.flow(slug)
            check(f"{language} title, {slug}", None if title_of(page) == SETUP_TITLES[language] else f"{title_of(page)}")


apps.get_app_config("authentik_crypto").self_signed()
post_save.disconnect(Shell.post_save_handler)
upstream = sorted(
    file.path
    for file in blueprints_find()
    if file.path.startswith(("default/", "system/", "migrations/"))
)
for path in [OURS, *upstream, OURS]:
    importer = Importer.from_string(BlueprintInstance(path=path).retrieve())
    if not (importer.validate()[0] and importer.apply()):
        check(f"setup: {path}", "did not apply")

for scenario in (
    dark_theme,
    signed_out_after_the_session_ended,
    create_account_with_an_old_login,
    account_page,
    token_claims,
    reused_refresh_tokens,
    end_every_session,
    reset_reveals_nothing,
    reset_at_the_daily_limit,
    reset_mail,
    reset_password,
    reset_without_a_password,
    reset_refusals,
    reset_write,
    reset_with_the_page_skipped,
    old_password_left_unfinished,
    registration_after_resets,
    change_password,
    field_names_by_language,
    the_language_changes_on_an_open_form,
    the_language_choice_fails,
    verification_writes_only_what_it_proved,
    a_link_signs_in_only_its_own_account,
    an_older_copy_of_the_account_is_not_written,
    page_titles_by_language,
    the_title_policy_decides_nothing,
    mails_by_language,
    mail_follows_the_saved_language,
    server_texts_are_european,
    linked_method_mail,
    two_step_is_asked_of_whoever_has_it,
    privileged_accounts_set_up_an_app,
    privileged_accounts_without_codes_are_offered_them,
    codes_and_passkeys_for_privileged_accounts,
    recovery_codes_still_work_after_many_app_codes,
    the_login_stage_refuses_without_a_second_step,
    the_owner_enrolls_while_a_stranger_waits,
    an_app_added_since_is_asked_for,
    a_noted_secret_opens_nothing,
    an_unsaved_secret_stays_with_its_account,
    a_deleted_device_proves_nothing,
    a_new_superuser_is_judged_as_one,
    a_google_sign_up_made_an_operator_is_judged_as_one,
    set_up_from_the_account_page,
    the_app_entry_names_the_environment,
    a_password_reset_keeps_the_second_step,
    an_app_password_is_no_second_step,
    the_google_second_step_is_locked_out_too,
    open_sessions_go_on,
    two_step_page_titles,
):
    try:
        scenario()
    except Exception as exc:  # noqa: BLE001 - one broken scenario must not hide the others
        check(f"{scenario.__name__} ran", f"{type(exc).__name__}: {exc}")

if failed:
    sys.exit(f"{len(failed)} sign-in page check(s) failed")
print("sign-in pages: all checks passed")
