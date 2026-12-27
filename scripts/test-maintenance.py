#!/usr/bin/env python3
"""Behaviour test for maintenance.py (#997, #540). Offline and stdlib-only: `gh`, the sites and
the token call are faked, so nothing on GitHub or in a cluster is touched.

Run by `task repo:maintenance` -> `task repo:lint`.
"""

import contextlib
import importlib.util
import io
import json
import socket
import ssl
import unittest
import urllib.error
from datetime import date, timedelta
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
spec = importlib.util.spec_from_file_location("maintenance", ROOT / "scripts" / "maintenance.py")
m = importlib.util.module_from_spec(spec)
spec.loader.exec_module(m)

ENV = {"GITHUB_REPOSITORY": "owner/repo", "GITHUB_REPOSITORY_OWNER": "Owner",
       "RUN_URL": "https://github.test/run/1", "TOKEN_STATE": "2027-12-01", "KEEPALIVE": "success"}
TODAY = date(2026, 12, 1)
INTERVAL = {"id": "k8s", "title": "Update Kubernetes", "every_months": 3, "first": "2027-03-01",
            "runbook": "docs/x.md"}
FIXED = {"id": "domain", "title": "Renew the domain", "date": "2027-09-29", "remind_days": 30,
         "runbook": "docs/x.md"}
BOT = {"login": "github-actions[bot]"}


class GitHub:
    """Issues, comments and cluster-ops runs, as the REST API gives them."""

    def __init__(self):
        self.issues, self.comments, self.runs, self.broken = {}, {}, [], ""
        self.started = []  # run_started_at per run; by default the list is newest first
        self.today = TODAY

    def __call__(self, method, path, payload=None):
        if self.broken and self.broken in path:
            raise OSError("GitHub unreachable")
        if "/workflows/cluster-ops.yml/runs" in path:
            started = self.started or [f"2026-11-{30 - i:02}" for i in range(len(self.runs))]
            return {"workflow_runs": [{"id": i, "run_started_at": s} for i, s in enumerate(started)]}
        if path.endswith("/jobs"):
            name, conclusion, *runner = self.runs[int(path.split("/")[-2])]
            return {"jobs": [{"name": "validate & route", "conclusion": "success"},
                             {"name": name, "conclusion": conclusion,
                              "runner_id": runner[0] if runner else 0}]}
        if "/comments" in path:
            number = int(path.split("/")[-2])
            if method == "POST":
                self.comments.setdefault(number, []).append({"user": BOT, **payload})
            return self.comments.get(number, [])
        if method == "GET":
            assert "state=all" in path and "creator=github-actions" in path, path
            page = int(path.rsplit("page=", 1)[1])
            return list(self.issues.values())[(page - 1) * 100:page * 100]
        if method == "POST":
            return self.add(**payload)
        number = int(path.rsplit("/", 1)[1])
        issue = self.issues[number]
        if payload.get("state") == "closed":
            issue["closed_at"] = f"{self.today}T10:00:00Z"
        issue.update(payload)
        return issue

    def add(self, **issue):
        number = len(self.issues) + 1
        self.issues[number] = {"number": number, "state": "open", "closed_at": None,
                               "created_at": f"{self.today}T06:00:00Z", **issue}
        return self.issues[number]

    def close(self, day):
        for issue in self.open:
            issue.update(state="closed", closed_at=f"{day}T10:00:00Z")

    @property
    def open(self):
        return [i for i in self.issues.values() if i["state"] == "open"]


class Base(unittest.TestCase):
    def setUp(self):
        self.github = GitHub()
        self.sites = {}

    def run_maintenance(self, tasks=(), today=TODAY, hosts=None, **env):
        self.github.today = today
        out = io.StringIO()
        with contextlib.redirect_stdout(out):
            code = m.run(list(tasks), hosts or {}, {**ENV, **env}, today, self.github,
                         lambda host, _: self.sites.get(host))
        self.out = out.getvalue()
        return code


class Due(Base):
    def test_not_due_opens_nothing(self):
        self.assertEqual(self.run_maintenance([INTERVAL, FIXED]), 0)
        self.assertEqual(self.github.issues, {})

    def test_due_opens_one_assigned_issue(self):
        self.assertEqual(self.run_maintenance([INTERVAL], date(2027, 3, 1)), 0)
        self.run_maintenance([INTERVAL], date(2027, 3, 2))
        [issue] = self.github.open
        self.assertEqual(issue["title"], "Maintenance due: Update Kubernetes")
        self.assertEqual(issue["assignees"], ["Owner"])
        self.assertIn("2027-03-01", issue["body"])
        self.assertIn("https://github.com/owner/repo/blob/main/docs/x.md", issue["body"])
        self.assertEqual(self.github.comments, {})

    def test_one_reminder_14_days_after_the_issue_opened(self):
        self.run_maintenance([FIXED], date(2027, 8, 30))
        self.run_maintenance([FIXED], date(2027, 9, 12))
        self.assertEqual(self.github.comments, {})
        self.run_maintenance([FIXED], date(2027, 9, 13))  # before the domain ends
        self.run_maintenance([FIXED], date(2027, 9, 14))
        self.assertEqual(len(self.github.comments[1]), 1)

    def test_an_outsiders_comment_does_not_silence_the_reminder(self):
        self.run_maintenance([INTERVAL], date(2027, 3, 1))
        self.github.comments[1] = [{"user": {"login": "someone"}, "body": m.LATE}]
        self.run_maintenance([INTERVAL], date(2027, 3, 15))
        self.assertEqual(len(self.github.comments[1]), 2)

    def test_closed_means_done_and_due_again_after_the_interval(self):
        self.run_maintenance([INTERVAL], date(2027, 3, 1))
        self.github.close(date(2027, 4, 30))
        self.run_maintenance([INTERVAL], date(2027, 7, 29))
        self.assertEqual(self.github.open, [])
        self.run_maintenance([INTERVAL], date(2027, 7, 30))
        self.assertIn("2027-07-30", self.github.open[0]["body"])

    def test_fixed_date_reminds_ahead_and_reopens_until_the_date_changes(self):
        self.run_maintenance([FIXED], date(2027, 8, 29))
        self.assertEqual(self.github.open, [])
        self.run_maintenance([FIXED], date(2027, 8, 30))
        self.github.close(date(2027, 9, 1))
        self.run_maintenance([FIXED], date(2027, 9, 2))
        self.assertEqual(len(self.github.open), 1)
        self.github.close(date(2027, 9, 2))
        self.run_maintenance([{**FIXED, "date": "2028-09-29"}], date(2027, 9, 3))
        self.assertEqual(self.github.open, [])

    def test_more_than_a_page_of_issues(self):
        self.run_maintenance([INTERVAL], date(2027, 3, 1))
        self.github.close(date(2027, 3, 1))
        done = self.github.issues.pop(1)
        for _ in range(100):
            self.github.add(title="other", body="")
        self.github.issues[1000] = done
        before = len(self.github.issues)
        self.run_maintenance([INTERVAL], date(2027, 3, 2))
        self.assertEqual(len(self.github.issues), before)

    def test_github_unreachable_is_an_error(self):
        self.github.broken = "issues?"
        self.assertRaises(OSError, self.run_maintenance, [INTERVAL])

    def test_a_bad_row_or_a_refused_call_does_not_stop_the_others(self):
        bad = {"id": "bad", "title": "Bad", "runbook": "docs/x.md"}
        self.run_maintenance([INTERVAL], date(2027, 3, 1))
        self.github.broken = "/1/comments"  # the reminder of the first row is refused
        other = {**INTERVAL, "id": "other", "title": "Other"}
        self.assertEqual(self.run_maintenance([bad, INTERVAL, other], date(2027, 3, 15)), 1)
        self.assertEqual(sorted(i["title"] for i in self.github.open),
                         ["Maintenance due: Other", "Maintenance due: Update Kubernetes",
                          "The maintenance check is broken"])
        body = self.github.open[-1]["body"]
        self.assertIn("`bad`", body)
        self.assertIn("`k8s`", body)

    def test_the_table_in_the_repository(self):
        tasks = json.loads((ROOT / ".github" / "maintenance.json").read_text(encoding="utf-8"))
        self.assertEqual(len({t["id"] for t in tasks}), len(tasks))
        for task in tasks:
            date.fromisoformat(task.get("date") or task["first"])
            path, _, anchor = task["runbook"].partition("#")
            text = (ROOT / path).read_text(encoding="utf-8").lower()
            headings = [line.lstrip("# ").replace(" ", "-") for line in text.splitlines()
                        if line.startswith("#")]
            self.assertTrue(not anchor or anchor in headings, task["runbook"])


class Sites(Base):
    HOSTS = {"staging": {"appHost": "app.test", "authHost": "auth.test",
                         "adminHost": "admin.test"}}

    def check(self):
        return self.run_maintenance(hosts=self.HOSTS)

    def test_a_problem_opens_updates_and_closes_one_issue(self):
        self.sites = {"app.test": "no DNS record"}
        self.assertEqual(self.check(), 1)
        self.check()
        [issue] = self.github.open
        self.assertIn("app.test", issue["body"])
        self.assertNotIn("auth.test", issue["body"])
        self.assertEqual(self.github.comments, {})
        self.sites["auth.test"] = "no answer"
        self.check()
        self.assertEqual(len(self.github.comments[1]), 1)
        self.sites = {}
        self.assertEqual(self.check(), 0)
        self.assertEqual(self.github.open, [])

    def test_an_outsiders_issue_is_not_ours(self):
        # The API filter by creator leaves it out; a bot issue without our marker is not ours.
        self.github.add(title="The staging site or its certificate needs attention", body="x")
        self.sites = {"app.test": "no answer"}
        self.check()
        self.assertEqual(self.github.issues[1]["body"], "x")
        self.assertEqual(len(self.github.issues), 2)

    def test_a_missing_host_is_a_fault(self):
        for missing in m.HOSTS:
            self.github = GitHub()
            hosts = {"staging": {h: v for h, v in self.HOSTS["staging"].items() if h != missing}}
            self.assertEqual(self.run_maintenance(hosts=hosts), 1, missing)
            self.assertIn(f"`{missing}`", self.github.open[0]["body"])

    def test_a_run_cancelled_halfway_is_checked(self):
        self.sites = {"app.test": "no DNS record"}
        self.github.runs = [("scale-up staging cluster", "cancelled", 7),
                            ("scale-down staging cluster", "success")]
        self.assertEqual(self.check(), 1)

    def test_a_run_cancelled_before_it_started_does_not_count(self):
        self.sites = {"app.test": "no DNS record"}
        self.github.runs = [("scale-up staging cluster", "cancelled"),
                            ("scale-down staging cluster", "success")]
        self.assertEqual(self.check(), 0)

    def test_paused_is_not_checked_and_not_a_fault(self):
        self.sites = {"app.test": "no DNS record"}
        for action in ("scale-down", "down"):
            self.github.runs = [(f"{action} staging cluster", "success")]
            self.assertEqual(self.check(), 0, action)
            self.assertIn("paused", self.out)
        self.assertEqual(self.github.issues, {})

    def test_anything_else_is_checked(self):
        self.sites = {"app.test": "no DNS record"}
        for runs in ([], [("scale-up staging cluster", "failure")],
                     [("up staging cluster", "success")],
                     [("scale-down staging cluster", "failure")],
                     [("scale-up staging cluster", "failure"),
                      ("scale-down staging cluster", "success")],
                     [("down prod cluster", "success")],
                     [("run", "skipped"), ("up staging cluster", "success")]):
            self.github.runs = runs
            self.assertEqual(self.check(), 1, runs)

    def test_prod_is_absent_while_its_hosts_are_examples(self):
        self.sites = {"app.example": "no DNS record", "prod.test": "no answer"}
        self.assertEqual(self.run_maintenance(hosts={"prod": {"appHost": "app.example"}}), 0)
        self.assertIn("absent", self.out)
        self.assertEqual(self.run_maintenance(hosts={"prod": {"appHost": "prod.test"}}), 1)

    def test_the_run_that_started_last_counts(self):
        self.sites = {"app.test": "no answer"}
        # A run that was made first and run again later.
        self.github.runs = [("scale-down staging cluster", "success"),
                            ("scale-up staging cluster", "success")]
        self.github.started = ["2026-11-02", "2026-11-03"]
        self.assertEqual(self.check(), 1)

    def test_unknown_cluster_state_is_a_broken_check(self):
        self.github.broken = "cluster-ops.yml"
        self.assertEqual(self.check(), 1)
        [issue] = self.github.open
        self.assertEqual(issue["title"], "The maintenance check is broken")


class Probe(unittest.TestCase):
    def probe(self, left=60, status=200, errors=(), error=None, lifetime=90):
        errors = [error] * 3 if error else list(errors)
        self.tries = 0

        def fetch(host):
            self.tries += 1
            if errors:
                raise errors.pop(0)
            end = TODAY + timedelta(left)
            start = end - timedelta(lifetime)
            return (*(day.strftime("%b %d 12:00:00 %Y GMT") for day in (start, end)), status)

        return m.probe("app.test", TODAY, fetch, lambda seconds: None)

    def test_the_limit_follows_the_lifetime(self):
        # cert-manager renews with a third of the lifetime left; the warning comes at a quarter.
        for lifetime, renewal, first in ((90, 30, 22), (64, 21, 16), (45, 15, 11)):
            self.assertIsNone(self.probe(renewal, lifetime=lifetime), lifetime)
            self.assertIsNone(self.probe(first + 1, lifetime=lifetime), lifetime)
            for left in (first, first - 1):
                self.assertIn(str(TODAY + timedelta(left)),
                              self.probe(left, lifetime=lifetime) or "", lifetime)

    def test_failures(self):
        gone = socket.gaierror(socket.EAI_NONAME, "")
        self.assertIn("no DNS record", self.probe(error=gone))
        later = self.probe(error=socket.gaierror(socket.EAI_AGAIN, ""))
        self.assertIn("DNS did not answer", later)
        self.assertIn("certificate", self.probe(error=ssl.SSLCertVerificationError()))
        self.assertIn("no answer", self.probe(error=TimeoutError()))
        self.assertIn("503", self.probe(status=503))
        self.assertIn("404", self.probe(status=404))
        self.assertIsNone(self.probe(status=302))

    def test_three_tries_before_a_fault(self):
        self.assertIsNone(self.probe(errors=[TimeoutError()] * 2))
        self.probe(error=TimeoutError())
        self.assertEqual(self.tries, 3)


class Token(unittest.TestCase):
    def state(self, headers=None, error=None, token="t0ken"):
        def fetch(value):
            if error:
                raise error
            return headers or {}

        return m.token_state(token, fetch)

    def test_states(self):
        header = {"github-authentication-token-expiration": "2027-07-20 23:28:41 UTC"}
        self.assertEqual(self.state(header), "2027-07-20")
        self.assertEqual(self.state(), "none")
        self.assertEqual(self.state(token=""), "missing")
        refused = urllib.error.HTTPError("u", 401, "no", {}, None)
        self.assertEqual(self.state(error=refused), "rejected")
        self.assertEqual(self.state(error=OSError("t0ken")), "unknown")


class Conditions(Base):
    def test_token(self):
        for state, problem in (("none", True), ("2027-01-01", False), ("2026-12-31", True),
                               ("missing", True), ("rejected", True), ("unknown", True), ("", True)):
            self.github = GitHub()
            self.assertEqual(self.run_maintenance(TOKEN_STATE=state), int(problem), state)
            self.assertEqual(len(self.github.open), int(problem), state)
            for issue in self.github.open:
                self.assertNotIn("GITOPS", issue["body"] + issue["title"])

    def test_no_expiry_date_is_named(self):
        self.run_maintenance(TOKEN_STATE="none")
        self.assertIn("GitHub gave no expiry date", self.github.open[0]["body"])

    def test_an_unchanged_check_issue_is_reminded_once(self):
        for days in (0, 13, 14, 15):
            self.run_maintenance(today=TODAY + timedelta(days), TOKEN_STATE="missing")
        self.assertEqual(len(self.github.comments[1]), 1)

    def test_failed_keep_alive(self):
        self.assertEqual(self.run_maintenance(KEEPALIVE="failure"), 1)
        self.assertEqual(self.run_maintenance(), 0)
        self.assertEqual(self.github.open, [])

    def test_email_key(self):
        def report(result):
            with contextlib.redirect_stdout(io.StringIO()):
                return m.email(result, ENV, self.github.today, self.github)

        self.assertEqual(report("success"), 0)
        self.assertEqual(self.github.issues, {})
        for result in ("failure", "cancelled", "skipped"):
            self.assertEqual(report(result), 1)
        self.assertEqual(len(self.github.open), 1)
        report("success")
        self.assertEqual(self.github.open, [])


if __name__ == "__main__":
    unittest.main()
