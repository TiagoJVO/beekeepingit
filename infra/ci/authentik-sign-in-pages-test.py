# What people see when they sign in, sign up and sign out, and how every session is ended
# (#981, #856, #816, #980; FR-ONB-1, FR-UX-1, NFR-SEC-1).
#
# Drives authentik's real views and flow executor with the blueprint applied, from `ak shell`
# against an empty, migrated database: see authentik-blueprint-order-test.sh.
import base64
import hashlib
import json
import os
import subprocess
import sys
import time
from unittest import mock
from urllib.parse import parse_qs, quote, urlencode, urlsplit
from uuid import uuid4

from django.apps import apps
from django.db.models.signals import post_save
from django.test import Client
from authentik.admin.models import SystemSettings
from authentik.blueprints.models import BlueprintInstance
from authentik.blueprints.v1.importer import Importer
from authentik.blueprints.v1.tasks import blueprints_find
from authentik.core.management.commands.shell import Command as Shell
from authentik.core.models import (
    AuthenticatedSession,
    Group,
    Token,
    TokenIntents,
    User,
    UserTypes,
)
from authentik.flows.models import FlowToken
from authentik.policies.expression.models import ExpressionPolicy
from authentik.providers.oauth2.models import AuthorizationCode, OAuth2Provider, RefreshToken
from authentik.stages.password.models import PasswordDevice

OURS = "mounted/ours/beekeepingit.yaml"
AUTH = "auth.beekeepingit.local:8443"
APP = "https://app.beekeepingit.local:8443"
ADMIN = "https://admin.beekeepingit.local:8443"
EMAIL = "test.beekeeper@beekeepingit.local"
PASSWORD = "dev-password123"
LOGIN = "default-authentication-flow"
ENROLL = "beekeepingit-enrollment"
SETTINGS = "default-user-settings-flow"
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
    signed_out_after_the_session_ended,
    create_account_with_an_old_login,
    account_page,
    token_claims,
    reused_refresh_tokens,
    end_every_session,
    verification_writes_only_what_it_proved,
    a_link_signs_in_only_its_own_account,
    an_older_copy_of_the_account_is_not_written,
):
    try:
        scenario()
    except Exception as exc:  # noqa: BLE001 - one broken scenario must not hide the others
        check(f"{scenario.__name__} ran", f"{type(exc).__name__}: {exc}")

if failed:
    sys.exit(f"{len(failed)} sign-in page check(s) failed")
print("sign-in pages: all checks passed")
