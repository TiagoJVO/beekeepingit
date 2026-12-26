#!/usr/bin/env python3
"""Behaviour test for check-email-login.py (#417, NFR-SEC-1). Offline and stdlib-only: the SMTP
client is replaced, so no relay and no key are involved.

Run by `task repo:email-login-check` -> `task repo:lint`.
"""

import contextlib
import importlib.util
import io
import smtplib
import unittest
from datetime import date
from pathlib import Path
from unittest import mock

SCRIPT = Path(__file__).resolve().parent / "check-email-login.py"
spec = importlib.util.spec_from_file_location("check_email_login", SCRIPT)
check = importlib.util.module_from_spec(spec)
spec.loader.exec_module(check)

ENV = {
    "SMTP_HOST": "relay.test",
    "SMTP_PORT": "2587",
    "SMTP_FROM": "no-reply@mail.test",
    "SMTP_USERNAME": "project-id",
    "SMTP_PASSWORD": "relay-k3y",
    "KEY_EXPIRES": "2027-12-01",
}
TODAY = date(2026, 12, 1)


class Relay:
    """Records the conversation; `fail` names the step that goes wrong."""

    def __init__(self, fail=None):
        self.fail, self.steps = fail, []

    def __call__(self, host, port, timeout):
        self.steps.append(f"connect {host}:{port}")
        if self.fail == "connect":
            raise ConnectionRefusedError("relay-k3y must not be printed")
        return self

    def starttls(self, context):
        assert context.check_hostname
        self.steps.append("STARTTLS")

    def login(self, user, password):
        self.steps.append("AUTH")
        if self.fail == "AUTH":
            raise smtplib.SMTPAuthenticationError(535, b"bad login project-id relay-k3y")

    def mail(self, sender):
        self.steps.append(f"MAIL {sender}")
        return (550, b"sender refused") if self.fail == "MAIL FROM" else (250, b"ok")

    def rset(self):
        self.steps.append("RSET")

    def close(self):
        self.steps.append("close")

    def rcpt(self, *a):
        raise AssertionError("no email may be sent")

    data = sendmail = send_message = rcpt


class CheckEmailLogin(unittest.TestCase):
    def run_check(self, fail=None, **env):
        relay, out = Relay(fail), io.StringIO()
        with mock.patch.object(smtplib, "SMTP", relay), contextlib.redirect_stdout(out):
            code = check.main({**ENV, **env}, TODAY)
        for secret in ("relay-k3y", "project-id"):
            self.assertNotIn(secret, out.getvalue())
        return code, relay.steps, out.getvalue()

    def test_logs_in_and_names_the_sender_without_sending(self):
        code, steps, _ = self.run_check()
        self.assertEqual(code, 0)
        self.assertEqual(
            steps,
            ["connect relay.test:2587", "STARTTLS", "AUTH", "MAIL no-reply@mail.test", "RSET", "close"],
        )

    def test_a_failure_names_the_step_and_code_only(self):
        for fail, want in (
            ("connect", "step=connect code=none"),
            ("AUTH", "step=AUTH code=535"),
            ("MAIL FROM", "step=MAIL FROM code=550"),
        ):
            with self.subTest(fail=fail):
                code, _, out = self.run_check(fail)
                self.assertEqual(code, 1)
                self.assertIn(want, out)

    def test_a_missing_login_fails_without_connecting(self):
        for name in ("SMTP_USERNAME", "SMTP_PASSWORD"):
            with self.subTest(name=name):
                code, steps, out = self.run_check(**{name: ""})
                self.assertEqual((code, steps), (1, []))
                self.assertIn("step=config", out)

    def test_fewer_than_30_days_left_fails(self):
        self.assertEqual(self.run_check(KEY_EXPIRES="2026-12-31")[0], 0)  # 30 days
        code, _, out = self.run_check(KEY_EXPIRES="2026-12-30")
        self.assertEqual(code, 1)
        self.assertIn("expires in 29 days", out)

    def test_without_an_expiry_date_the_relay_is_not_in_use(self):
        for env in ({}, {"SMTP_USERNAME": "", "SMTP_PASSWORD": ""}):
            with self.subTest(env=env):
                code, steps, out = self.run_check(KEY_EXPIRES="", **env)
                self.assertEqual((code, steps), (0, []))
                self.assertIn("not in use", out)

    def test_a_malformed_expiry_fails(self):
        self.assertEqual(self.run_check(KEY_EXPIRES="next year")[0], 1)


if __name__ == "__main__":
    unittest.main()
