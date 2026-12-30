#!/usr/bin/env python3
"""Behaviour test for backup-watch.py (#1024). Offline and stdlib-only: the store and `gh` are
faked, so nothing on GitHub or at Scaleway is touched.

Run by `task repo:backup-watch` -> `task repo:lint`.
"""

import contextlib
import http.server
import importlib.util
import io
import json
import os
import subprocess
import sys
import tempfile
import threading
import unittest
import unittest.mock
import urllib.parse
from datetime import datetime, timedelta, timezone
from pathlib import Path
from xml.sax.saxutils import escape

ROOT = Path(__file__).resolve().parent.parent
spec = importlib.util.spec_from_file_location("backup_watch", ROOT / "scripts" / "backup-watch.py")
w = importlib.util.module_from_spec(spec)
spec.loader.exec_module(w)

NOW = datetime(2026, 12, 10, 12, 0, tzinfo=timezone.utc)
LONG_AGO = NOW - timedelta(30)
HOUR, MINUTE, SECOND = timedelta(hours=1), timedelta(minutes=1), timedelta(seconds=1)
ACCESS, SECRET = "SCWWATCHKEYID", "watch-secret-value"
ENV = {"GITHUB_REPOSITORY": "owner/repo", "GITHUB_REPOSITORY_OWNER": "Owner",
       "RUN_URL": "https://github.test/run/1",
       "STAGING_WATCH_ACCESS_KEY": ACCESS, "STAGING_WATCH_SECRET_KEY": SECRET,
       "STAGING_APP_KEY_EXPIRES": "2028-01-01",
       "STAGING_AUTHENTIK_KEY_EXPIRES": "2028-01-01", "STAGING_WATCH_KEY_EXPIRES": "2028-01-01"}


def stamp(when):
    return when.strftime("%Y-%m-%dT%H:%M:%S.000Z")


class Store:
    """An S3 bucket as ListObjectsV2 and GetObject answer, a page of `page` keys at a time."""

    def __init__(self):
        self.objects, self.asked, self.page = {}, [], 1000
        self.list_answers = []  # statuses given to the next listings, in place of the real answer
        self.read_status = 403

    def put(self, key, when, size=10):
        self.objects[key] = (when, size)

    def healthy(self, folder="1", base=NOW - 10 * HOUR, wal=NOW - 10 * MINUTE):
        for database in ("app", "authentik"):
            self.backup(database, folder, base)
            self.put(f"staging/{database}/{folder}/wals/0000000100000000/000000010000000000000001.gz",
                     wal)

    def backup(self, database, folder, when, data="data.tar.gz", size=10):
        under = f"staging/{database}/{folder}/base/{when:%Y%m%dT%H%M%S}"
        self.put(f"{under}/backup.info", when)
        if data:
            self.put(f"{under}/{data}", when - MINUTE, size)

    def __call__(self, url, headers, read=True):
        parts = urllib.parse.urlsplit(url)
        query = dict(urllib.parse.parse_qsl(parts.query, keep_blank_values=True))
        self.asked.append((parts.path, query, headers, read))
        if "list-type" not in query:
            return self.read_status, b""
        if self.list_answers:
            status = self.list_answers.pop(0)
            if status != 200:
                return status, (b"<Error><Code>AccessDenied</Code>"
                                b"<Message>body-that-must-not-be-printed</Message></Error>")
        prefix, after = query["prefix"], query.get("continuation-token", "")
        keys, folders = [], set()
        for key in sorted(self.objects):
            if key.startswith(prefix):
                rest = key[len(prefix):]
                if query.get("delimiter") and "/" in rest:
                    folders.add(prefix + rest.split("/")[0] + "/")
                elif key > after:
                    keys.append(key)
        page, more = keys[:self.page], len(keys) > self.page
        body = "".join(
            f"<Contents><Key>{escape(k)}</Key><LastModified>{stamp(self.objects[k][0])}"
            f"</LastModified><Size>{self.objects[k][1]}</Size></Contents>" for k in page)
        body += "".join(f"<CommonPrefixes><Prefix>{f}</Prefix></CommonPrefixes>"
                        for f in sorted(folders))
        if more:
            body += f"<NextContinuationToken>{escape(page[-1])}</NextContinuationToken>"
        return 200, (f'<ListBucketResult xmlns="http://s3.amazonaws.com/doc/2006-03-01/">'
                     f"<IsTruncated>{str(more).lower()}</IsTruncated>{body}</ListBucketResult>"
                     ).encode()


class GitHub:
    """cluster-ops runs as (action, conclusion, end), newest first, and the issues."""

    def __init__(self):
        self.runs, self.issues, self.comments, self.jobs_read = [], {}, {}, 0

    def __call__(self, method, path, payload=None):
        if "/workflows/cluster-ops.yml/runs" in path:
            return {"workflow_runs": [
                {"id": i, "run_started_at": stamp(run[2] - 5 * MINUTE)}
                for i, run in enumerate(self.runs)]}
        if path.endswith("/jobs"):
            self.jobs_read += 1
            action, conclusion, ended = self.runs[int(path.split("/")[-2])]
            return {"jobs": [{"name": f"{action} staging cluster", "conclusion": conclusion,
                              "completed_at": stamp(ended), "runner_id": 1}]}
        if "/comments" in path:
            number = int(path.split("/")[-2])
            if method == "POST":
                self.comments.setdefault(number, []).append(
                    {"user": {"login": "github-actions[bot]"}, **payload})
            return self.comments.get(number, [])
        if method == "GET":
            return list(self.issues.values())
        if method == "POST":
            number = len(self.issues) + 1
            self.issues[number] = {"number": number, "state": "open",
                                   "created_at": stamp(NOW), **payload}
            return self.issues[number]
        issue = self.issues[int(path.rsplit("/", 1)[1])]
        issue.update(payload)
        return issue


ON = {"enabled": True, "folder": "1"}
RESTORE = {"enabled": True, "folder": "2",
           "restore": {"from": "1", "targetTime": "2026-12-09T00:00:00Z"}}


class Base(unittest.TestCase):
    def setUp(self):
        self.store, self.github, self.waited = Store(), GitHub(), []

    def check(self, backups=ON, since=LONG_AGO, now=NOW, hosts=None, name="staging", bucket=None,
              **env):
        values = {"global": {"backups": backups} if backups is not None else {},
                  "gateway": hosts or {"appHost": "app.test"}}
        if bucket:
            values["postgres"] = {"backup": {"bucket": bucket}}
        self.notes = []
        problem = w.check(name, values, since, {**ENV, **env}, self.github, now, self.store,
                          self.waited.append, self.notes.append)
        return problem

    def log(self):
        return "\n".join(self.notes)


class Off(Base):
    def test_off_is_not_looked_at(self):
        for backups in (None, {}, {"enabled": False, "folder": "1"}):
            self.assertEqual(self.check(backups, STAGING_WATCH_ACCESS_KEY=""), "", backups)
        self.assertEqual(self.store.asked, [])

    def test_prod_with_example_hosts_is_absent(self):
        self.assertEqual(self.check(ON, name="prod", hosts={"appHost": "app.x.example"}), "")
        self.assertIn("absent", self.log())
        self.assertNotEqual(self.check(ON, name="prod", hosts={"appHost": "app.test"}), "")
        mixed = {"appHost": "app.test", "authHost": "auth.x.example"}
        self.assertNotEqual(self.check(ON, name="prod", hosts=mixed), "")

    def test_on_or_restoring_without_a_watch_key_is_a_fault(self):
        restoring = {**RESTORE, "enabled": False}
        for backups in (ON, restoring):
            for missing in ("STAGING_WATCH_ACCESS_KEY", "STAGING_WATCH_SECRET_KEY"):
                self.assertIn("watch key", self.check(backups, **{missing: ""}))
        self.assertEqual(self.store.asked, [])


class Listing(Base):
    def test_a_healthy_environment(self):
        self.store.healthy()
        self.assertEqual(self.check(), "")
        self.assertEqual(self.waited, [])

    def test_the_bucket_and_the_paths(self):
        self.store.healthy()
        self.check()
        paths = {path for path, *_ in self.store.asked}
        self.assertIn("/beekeepingit-backups-staging", paths)
        prefixes = {query.get("prefix") for _, query, *_ in self.store.asked}
        for database in ("app", "authentik"):
            for under in ("", "1/base/", "1/wals/"):
                self.assertIn(f"staging/{database}/{under}", prefixes)
        self.store.asked = []
        self.check(bucket="other-bucket")
        self.assertEqual(self.store.asked[0][0], "/other-bucket")

    def test_a_refused_listing_is_a_fault_after_three_tries(self):
        self.store.healthy()
        self.store.list_answers = [403, 403, 403]
        problem = self.check()
        self.assertIn("HTTP 403", problem)
        self.assertIn("AccessDenied", problem)
        self.assertEqual(self.waited, [10, 10])
        self.assertNotIn("body-that-must-not-be-printed", problem + self.log())

    def test_two_failed_tries_are_not_a_fault(self):
        self.store.healthy()
        self.store.list_answers = [500, 0]
        self.assertEqual(self.check(), "")

    def test_an_answer_that_is_no_listing_is_a_fault(self):
        problem = w.check("staging", {"global": {"backups": ON}}, LONG_AGO, ENV, self.github, NOW,
                          lambda url, headers, read=True: (200, b"<html>body</html>"),
                          lambda seconds: None, lambda line: None)
        self.assertIn("HTTP 200", problem)
        self.assertNotIn("body", problem)

    def test_more_than_a_page_of_keys(self):
        self.store.healthy(wal=NOW - 5 * HOUR)
        for i in range(1500):
            self.store.put(f"staging/app/1/wals/0000000100000000/{i:024d}.gz", NOW - 3 * HOUR)
        # The newest is on the second page.
        self.store.put("staging/app/1/wals/0000000100000009/z.gz", NOW - MINUTE)
        self.assertNotIn("`app`", self.check())
        self.assertTrue(any("continuation-token" in query for _, query, *_ in self.store.asked))

    def test_a_status_other_than_200_fails_whatever_the_body(self):
        self.store.healthy()

        def fetch(url, headers, read=True):
            return 500, self.store(url, headers)[1]

        problem = w.check("staging", {"global": {"backups": ON}}, LONG_AGO, ENV, self.github, NOW,
                          fetch, lambda seconds: None, lambda line: None)
        self.assertIn("listing the bucket failed (HTTP 500)", problem)

    def test_the_newest_is_by_time_not_by_name(self):
        self.store.healthy(base=NOW - 40 * HOUR, wal=NOW - 3 * HOUR)
        for database in ("app", "authentik"):
            under = f"staging/{database}/1"
            self.store.put(f"{under}/wals/0000000000000000/a.gz", NOW - MINUTE)
            self.store.put(f"{under}/base/20000101T000000/backup.info", NOW - HOUR)
            self.store.put(f"{under}/base/20000101T000000/data.tar", NOW - HOUR)
        self.assertEqual(self.check(), "")

    def test_only_folder_names_are_printed_from_the_bucket(self):
        self.store.healthy()
        for folder in ("old-7", "Not_A_Folder", "x" * 40):
            self.store.put(f"staging/app/{folder}/file", NOW)
        self.check()
        self.assertIn("other folders: old-7, and 2 more", self.log())
        self.assertNotIn("Not_A_Folder", self.log())
        self.assertNotIn("x" * 40, self.log())

    def test_other_folders_are_named_in_the_log_and_not_in_the_issue(self):
        self.store.healthy("2")
        self.store.healthy("1")
        self.store.healthy("old-7")
        self.assertEqual(self.check(RESTORE), "")
        self.assertIn("old-7", self.log())
        self.assertNotIn("folder `1`", self.log())

    def test_the_watch_key_must_not_read(self):
        # A name that is not there: an encrypted file may be refused for its key alone (400).
        self.store.healthy()
        for status in (200, 206, 400, 404, 500):
            self.store.read_status, self.store.asked = status, []
            self.assertIn(f"HTTP {status}", self.check(), status)
            reads = [a for a in self.store.asked if "list-type" not in a[1]]
            self.assertEqual({read for *_, read in reads}, {False})
        self.store.read_status, self.store.asked = 403, []
        self.assertEqual(self.check(), "")
        reads = {path for path, query, *_ in self.store.asked if "list-type" not in query}
        self.assertEqual({path.rsplit("/", 1)[0] for path in reads},
                         {f"/beekeepingit-backups-staging/staging/{d}" for d in ("app", "authentik")})
        for path in reads:
            self.assertNotIn(path.split("/", 2)[2], self.store.objects)

    def test_the_read_is_tried_in_an_empty_bucket_too(self):
        self.store.read_status = 404
        self.assertIn("not refused a read", self.check(since=NOW - MINUTE))


class KeyDates(Base):
    def test_within_30_days(self):
        self.store.healthy()
        for name, words in (("STAGING_APP_KEY_EXPIRES", "the app database's key"),
                            ("STAGING_AUTHENTIK_KEY_EXPIRES", "Authentik database's key"),
                            ("STAGING_WATCH_KEY_EXPIRES", "watch key")):
            self.assertEqual(self.check(**{name: "2027-01-10"}), "")  # 31 days
            for date in ("2027-01-09", "2026-12-01"):
                problem = self.check(**{name: date})
                self.assertIn(words, problem)
                self.assertIn(date, problem)

    def test_missing_or_unreadable(self):
        self.store.healthy()
        for value in ("", "never"):
            self.assertIn("STAGING_WATCH_KEY_EXPIRES",
                          self.check(STAGING_WATCH_KEY_EXPIRES=value))

    def test_also_while_paused_and_when_the_listing_fails(self):
        self.github.runs = [("scale-down", "success", NOW - HOUR)]
        self.assertIn("2026-12-11", self.check(STAGING_APP_KEY_EXPIRES="2026-12-11"))
        self.store.list_answers = [403] * 3
        self.assertIn("2026-12-11", self.check(STAGING_APP_KEY_EXPIRES="2026-12-11"))


class Times(Base):
    def test_paused_is_not_judged(self):
        self.github.runs = [("down", "success", NOW - HOUR)]
        self.assertEqual(self.check(), "")
        self.assertIn("paused", self.log())

    def test_the_base_backup_limit(self):
        self.store.healthy(base=NOW - 26 * HOUR + SECOND)
        self.assertEqual(self.check(), "")
        self.store = Store()
        self.store.healthy(base=NOW - 26 * HOUR)
        problem = self.check()
        for database in ("app", "authentik"):
            self.assertIn(f"`{database}`: the newest finished base backup", problem)
        self.assertNotIn("WAL", problem)

    def test_the_wal_limit(self):
        self.store.healthy(wal=NOW - HOUR + SECOND)
        self.assertEqual(self.check(), "")
        self.store = Store()
        self.store.healthy(wal=NOW - HOUR)
        problem = self.check()
        self.assertIn("`app`: the newest WAL file", problem)
        self.assertNotIn("base backup", problem)

    def test_each_database_counts(self):
        self.store.healthy()
        self.store.objects = {k: v for k, v in self.store.objects.items() if "authentik" not in k}
        problem = self.check()
        self.assertIn("`authentik`: no finished base backup", problem)
        self.assertIn("`authentik`: no WAL file", problem)
        self.assertNotIn("`app`", problem)

    def test_an_unfinished_base_backup_does_not_count(self):
        self.store.healthy(base=NOW - 30 * HOUR)
        for data, size in ((None, 10), ("data.tar.gz", 0), ("other", 10)):
            self.store.backup("app", "1", NOW - HOUR, data, size)
            self.assertIn("`app`: the newest finished base backup", self.check(), (data, size))
        self.store.put("staging/app/1/base/20261210T110000/data.tar", NOW - HOUR)
        self.assertNotIn("`app`", self.check())

    def test_the_time_runs_from_the_start(self):
        self.assertEqual(self.check(since=NOW - HOUR + SECOND), "")
        self.assertIn("grace until 2026-12-10 12:00:01 UTC", self.log())
        problem = self.check(since=NOW - HOUR)
        self.assertIn("no WAL file", problem)
        self.assertNotIn("base backup", problem)
        self.assertIn("base backup", self.check(since=NOW - 26 * HOUR))

    def test_old_files_after_a_new_start(self):
        self.store.healthy(base=NOW - 50 * HOUR, wal=NOW - 50 * HOUR)
        self.assertEqual(self.check(since=NOW - HOUR + SECOND), "")

    def test_the_grace_while_restoring_is_4_hours(self):
        self.assertEqual(self.check(RESTORE, since=NOW - 4 * HOUR + SECOND), "")
        problem = self.check(RESTORE, since=NOW - 4 * HOUR)
        self.assertIn("no finished base backup", problem)
        self.assertIn("no WAL file", problem)
        self.store.healthy("2", base=NOW - 25 * HOUR, wal=NOW - 59 * MINUTE)
        self.assertEqual(self.check(RESTORE), "")

    def test_no_time_rules_while_backups_are_off(self):
        self.assertEqual(self.check({**RESTORE, "enabled": False}), "")

    def test_an_up_after_a_pause_gives_the_wal_an_hour(self):
        for pause, resume in (("scale-down", "scale-up"), ("down", "up")):
            self.github.runs = [(resume, "success", NOW - HOUR + SECOND),
                                (pause, "success", NOW - 50 * HOUR)]
            self.assertEqual(self.check(since=NOW - 60 * HOUR), "", resume)
            self.assertIn("grace until", self.log())

    def test_a_pause_moves_the_base_backup_deadline_by_its_length(self):
        # 10 hours paused since the backup: due 36 hours after it.
        self.github.runs = [("scale-up", "success", NOW - 5 * HOUR),
                            ("scale-down", "success", NOW - 15 * HOUR)]
        self.store.healthy(base=NOW - 36 * HOUR + SECOND)
        self.assertEqual(self.check(), "")
        self.store = Store()
        self.store.healthy(base=NOW - 36 * HOUR)
        self.assertIn("base backup", self.check())
        # Only the part of a pause after the backup counts.
        self.github.runs = [("scale-up", "success", NOW - 30 * HOUR),
                            ("scale-down", "success", NOW - 90 * HOUR)]
        self.store = Store()
        self.store.healthy(base=NOW - 31 * HOUR)
        self.assertIn("base backup", self.check())

    def test_a_cluster_resumed_every_day_is_still_reported(self):
        # Up 9 hours a day. The last backup is three nights old.
        self.github.runs = [("scale-up", "success", NOW - 3 * HOUR)]
        for day in range(1, 6):
            self.github.runs += [("scale-down", "success", NOW - timedelta(day) + 6 * HOUR),
                                 ("scale-up", "success", NOW - timedelta(day) - 3 * HOUR)]
        self.store.healthy(base=NOW - timedelta(3) - 2 * HOUR)
        self.assertIn("base backup", self.check())
        self.store = Store()
        self.store.healthy(base=NOW - timedelta(1))
        self.assertEqual(self.check(), "")
        # Nor does it hide that there never was one.
        self.store = Store()
        self.assertIn("no finished base backup", self.check(since=NOW - timedelta(4)))

    def test_two_pauses_in_a_row_are_one(self):
        self.github.runs = [("scale-up", "success", NOW - 2 * HOUR),
                            ("down", "success", NOW - 12 * HOUR),
                            ("scale-down", "success", NOW - 22 * HOUR)]
        self.store.healthy(base=NOW - 46 * HOUR + SECOND)
        self.assertEqual(self.check(), "")

    def test_an_up_on_a_running_cluster_gives_no_grace(self):
        for runs in ([("up", "success", NOW - MINUTE)],
                     [("up", "success", NOW - MINUTE), ("up", "success", NOW - 50 * HOUR)],
                     [("up", "success", NOW - MINUTE), ("scale-down", "failure", NOW - 2 * HOUR)]):
            self.github.runs = runs
            self.assertIn("no WAL file", self.check(), runs)

    def test_the_resume_counts_not_a_later_up(self):
        self.github.runs = [("up", "success", NOW - MINUTE),
                            ("scale-up", "success", NOW - 2 * HOUR),
                            ("scale-down", "success", NOW - 50 * HOUR)]
        self.assertIn("no WAL file", self.check())
        # A resume that failed first: the one that worked counts.
        self.github.runs = [("scale-up", "success", NOW - 30 * MINUTE),
                            ("scale-up", "failure", NOW - 3 * HOUR),
                            ("scale-down", "success", NOW - 50 * HOUR)]
        self.assertNotIn("WAL", self.check())

    def test_a_resume_that_only_failed_counts_from_its_last_try(self):
        self.github.runs = [("scale-up", "failure", NOW - 30 * MINUTE),
                            ("scale-up", "failure", NOW - 3 * HOUR),
                            ("scale-down", "success", NOW - 50 * HOUR)]
        self.assertNotIn("WAL", self.check())

    def test_a_resume_older_than_the_newest_base_backup_is_still_seen(self):
        self.github.runs = [("scale-up", "success", NOW - 30 * MINUTE),
                            ("scale-down", "success", NOW - 50 * HOUR)]
        self.store.healthy(base=NOW - 10 * MINUTE, wal=NOW - 51 * HOUR)
        self.assertEqual(self.check(), "")

    def test_times_are_shown_in_utc(self):
        summer = datetime(2026, 12, 10, 12, 30, tzinfo=timezone(HOUR))
        self.assertEqual(w.moment(summer), "2026-12-10 11:30:00 UTC")

    def test_old_runs_are_not_read(self):
        self.github.runs = [("up", "success", NOW - timedelta(days)) for days in range(1, 60)]
        self.check()
        self.assertLess(self.github.jobs_read, 8)

    def test_the_text_is_the_same_an_hour_later(self):
        self.store.healthy(base=NOW - 30 * HOUR, wal=NOW - 2 * HOUR)
        self.assertEqual(self.check(), self.check(now=NOW + HOUR))
        empty = Store()
        self.store = empty
        self.assertEqual(self.check(), self.check(now=NOW + HOUR))


class History(unittest.TestCase):
    """The real git, on a repository of JSON files: `yq` is what reads YAML in the workflow."""

    def setUp(self):
        # A git hook sets GIT_DIR, which `git -C` does not override: without this the commits
        # below would go into this repository.
        clean = {k: v for k, v in os.environ.items() if not k.startswith("GIT_")}
        patched = unittest.mock.patch.dict(os.environ, clean, clear=True)
        patched.start()
        self.addCleanup(patched.stop)
        self.folder = tempfile.TemporaryDirectory(ignore_cleanup_errors=True)
        self.addCleanup(self.folder.cleanup)
        self.git("init", "-q", "-b", "main")

    def git(self, *args, when="2026-12-01T00:00:00Z"):
        env = {**os.environ, "GIT_COMMITTER_DATE": when, "GIT_AUTHOR_DATE": "2026-01-01T00:00:00Z",
               "GIT_CONFIG_GLOBAL": os.devnull, "GIT_CONFIG_NOSYSTEM": "1"}
        subprocess.run(["git", "-C", self.folder.name, "-c", "user.name=t", "-c",
                        "user.email=t@example.invalid", "-c", "commit.gpgsign=false", *args],
                       check=True, env=env, capture_output=True)

    def commit(self, when, backups, other=""):
        path = Path(self.folder.name, "apps", "staging")
        path.mkdir(parents=True, exist_ok=True)
        values = {"global": {"backups": backups}, "other": other or when}
        (path / "beekeepingit-helmrelease.yaml").write_text(json.dumps({"spec": {"values": values}}))
        self.git("add", "-A")
        self.git("commit", "-q", "-m", when, when=when)

    def released(self):
        values, since = w.released(self.folder.name, "staging", json.loads)
        return values["global"]["backups"], since

    def test_since_the_first_commit_with_todays_value(self):
        self.commit("2026-12-01T00:00:00Z", ON)
        self.commit("2026-12-02T00:00:00Z", {"enabled": False})
        self.commit("2026-12-03T00:00:00Z", ON)
        self.commit("2026-12-04T00:00:00Z", dict(reversed(ON.items())))  # the same value
        self.assertEqual(self.released(), (ON, datetime(2026, 12, 3, tzinfo=timezone.utc)))

    def test_the_merge_counts_not_the_commit_on_the_branch(self):
        self.commit("2026-12-01T00:00:00Z", {"enabled": False})
        self.git("checkout", "-q", "-b", "change")
        self.commit("2026-12-02T00:00:00Z", ON)
        self.git("checkout", "-q", "main")
        self.git("merge", "-q", "--no-ff", "-m", "merge", "change", when="2026-12-05T00:00:00Z")
        self.assertEqual(self.released()[1], datetime(2026, 12, 5, tzinfo=timezone.utc))


class Look(Base):
    def look(self, released, **env):
        with tempfile.TemporaryDirectory() as folder:
            output, summary = Path(folder, "output"), Path(folder, "summary")
            out = io.StringIO()
            with contextlib.redirect_stdout(out):
                code = w.look("gitops", {**ENV, "GITHUB_OUTPUT": str(output),
                                         "GITHUB_STEP_SUMMARY": str(summary), **env},
                              self.github, NOW, self.store, self.waited.append, released)
            written = output.read_text(encoding="utf-8")
            self.summary = summary.read_text(encoding="utf-8")
        self.out = out.getvalue()
        self.assertTrue(written.startswith("problems="))
        self.assertEqual(written.count("\n"), 1)
        for text in (self.out, written, self.summary):
            self.assertNotIn(ACCESS, text)
            self.assertNotIn(SECRET, text)
        return code, json.loads(written.removeprefix("problems="))

    def test_one_line_of_json_and_no_secret(self):
        self.store.healthy("9", wal=NOW - 2 * HOUR)
        self.store.list_answers = []
        on = ({"global": {"backups": ON}}, LONG_AGO)
        code, problems = self.look(lambda gitops, name: on)
        self.assertEqual(code, 0)
        self.assertEqual(sorted(problems), ["prod", "staging"])
        self.assertIn("base backup", problems["staging"])
        self.assertIn("watch key", problems["prod"])
        self.assertIn("9", self.summary)

    def test_an_environment_that_cannot_be_read_is_left_out(self):
        def released(gitops, name):
            if name == "prod":
                raise OSError(SECRET)
            return {}, LONG_AGO

        code, problems = self.look(released)
        self.assertEqual((code, sorted(problems)), (1, ["staging"]))


class Report(Base):
    def report(self, problems, result="success"):
        env = {**ENV, "LOOK_RESULT": result,
               "PROBLEMS": problems if isinstance(problems, str) else json.dumps(problems)}
        with contextlib.redirect_stdout(io.StringIO()):
            return w.report(env, NOW.date(), self.github)

    def titles(self):
        return [i["title"] for i in self.github.issues.values() if i["state"] == "open"]

    def test_one_issue_per_environment_opens_and_closes(self):
        self.assertEqual(self.report({"staging": "- bad", "prod": ""}), 1)
        self.assertEqual(self.titles(), ["The staging database backups need attention"])
        body = self.github.issues[1]["body"]
        self.assertIn("<!-- maintenance:backup-staging -->", body)
        self.assertIn("docs/operations/backups.md#when-the-watch-reports-a-problem", body)
        self.report({"staging": "- bad", "prod": ""})
        self.assertEqual(self.github.comments, {})
        self.assertEqual(self.report({"staging": "", "prod": ""}), 0)
        self.assertEqual(self.titles(), [])

    def test_a_missing_or_incomplete_answer_leaves_the_issues_as_they_are(self):
        self.report({"staging": "- bad", "prod": ""})
        for problems, result in (("", "success"), ("{}", "success"), ("nonsense", "success"),
                                 ({"staging": None}, "success"), ("[1]", "failure")):
            self.assertEqual(self.report(problems, result), 1, (problems, result))
            self.assertEqual(self.titles(), ["The staging database backups need attention",
                                             "The backup watch is broken"])
        self.report({"staging": "- bad", "prod": ""})
        self.assertEqual(self.titles(), ["The staging database backups need attention"])

    def test_an_environment_that_was_checked_is_reported_when_the_other_was_not(self):
        self.assertEqual(self.report({"staging": "- bad"}, "failure"), 1)
        self.assertEqual(self.titles(), ["The staging database backups need attention",
                                         "The backup watch is broken"])
        self.report({"prod": "- bad"}, "failure")
        self.assertEqual(len(self.titles()), 3)  # staging left as it is
        self.report({"staging": "", "prod": ""}, "failure")
        self.assertEqual(self.titles(), ["The backup watch is broken"])

    def test_the_runbook_heading_exists(self):
        text = (ROOT / "docs" / "operations" / "backups.md").read_text(encoding="utf-8")
        self.assertIn("\n## When the watch reports a problem\n", text)


class Signing(unittest.TestCase):
    """The examples AWS publishes for Signature Version 4."""

    KEY = ("AKIAIOSFODNN7EXAMPLE", "wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY")

    def signature(self, path, query, headers):
        signed = w.signed_headers("https://examplebucket.s3.amazonaws.com", path, query, headers,
                                  *self.KEY, "us-east-1", datetime(2013, 5, 24, tzinfo=timezone.utc))
        return signed["Authorization"].rsplit("Signature=", 1)[1]

    def test_list_objects(self):
        self.assertEqual(self.signature("/", {"prefix": "J", "max-keys": "2"}, {}),
                         "34b48302e7b5fa45bde8084f4b7868a86f0a534bc59db6670ed5711ef69dc6f7")

    def test_get_object_with_a_range(self):
        self.assertEqual(self.signature("/test.txt", {}, {"Range": "bytes=0-9"}),
                         "f0e8bdb87c964420e857bd35b5d6ed310bd44f0170aba48dd91039c6036bdb41")


class Newest(unittest.TestCase):
    """The sub-command the backup drill calls, over real HTTP."""

    def run_it(self, store):
        class Handler(http.server.BaseHTTPRequestHandler):
            def do_GET(self):
                status, body = store(f"http://host{self.path}", dict(self.headers))
                self.send_response(status)
                self.end_headers()
                self.wfile.write(body)

            def log_message(self, *args):
                pass

        server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Handler)
        threading.Thread(target=server.serve_forever, daemon=True).start()
        self.addCleanup(server.server_close)
        self.addCleanup(server.shutdown)
        done = subprocess.run(
            [sys.executable, str(ROOT / "scripts" / "backup-watch.py"), "newest",
             f"http://127.0.0.1:{server.server_address[1]}", "drill", "dev", "2"],
            env={**os.environ, "BACKUP_ACCESS_KEY": ACCESS, "BACKUP_SECRET_KEY": SECRET},
            capture_output=True, text=True)
        self.assertNotIn(SECRET, done.stdout + done.stderr)
        self.assertNotIn("body-that-must-not-be-printed", done.stdout + done.stderr)
        return done

    def test_the_newest_of_each_database(self):
        store = Store()
        store.put("dev/app/2/base/20261210T010000/backup.info", NOW - HOUR)
        store.put("dev/app/2/base/20261210T010000/data.tar.gz", NOW - HOUR)
        store.put("dev/app/2/wals/0000000100000000/000000010000000000000007.gz", NOW)
        done = self.run_it(store)
        self.assertEqual(done.returncode, 0, done.stderr)
        self.assertEqual(json.loads(done.stdout), {
            "app": {"base": {"name": "20261210T010000", "time": "2026-12-10T11:00:00Z"},
                    "wal": {"name": "000000010000000000000007.gz", "time": "2026-12-10T12:00:00Z"}},
            "authentik": {"base": None, "wal": None}})
        self.assertTrue(all(path == "/drill" for path, *_ in store.asked))

    def test_a_refused_listing_fails(self):
        store = Store()
        store.list_answers = [403] * 3
        done = self.run_it(store)
        self.assertEqual(done.returncode, 1)
        self.assertIn("HTTP 403", done.stderr)


class Workflow(unittest.TestCase):
    def test_the_job_with_the_keys_cannot_write(self):
        text = (ROOT / ".github" / "workflows" / "backup-watch.yml").read_text(encoding="utf-8")
        look, report = text.split("\n  report:\n")
        self.assertNotIn("issues: write", look)
        self.assertNotIn("secrets.", report)
        self.assertIn("name: backup-watch\n", look)
        self.assertIn('cron: "23 * * * *"', text)


if __name__ == "__main__":
    unittest.main()
