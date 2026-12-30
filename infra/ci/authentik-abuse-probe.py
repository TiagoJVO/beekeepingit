# Live probe for the auth abuse controls (#416, NFR-SEC-1): the login lockout and the
# verification-mail throttle in the authentik blueprint, the password rule when somebody
# changes their password (#941), the current password being asked for then (#947), that
# resetting a forgotten one (#883) does not tell which accounts exist, and the sign-in page's tab
# icon (#859).
#
# Runs INSIDE the authentik-server pod (`python - < this file`) against the pod's own HTTP
# port, so it exercises the real server, flow executor, policy engine and database. Coming
# from loopback, a trusted proxy range, it may set X-Forwarded-For and so play several client
# addresses, which the gateway (rightly) does not allow from outside. The gateway's own
# per-IP limit is tested separately, by the workflow.
#
# Everything is asserted in pairs, blocked AND not blocked: a policy that errors is skipped by
# design, and one that denies everybody would pass a blocked-only test.
import html
import os
import re
import subprocess
import sys
import time

import requests

HOST = "http://localhost:9000"
BASE = HOST + "/api/v3/flows/executor/"
LOGIN = "default-authentication-flow"
ENROLL = "beekeepingit-enrollment"
CHANGE_PASSWORD = "default-password-change"
RECOVERY = "beekeepingit-recovery"
PASSWORD = "probe-password-123456"
RUN = str(int(time.time()))

failed = []


def check(label, ok, detail=""):
    print(("ok   " if ok else "FAIL ") + label + ("" if ok else f" -- got: {detail}"))
    if not ok:
        failed.append(label)


def session(ip):
    http = requests.Session()
    http.headers.update({"X-Forwarded-For": ip, "Accept": "application/json"})
    return http


class Browser:
    """One visitor: own cookies, own client address."""

    def __init__(self, ip, flow, http=None):
        self.http = http or session(ip)
        self.url = f"{BASE}{flow}/?query="
        self.state = self.http.get(self.url, timeout=60).json()

    def post(self, **answer):
        body = {"component": self.state.get("component"), **answer}
        # Only checked once somebody is signed in.
        csrf = {"X-authentik-CSRF": self.http.cookies.get("authentik_csrf", "")}
        self.state = self.http.post(self.url, json=body, headers=csrf, timeout=60).json()
        return self.state


def denied(state, text):
    return state.get("component") == "ak-stage-access-denied" and text in str(
        state.get("error_message")
    )


def at_password(ip, username):
    browser = Browser(ip, LOGIN)
    browser.post(uid_field=username)
    return browser


def guess(ip, username, password="wrong-password"):
    browser = at_password(ip, username)
    if browser.state.get("component") == "ak-stage-password":
        browser.post(password=password)
    return browser.state


def register(ip, username, email):
    return Browser(ip, ENROLL).post(
        username=username, email=email, password=PASSWORD, password_repeat=PASSWORD
    )


LOCKED = "Too many failed sign-in attempts"
MAILED_OUT = "Too many verification emails"


def lockout():
    owner, other = f"probe.owner.{RUN}", f"probe.other.{RUN}"
    for name in (owner, other):
        state = register("203.0.113.10", name, f"{name}@beekeepingit.local")
        check(f"{name} registers", state.get("component") == "ak-stage-email", state)

    # Opened before the lock and answered after it: the check must run on every attempt.
    parked = at_password("203.0.113.1", owner)
    states = [guess("203.0.113.1", owner) for _ in range(10)]
    check(
        "the first 10 wrong passwords are answered as wrong, not as locked",
        not any(denied(s, LOCKED) for s in states),
        states[-1],
    )
    state = guess("203.0.113.1", owner)
    check("the 11th attempt is locked", denied(state, LOCKED), state)
    state = guess("203.0.113.1", owner, PASSWORD)
    check("even the correct password is refused while locked", denied(state, LOCKED), state)
    state = parked.post(password=PASSWORD)
    check("a password prompt opened before the lock is locked too", denied(state, LOCKED), state)
    state = guess("203.0.113.1", other, PASSWORD)
    check("another account from the same address signs in", state.get("component") == "ak-stage-email", state)
    state = guess("203.0.113.2", owner, PASSWORD)
    check("the owner signs in from another address", state.get("component") == "ak-stage-email", state)

    for ip in ("198.51.100.1", "198.51.100.2"):
        for _ in range(10):
            guess(ip, owner)
    state = guess("198.51.100.3", owner, PASSWORD)
    check("30 failures across addresses lock a new address", denied(state, LOCKED), state)


def mail():
    ip, name = "203.0.113.20", f"probe.mail.{RUN}"
    states = [
        register(ip, f"{name}.{i}", f"{name}+{i}@beekeepingit.local") for i in range(5)
    ]
    check(
        "5 registrations for one mailbox are accepted",
        all(s.get("component") == "ak-stage-email" for s in states),
        states,
    )
    state = register(ip, f"{name}.last", f"{name}@beekeepingit.local")
    check("the 6th is refused, +tags notwithstanding", denied(state, MAILED_OUT), state)
    state = guess(ip, f"{name}.0", PASSWORD)
    check("signing in cannot be used to send more", denied(state, MAILED_OUT), state)
    state = register(ip, f"{name}.last", f"{name}.free@beekeepingit.local")
    check(
        "another mailbox is unaffected, and the refused username was not burned",
        state.get("component") == "ak-stage-email",
        state,
    )


MAILPIT = "http://mailpit:8025/api/v1/"


def mail_to(address, subject=""):
    """The newest mail to `address`, waiting for it; None if none arrives."""
    query = f'to:"{address}"' + (f' subject:"{subject}"' if subject else "")
    for _ in range(30):
        found = requests.get(MAILPIT + "search", params={"query": query}, timeout=60).json()
        if found["messages"]:
            url = f"{MAILPIT}message/{found['messages'][0]['ID']}"
            return requests.get(url, timeout=60).json()
        time.sleep(2)
    return None


def template_link(name):
    """Which link between our template and this pod is broken (#863, auth.md §8.20)."""
    root = os.environ.get("AUTHENTIK_EMAIL__TEMPLATE_DIR")
    if not root:
        return "AUTHENTIK_EMAIL__TEMPLATE_DIR is unset"
    folder = os.path.join(root, "email")
    if not os.path.isdir(folder):
        return f"nothing is mounted at {folder}"
    if not os.path.isfile(os.path.join(folder, name)):
        return f"{folder} has no {name}: the ConfigMap beekeepingit-authentik-email-templates is missing"
    return f"{folder}/{name} is there"


def branded(label, template, message):
    body = (message or {}).get("HTML", "")
    logo = re.search(r'<img src="https?://[^"/]+(?::\d+)?/brand/email-logo\.png"', body)
    check(
        f"the {label} mail has our design and logo, and shows no template code",
        "#FCAE1A" in body
        and bool(logo)
        and not re.search(r"{[#%{]|__APP_ORIGIN__|LOAD-BEARING|WHAT THIS OVERRIDES", body),
        f"{template_link(template)} (docs/architecture/auth.md §8.20); the mail: {body[:300] or 'none'}",
    )


def branded_mail():
    """The mail that mail() caused carries our template, and none of its notes (#973)."""
    sent = mail_to(f"probe.mail.{RUN}+0@beekeepingit.local")
    branded("confirmation", "account_confirmation.html", sent)


def forget_authentik_limit():
    shell(
        "from django.core.cache import cache;"
        "cache.delete_many(cache.keys('goauthentik.io/stages/email/stage/*'))"
    )


def ask_reset(ip, name):
    """"Forgot password?" as a signed-out visitor: what that visitor can then tell."""
    browser = Browser(ip, RECOVERY)
    state = browser.post(uid_field=name)
    return {k: v for k, v in state.items() if k not in ("flow_info", "response_errors")}


def reset():
    """A reset does not tell which accounts exist, before and after the mail throttle (#883)."""
    ip, name = "203.0.113.50", f"probe.reset.{RUN}"
    address = f"{name}@beekeepingit.local"
    register(ip, name, address)
    unknown = ask_reset(ip, f"nobody.{RUN}@beekeepingit.local")
    check("reset: an unknown name is told the mail was sent", unknown.get("component") == "ak-stage-email", unknown)
    known = ask_reset(ip, address)
    check("reset: a known name is answered the same", known == unknown, known)
    mail = mail_to(address, "Password Reset")
    branded("password reset", "password_reset.html", mail)
    text = (mail or {}).get("Text", "") + (mail or {}).get("HTML", "")
    check("reset: the mail names no other product", bool(mail) and not re.search("authentik", text, re.I), text[:400])
    # Registering sent one link; 5 live links are the limit for a mailbox. Authentik's own limit
    # of 5 sends in 5 minutes is forgotten each time, or it would hide ours.
    states = []
    for _ in range(5):
        forget_authentik_limit()
        states.append(ask_reset(ip, address))
    check("reset: past the mail limit the answer is still the same", all(s == unknown for s in states), states[-1])
    out = shell(
        "from authentik.flows.models import FlowToken;"
        f"print('LINKS=', FlowToken.objects.filter(user__username='{name}').count())"
    )
    check("reset: and no more links are made", "LINKS= 5" in out, out[-200:])
    # A reset is mailed only to a real account, so it must not count against a sign-up: the link
    # count above, and the sent mails by their address in the event log.
    out = shell(
        "from authentik.events.models import Event;"
        "print('SENT=', Event.objects.filter(action='email_sent',"
        f" context__body__icontains='/if/flow/{RECOVERY}/').exists())"
    )
    check("reset: a sent reset mail is told apart in the event log", "SENT= True" in out, out[-200:])
    forget_authentik_limit()
    state = register(ip, f"{name}.again", address)
    check("reset: a sign-up for that address is not refused", state.get("component") == "ak-stage-email", state)


def tab_icon():
    """The sign-in page's tab icon is ours, and authentik itself serves it (#859).

    It needs the external release's mount of `beekeepingit-authentik-media`.
    """
    ours = "/files/media/public/beekeepingit/favicon.png?token="
    # Each server process keeps the brand for 30 seconds, and the first page after that still shows
    # the kept one: here, the brand from before our blueprint. So ask again for up to a minute.
    for _ in range(30):
        page = requests.get(f"{HOST}/if/flow/{LOGIN}/", timeout=60).text
        icons = re.findall(r'<link rel="(?:shortcut )?icon" href="([^"]*)"', page)
        if icons and all(i.startswith(ours) for i in icons):
            break
        time.sleep(2)
    check("the sign-in page names our icon", icons and all(i.startswith(ours) for i in icons), icons)
    urls = re.findall(r'<(?:link|script|img)\b[^>]*?(?:src|href)="((?:https?:)?//[^"]*)"', page)
    other = [u for u in urls if not u.startswith(HOST + "/")]
    check("the sign-in page loads nothing from another origin", not other, other)
    # The account page's logo is ours too, served from the same mount (#1082).
    logo = requests.get(f"{HOST}/api/v3/core/brands/current/", timeout=60).json()["branding_logo"]
    check("the brand names our logo", logo.startswith("/files/media/public/beekeepingit/logo.svg?"), logo)
    image = requests.get(HOST + logo, timeout=60)
    kind = image.headers.get("Content-Type", "")
    check(
        "and authentik serves it as an image",
        image.status_code == 200 and kind.startswith("image/svg+xml"),
        f"{image.status_code} {kind}",
    )
    if icons:
        got = requests.get(HOST + html.unescape(icons[0]), timeout=60)
        check(
            "the icon address answers with a PNG",
            got.ok and got.content.startswith(b"\x89PNG"),
            f"{got.status_code} {got.content[:60]}",
        )


def operator():
    """The platform operator (#899) locks like everyone else; the documented link gets it back in.

    One address only: the browser specs sign in as the operator from another one afterwards.
    """
    ip, name = "203.0.113.30", "platform-operator"
    for _ in range(10):
        guess(ip, name)
    state = guess(ip, name)
    check("the platform operator is locked after 10 failures", denied(state, LOCKED), state)

    recovery_link(ip, name)


def shell(code):
    run = subprocess.run(["ak", "shell", "-c", code], capture_output=True, text=True, check=False)
    return run.stdout


def recovery_link(ip, name):
    """Sign in with a one-time link. None if that failed.

    The known way past two-step verification (#964, auth.md §8.28): it runs no flow, so no second
    step is asked, the platform operator's included. It takes a shell in the cluster, which reaches
    the database anyway, and it is how to get back in when the device and the codes are lost.
    """
    out = subprocess.run(
        ["ak", "create_recovery_key", "10", name], capture_output=True, text=True, check=False
    ).stdout
    link = re.search(r"/recovery/use-token/[^\s\"]+", out)
    check(f"a recovery link is created for {name}", link is not None, "no link in the output")
    if link is None:
        return None
    http = session(ip)
    http.get(HOST + link.group(), timeout=60)
    me = http.get(HOST + "/api/v3/core/users/me/", timeout=60)
    who = me.json().get("user", {}).get("username") if me.ok else me.status_code
    check(f"the link signs {name} in", who == name, who)
    return http if who == name else None


def change_password():
    """Changing a password follows the registration rule (#941), not authentik's own."""
    ip, name = "203.0.113.40", f"probe.change.{RUN}"
    register(ip, name, f"{name}@beekeepingit.local")
    http = recovery_link(ip, name)
    if http is None:
        return

    # Authentik may apply its own file after ours (an upgrade does). Our rule must survive that.
    # `ak apply_blueprint` exits 0 even when the final write fails, so change a value that file
    # owns first, and see it come back.
    stock = (
        "from authentik.policies.password.models import PasswordPolicy as P;"
        "q = P.objects.filter(name='default-password-change-password-policy');"
    )
    shell(stock + "q.update(error_message='changed by the probe')")
    again = subprocess.run(
        ["ak", "apply_blueprint", "default/flow-password-change.yaml"],
        capture_output=True, text=True, check=False,
    )
    out = shell(stock + "print('STOCK=' + q.get().error_message)")
    check(
        "authentik's own blueprint is applied again",
        again.returncode == 0 and "STOCK=Password needs to be" in out,
        again.stderr[-500:] + out[-200:],
    )

    def change(password):
        browser = Browser(ip, CHANGE_PASSWORD, http)
        browser.post(password=PASSWORD)  # the current one, asked first (#947)
        return browser.post(password=password, password_repeat=password)

    browser = Browser(ip, CHANGE_PASSWORD, http)
    state = browser.state
    check("changing a password asks for the current one", state.get("component") == "ak-stage-password", state)
    state = browser.post(password="not-the-current-one")
    check("a wrong current password is refused", state.get("component") == "ak-stage-password", state)

    # 11 random characters: authentik's own rule (8 and hard to guess) would accept them.
    state = change("kV9#tq2Zx!p")
    check(
        "a new password of 11 characters is refused, saying why",
        "at least 12 characters" in str(state.get("response_errors")),
        state,
    )
    # 12 easy ones: registration accepts them, authentik's own rule would not.
    state = change("password1234")
    check(
        "a new password of 12 characters is accepted",
        state.get("component") == "xak-flow-redirect",
        state,
    )
    state = guess(ip, name, "password1234")
    check("the new password signs in", state.get("component") == "ak-stage-email", state)


def username_stays():
    """Nobody changes their own username (#816): authentik's default, which no blueprint can set."""
    out = shell(
        "from authentik.admin.utils import get_system_settings;"
        "print('CHANGE=', get_system_settings().default_user_change_username)"
    )
    check("people may not change their username", "CHANGE= False" in out, out[-200:])


def avatars_stay_local():
    """No lookup at gravatar.com (NFR-SEC-1, #1003): a new database takes AUTHENTIK_AVATARS."""
    out = shell(
        "from authentik.admin.utils import get_system_settings;"
        "print('AVATARS=', get_system_settings().avatars)"
    )
    check("avatars are initials only", "AVATARS= initials\n" in out, out[-200:])


tab_icon()
username_stays()
avatars_stay_local()
lockout()
operator()
change_password()
mail()
branded_mail()
reset()
if failed:
    sys.exit(f"{len(failed)} abuse-control assertion(s) failed")
print("abuse controls: all assertions passed")
