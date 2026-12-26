#!/usr/bin/env python3
"""Can the staging email key still log in and send as our sender (#417, NFR-SEC-1)?

STARTTLS, log in, `MAIL FROM`, `RSET`: no email is sent. The workflow logs are public, so only
the failing step and the SMTP code are printed, never the relay's text or the login.
Run by `.github/workflows/email-check.yml`; settings come from the environment. The key's expiry
date (`KEY_EXPIRES`) is the switch: without it the relay is not in use yet and nothing is checked.
"""

import os
import smtplib
import ssl
import sys
from datetime import date

WARN_DAYS = 30


def fail(step, code="none"):
    print(f"::error::email check failed: step={step} code={code}")
    return 1


def relay_accepts(env):
    step = "connect"
    try:
        smtp = smtplib.SMTP(env["SMTP_HOST"], int(env["SMTP_PORT"]), timeout=30)
        try:
            step = "STARTTLS"
            smtp.starttls(context=ssl.create_default_context())
            step = "AUTH"
            smtp.login(env["SMTP_USERNAME"], env["SMTP_PASSWORD"])
            step = "MAIL FROM"
            code, _ = smtp.mail(env["SMTP_FROM"])
            if code != 250:
                return fail(step, code)
            smtp.rset()
        finally:
            smtp.close()
    except Exception as error:  # noqa: BLE001 - a traceback could quote the relay
        return fail(step, getattr(error, "smtp_code", "none"))
    return 0


def key_is_fresh(expires, today):
    try:
        days = (date.fromisoformat(expires) - today).days
    except ValueError:
        print("::error::AUTHENTIK_EMAIL_KEY_EXPIRES must be a date, YYYY-MM-DD")
        return 1
    if days < WARN_DAYS:
        print(f"::error::the email key expires in {days} days: replace it (infra/README.md)")
        return 1
    return 0


def main(env, today):
    if not env.get("KEY_EXPIRES"):
        print("email relay not in use: AUTHENTIK_EMAIL_KEY_EXPIRES is not set, nothing checked")
        return 0
    if not env.get("SMTP_USERNAME") or not env.get("SMTP_PASSWORD"):
        print("::error::AUTHENTIK_EMAIL_USERNAME or AUTHENTIK_EMAIL_PASSWORD is not set")
        return fail("config")
    status = relay_accepts(env) | key_is_fresh(env["KEY_EXPIRES"], today)
    if status == 0:
        print("email check passed: the relay accepts the login and the sender")
    return status


if __name__ == "__main__":
    sys.exit(main(os.environ, date.today()))
