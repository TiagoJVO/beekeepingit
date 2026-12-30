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
    """Issues, comments, workflows and their runs, as the REST API gives them."""

    def __init__(self):
        self.issues, self.comments, self.runs, self.broken = {}, {}, [], ""
        self.started = []  # run_started_at per run; by default the list is newest first
        self.ended = None  # the day every run's job ended
        self.today = TODAY
        self.weekly, self.asked = {}, []  # per workflow file: what differs from a healthy one

    def workflow(self, path):
        self.asked.append(path)
        name = path.split("/actions/workflows/")[1].split("/")[0]
        check = {"state": "active", "created_at": date(2026, 1, 1),
                 "runs": [("schedule", "success", self.today)], **self.weekly.get(name, {})}
        if "/runs" not in path:
            return {"state": check["state"], "created_at": f"{check['created_at']}T05:00:00Z"}
        return {"workflow_runs": [  # no conclusion: not completed yet
            {"event": event, "conclusion": conclusion, "run_started_at": f"{day}T05:00:00Z",
             "status": "completed" if conclusion else "in_progress"}
            for event, conclusion, day in check["runs"]]}

    def __call__(self, method, path, payload=None):
        if self.broken and self.broken in path:
            raise OSError("GitHub unreachable")
        if "/workflows/cluster-ops.yml/runs" in path:
            started = self.started or [f"2026-11-{30 - i:02}" for i in range(len(self.runs))]
            return {"workflow_runs": [{"id": i, "run_started_at": s} for i, s in enumerate(started)]}
        if "/actions/workflows/" in path:
            return self.workflow(path)
        if path.endswith("/jobs"):
            name, conclusion, *runner = self.runs[int(path.split("/")[-2])]
            return {"jobs": [{"name": "validate & route", "conclusion": "success"},
                             {"name": name, "conclusion": conclusion,
                              "completed_at": self.ended and f"{self.ended}T08:00:00Z",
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
        self.sync = {}  # per app host: what is wrong with PowerSync
        self.nightly = {}  # per app host: what nightly_jobs answers, "" by default

    def run_maintenance(self, tasks=(), today=TODAY, hosts=None, **env):
        self.github.today = today
        out = io.StringIO()
        with contextlib.redirect_stdout(out):
            code = m.run(list(tasks), hosts or {}, {**ENV, **env}, today, self.github,
                         lambda host, _: self.sites.get(host), self.sync.get,
                         lambda host: self.nightly.get(host, ""))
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

    def test_powersync_that_is_not_ready_is_one_more_line_of_the_site_issue(self):
        self.sync = {"app.test": "PowerSync is not ready"}
        self.assertEqual(self.check(), 1)
        [issue] = self.github.open
        self.assertEqual(issue["title"], "The staging site or its certificate needs attention")
        self.assertIn("- `app.test/sync-stream`: PowerSync is not ready", issue["body"])
        self.sites = {"auth.test": "no answer"}
        self.check()
        [issue] = self.github.open
        self.assertIn("auth.test", issue["body"])
        self.sites, self.sync = {}, {}
        self.assertEqual(self.check(), 0)
        self.assertEqual(self.github.open, [])

    def test_powersync_is_not_asked_behind_an_app_host_that_fails(self):
        self.sites, self.sync = {"app.test": "no answer"}, {"app.test": "PowerSync is not ready"}
        self.check()
        self.assertNotIn("sync-stream", self.github.open[0]["body"])

    def test_powersync_is_not_asked_on_a_paused_cluster(self):
        self.sync = {"app.test": "PowerSync is not ready"}
        self.github.runs = [("scale-down staging cluster", "success")]
        self.assertEqual(self.check(), 0)

    def test_a_late_nightly_job_has_its_own_issue_which_closes(self):
        self.nightly = {"app.test": "A job is late."}
        self.assertEqual(self.check(), 1)
        [issue] = self.github.open
        self.assertEqual(issue["title"], "The staging nightly erasure or compaction is late")
        self.assertIn("#a-nightly-job-is-late", issue["body"])
        self.nightly = {}
        self.assertEqual(self.check(), 0)
        self.assertEqual(self.github.open, [])

    def test_nightly_jobs_are_not_judged_on_a_paused_or_just_started_cluster(self):
        self.nightly = {"app.test": "A job is late."}
        self.github.runs = [("scale-down staging cluster", "success")]
        self.assertEqual(self.check(), 0)
        self.github.runs, self.github.ended = [("scale-up staging cluster", "success")], TODAY
        self.assertEqual(self.check(), 0)
        self.assertEqual(self.github.open, [])
        self.github.ended = TODAY - timedelta(1)
        self.assertEqual(self.check(), 1)

    def test_an_open_issue_stays_while_the_nightly_jobs_are_not_looked_at(self):
        self.nightly = {"app.test": "A job is late."}
        self.check()
        for self.nightly, self.sites in (({"app.test": None}, {}), ({}, {"app.test": "no answer"})):
            self.check()
            self.assertIn("The staging nightly erasure or compaction is late",
                          [i["title"] for i in self.github.open])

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

    def test_the_effective_runs(self):
        self.github.runs = [("run", "skipped"), ("scale-up staging cluster", "failure"),
                            ("scale-down staging cluster", "success")]
        runs = m.cluster_runs(ENV, "staging", self.github)
        self.assertEqual([(off, conclusion) for off, conclusion, _ in runs],
                         [(False, "failure"), (True, "success")])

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


class Weekly(Base):
    def check(self, *runs, days=0, name="backup-drill.yml", **other):
        self.github.weekly[name] = {"runs": list(runs), **other}
        return self.run_maintenance(today=TODAY + timedelta(days))

    def assert_one_quiet_issue(self, *words):
        [issue] = self.github.open
        for word in words:
            self.assertIn(word, issue["body"])
        self.assertEqual(self.github.comments, {})

    def test_a_failed_run_opens_one_issue_and_a_later_success_closes_it(self):
        failed = ("schedule", "failure", date(2026, 11, 30))
        self.assertEqual(self.check(failed), 1)
        self.check(failed, days=1)
        self.assert_one_quiet_issue("2026-11-30", "#a-weekly-check-fails-or-is-off")
        self.assertEqual(self.github.open[0]["title"], "The backup drill needs attention")
        self.assertEqual(self.github.open[0]["assignees"], ["Owner"])
        self.assertEqual(self.check(failed, ("schedule", "success", TODAY), days=2), 0)
        self.assertEqual(self.github.open, [])

    def test_each_check_is_read_from_its_repository(self):
        for name in ("backup-drill.yml", "minio-image.yml", "deploy-token.yml"):
            self.github.weekly[name] = {"runs": [("schedule", "cancelled", TODAY)]}
        self.run_maintenance()
        self.assertEqual(sorted(i["title"] for i in self.github.open),
                         ["The MinIO image check needs attention",
                          "The backup drill needs attention",
                          "The deploy token check needs attention"])
        for repo, name in (("owner/repo", "backup-drill.yml"),
                           ("TiagoJVO/beekeepingit-gitops", "minio-image.yml"),
                           ("TiagoJVO/beekeepingit-gitops", "deploy-token.yml")):
            self.assertIn(f"repos/{repo}/actions/workflows/{name}", self.github.asked)
        # A filter on the status would hide a run that has not ended.
        self.assertNotIn("status=", "".join(self.github.asked))
        runs = [path for path in self.github.asked if "/runs" in path]
        self.assertEqual(len(runs), 4)  # and the backup watch
        for path in runs:
            self.assertIn("branch=main", path)

    def test_a_switched_off_schedule_is_reported_although_the_last_run_passed(self):
        for state in ("disabled_inactivity", "disabled_manually"):
            self.github = GitHub()
            self.check(("schedule", "success", TODAY), name="minio-image.yml", state=state)
            self.assert_one_quiet_issue(state)

    def test_no_run_for_more_than_10_days(self):
        self.assertEqual(self.check(("schedule", "success", date(2026, 11, 21))), 0)
        self.assertEqual(self.github.issues, {})
        old = ("schedule", "success", date(2026, 11, 20))
        self.assertEqual(self.check(old), 1)
        self.check(old, days=1)  # the date, not the age: no comment on the second day
        self.assert_one_quiet_issue("2026-11-20")

    def test_never_ran_counts_once_the_workflow_is_over_10_days_old(self):
        self.assertEqual(self.check(created_at=date(2026, 11, 21)), 0)
        self.assertEqual(self.github.issues, {})
        self.assertEqual(self.check(created_at=date(2026, 11, 20)), 1)
        self.check(created_at=date(2026, 11, 20), days=1)
        self.assert_one_quiet_issue("never ran", "2026-11-20")

    def test_a_pull_request_run_is_ignored(self):
        good, bad = ("schedule", "success", date(2026, 11, 30)), ("schedule", "failure", TODAY)
        # A fork may call its branch `main`, so the branch filter is not enough.
        self.assertEqual(self.check(good, ("pull_request", "failure", TODAY)), 0)
        self.assertEqual(self.check(bad, ("pull_request", "success", TODAY)), 1)

    def test_a_push_does_not_count(self):
        newer = ("push", "success", TODAY)
        for runs in ([("schedule", "failure", date(2026, 11, 30)), newer],
                     [("schedule", "success", date(2026, 11, 1)), newer]):
            self.github = GitHub()
            self.assertEqual(self.check(*runs), 1, runs)
        self.github = GitHub()
        self.assertEqual(self.check(("push", "failure", TODAY), created_at=TODAY), 0)
        self.assertEqual(self.check(("schedule", "success", date(2026, 11, 30)),
                                    ("push", "failure", TODAY)), 0)
        self.assertEqual(self.github.issues, {})

    def test_a_run_by_hand_counts(self):
        failed = ("schedule", "failure", date(2026, 11, 30))
        self.assertEqual(self.check(failed), 1)
        self.assertEqual(self.check(failed, ("workflow_dispatch", "success", TODAY)), 0)
        self.assertEqual(self.github.open, [])

    def test_a_run_that_has_not_ended_leaves_the_issue_as_it_is(self):
        going = ("workflow_dispatch", None, TODAY)
        self.assertEqual(self.check(("schedule", "success", date(2026, 11, 1)), going), 0)
        self.assertEqual(self.github.issues, {})
        failed = ("schedule", "failure", date(2026, 11, 30))
        self.check(failed)
        body = self.github.open[0]["body"]
        self.assertEqual(self.check(failed, going), 0)
        self.assert_one_quiet_issue()
        self.assertEqual(self.github.open[0]["body"], body)

    def test_a_run_that_never_ends_is_reported_after_10_days(self):
        self.assertEqual(self.check(("schedule", None, date(2026, 11, 20))), 1)

    def test_an_unreadable_repository_does_not_stop_the_other(self):
        self.github.broken = "beekeepingit-gitops"
        self.assertEqual(self.check(("schedule", "failure", TODAY)), 1)
        self.assertEqual([i["title"] for i in self.github.open],
                         ["The backup drill needs attention", "The maintenance check is broken"])
        self.assertIn("minio-image.yml", self.github.open[1]["body"])


class BackupWatch(Base):
    def check(self, *runs, **other):
        self.github.weekly["backup-watch.yml"] = {"runs": list(runs), **other}
        return self.run_maintenance()

    def test_no_completed_scheduled_run_since_yesterday(self):
        yesterday, older = TODAY - timedelta(1), TODAY - timedelta(2)
        self.assertEqual(self.check(("schedule", "success", yesterday)), 0)
        self.assertEqual(self.github.issues, {})
        # A run by hand does not show that the schedule runs, and nor does one that has not ended.
        self.assertEqual(self.check(("schedule", "success", older),
                                    ("workflow_dispatch", "success", TODAY),
                                    ("schedule", None, TODAY)), 1)
        [issue] = self.github.open
        self.assertEqual(issue["title"], "The backup watch does not run")
        self.assertIn(str(older), issue["body"])
        self.assertIn("#the-backup-watch-does-not-run", issue["body"])
        self.assertEqual(self.check(("schedule", "success", TODAY)), 0)
        self.assertEqual(self.github.open, [])

    def test_a_run_that_failed_is_a_run(self):
        for conclusion in ("failure", "timed_out"):
            self.assertEqual(self.check(("schedule", conclusion, TODAY)), 0, conclusion)
        self.assertEqual(self.github.issues, {})

    def test_a_run_that_never_did_its_work_is_not(self):
        older = ("schedule", "success", TODAY - timedelta(2))
        for conclusion in ("startup_failure", "cancelled"):
            self.github = GitHub()
            self.assertEqual(self.check(("schedule", conclusion, TODAY), older), 1, conclusion)

    def test_switched_off_or_never_ran(self):
        self.assertEqual(self.check(created_at=TODAY - timedelta(1)), 0)
        self.assertEqual(self.check(created_at=TODAY - timedelta(2)), 1)
        self.github = GitHub()
        self.assertEqual(self.check(("schedule", "success", TODAY), state="disabled_manually"), 1)

    def test_the_heading_exists(self):
        text = (ROOT / "docs" / "operations" / "maintenance.md").read_text(encoding="utf-8")
        self.assertIn("\n## The backup watch does not run\n", text)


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


class SyncHealth(unittest.TestCase):
    def health(self, *answers):
        answers, self.asked = list(answers), []

        def fetch(host, path):
            self.asked.append((host, path))
            answer = answers[min(len(self.asked), len(answers)) - 1]
            if isinstance(answer, Exception):
                raise answer
            return answer

        return m.sync_health("app.test", fetch, lambda seconds: None)

    def test_ready(self):
        self.assertIsNone(self.health((200, b'{"ready": true, "started": true}')))
        self.assertEqual(self.asked, [("app.test", "/sync-stream/probes/liveness")])

    def test_anything_else_is_not(self):
        # A missing route answers 200 with the app's page.
        for answer in ((200, b"<!DOCTYPE html>"), (200, b'{"ready": false}'), (200, b"[true]"),
                       (200, b'{"ready": "true"}'), (400, b'{"ready": true}'),
                       (503, b"no available server"), TimeoutError()):
            self.assertIn("PowerSync", self.health(answer) or "", answer)
            self.assertEqual(len(self.asked), 3, answer)

    def test_one_good_try_is_enough(self):
        self.assertIsNone(self.health(TimeoutError(), (200, b'{"ready": true}')))


class NightlyJobs(unittest.TestCase):
    def ask(self, *answers):
        answers = list(answers)

        def fetch(host, path):
            self.assertEqual(path, "/v1/organizations/purge-status")
            answer = answers.pop(0) if len(answers) > 1 else answers[0]
            if isinstance(answer, Exception):
                raise answer
            return answer

        return m.nightly_jobs("app.test", fetch, lambda _: None)

    def test_on_time_late_and_not_there(self):
        self.assertEqual(self.ask((200, b'{"overdue":false}')), "")
        self.assertIn("36 hours", self.ask((200, b'{"overdue":true}')))
        self.assertIsNone(self.ask((401, b'{}')))
        self.assertEqual(self.ask(OSError(), (200, b'{"overdue":false}')), "")

    def test_an_answer_that_cannot_be_read_is_a_fault(self):
        for answer in (OSError(), (500, b""), (200, b"<html>"), (200, b'{"overdue":"no"}'), (200, b"[]")):
            self.assertIn("could not be read", self.ask(answer), answer)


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
