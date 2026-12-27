#!/usr/bin/env python3
"""Behaviour test for image-rescan.py (#540, NFR-SEC-1). Offline and stdlib-only: `gh` is replaced
by a fake that holds the issues, so nothing on GitHub is touched.

Run by `task repo:image-rescan` -> `task repo:lint`.
"""

import contextlib
import http.client
import importlib.util
import io
import json
import re
import tempfile
import unittest
from datetime import date
from pathlib import Path

SCRIPT = Path(__file__).resolve().parent / "image-rescan.py"
spec = importlib.util.spec_from_file_location("image_rescan", SCRIPT)
rescan = importlib.util.module_from_spec(spec)
spec.loader.exec_module(rescan)

ENV = {
    "GITHUB_REPOSITORY": "owner/repo",
    "GITHUB_REPOSITORY_OWNER": "Owner",
    "RUN_URL": "https://github.test/run/1",
}
REF = "ghcr.io/owner/repo/{}:v1"
DAY1 = date(2026, 12, 1)


class GitHub:
    """The repository's issues, as the REST API gives them."""

    def __init__(self):
        self.issues, self.comments = {}, []

    def __call__(self, method, path, payload=None):
        if method == "GET":
            assert "state=all" in path and "creator=github-actions" in path
            return [self.issues[n] for n in sorted(self.issues, reverse=True)]
        if path.endswith("/comments"):
            self.comments.append(payload["body"])
            return {}
        if method == "POST":
            return self.add(**payload)
        number = int(path.rsplit("/", 1)[1])
        self.issues[number].update(payload)
        return self.issues[number]

    def add(self, **issue):
        number = len(self.issues) + 1
        self.issues[number] = {"number": number, "state": "open", **issue}
        return self.issues[number]

    @property
    def open(self):
        return [i for i in self.issues.values() if i["state"] == "open"]


def vuln(id="CVE-2026-1", severity="HIGH", pkg="musl", fixed="1.2", **more):
    status = "fixed" if fixed else "affected"
    return {"VulnerabilityID": id, "Severity": severity, "PkgName": pkg, "Status": status,
            "InstalledVersion": "1.1", "FixedVersion": fixed, **more}


def visible(body):
    return re.sub(r"<!--.*?-->", "", body, flags=re.S)


class Report(unittest.TestCase):
    def setUp(self):
        self.github = GitHub()

    def run_report(self, scans, today=DAY1, listed=True):
        """`scans`: component -> list of vulnerabilities, raw report text, or None (no report)."""
        with tempfile.TemporaryDirectory() as tmp:
            folder = Path(tmp)
            if listed:
                images = [{"env": "staging", "component": c, "ref": REF.format(c)} for c in scans]
                (folder / "images.json").write_text(json.dumps(images))
            for component, found in scans.items():
                if isinstance(found, list):
                    found = json.dumps({"ArtifactName": REF.format(component), "Results": [
                        {"Class": "os-pkgs", "Vulnerabilities": found}]})
                if found is not None:
                    (folder / f"staging-{component}.json").write_text(found)
            summary = folder / "summary.md"
            env = {**ENV, "GITHUB_STEP_SUMMARY": str(summary)}
            with contextlib.redirect_stdout(io.StringIO()):
                code = rescan.report(folder, env, today, self.github)
            self.summary = summary.read_text(encoding="utf-8")
            return code

    # --- no findings ---

    def test_clean_scan_opens_nothing(self):
        self.assertEqual(self.run_report({"client": []}), 0)
        self.assertEqual(self.github.issues, {})

    def test_clean_scan_closes_the_open_issue(self):
        self.run_report({"client": [vuln()]})
        self.assertEqual(self.run_report({"client": []}), 0)
        self.assertEqual(self.github.open, [])
        self.assertIn("clean", self.github.comments[-1])
        self.run_report({"client": []})
        self.assertEqual(len(self.github.comments), 1)  # and says it once

    def test_unfixed_only_is_clean_but_in_the_summary(self):
        self.assertEqual(self.run_report({"client": [vuln(fixed="")]}), 0)
        self.assertEqual(self.github.issues, {})
        self.assertIn("CVE-2026-1", self.summary)

    # --- findings ---

    def test_findings_open_one_assigned_issue(self):
        self.assertEqual(self.run_report({"client": [vuln()], "admin": []}), 1)
        [issue] = self.github.open
        self.assertEqual(issue["assignees"], ["Owner"])
        self.assertIn("staging/client", issue["body"])
        self.assertNotIn("staging/admin", visible(issue["body"]))
        for text in ("CVE-2026-1", "musl", "1.1", "1.2", "2026-12-31", ENV["RUN_URL"]):
            self.assertIn(text, visible(issue["body"]))

    def test_second_scan_updates_the_same_issue_and_keeps_the_dates(self):
        self.run_report({"client": [vuln()]})
        self.run_report({"client": [vuln(), vuln("CVE-2026-2")]}, date(2026, 12, 8))
        [issue] = self.github.issues.values()
        rows = visible(issue["body"])
        self.assertRegex(rows, r"CVE-2026-1\b.*2026-12-31")
        self.assertRegex(rows, r"CVE-2026-2\b.*2027-01-07")
        self.assertIn("1 new", self.github.comments[-1])

    def test_unchanged_findings_do_not_comment(self):
        self.run_report({"client": [vuln()]})
        self.run_report({"client": [vuln()]}, date(2026, 12, 8))
        self.assertEqual(self.github.comments, [])

    def test_fixed_finding_leaves_the_issue(self):
        self.run_report({"client": [vuln()], "admin": [vuln("CVE-2026-2")]})
        self.run_report({"client": [vuln()], "admin": []})
        [issue] = self.github.open
        self.assertNotIn("CVE-2026-2", issue["body"])

    def test_deadlines(self):
        found = {"client": [vuln("CVE-2026-1", "CRITICAL"), vuln("CVE-2026-2", "HIGH")]}
        self.run_report(found)
        self.run_report(found, date(2026, 12, 7))
        self.assertNotIn("PAST DEADLINE", self.github.open[0]["body"])
        # The scan is weekly, so the seventh day itself must count or it would show on day 14.
        self.run_report(found, date(2026, 12, 8))
        rows = visible(self.github.open[0]["body"])
        self.assertRegex(rows, r"CVE-2026-1\b.*PAST DEADLINE")
        self.assertNotRegex(rows, r"CVE-2026-2\b.*PAST DEADLINE")
        self.assertIn("1 past their deadline", self.github.comments[-1])

    def test_issue_closed_by_hand_is_reopened_with_its_dates(self):
        self.run_report({"client": [vuln()]})
        self.github.issues[1]["state"] = "closed"
        self.run_report({"client": [vuln()]}, date(2026, 12, 8))
        [issue] = self.github.issues.values()
        self.assertEqual(issue["state"], "open")
        self.assertIn("2026-12-31", visible(issue["body"]))
        self.assertIn("reopened", self.github.comments[-1].lower())

    def test_after_a_clean_scan_a_finding_opens_a_new_issue(self):
        self.run_report({"client": [vuln()]})
        self.run_report({"client": []})
        self.run_report({"client": [vuln()]}, date(2026, 12, 8))
        self.assertEqual([i["number"] for i in self.github.open], [2])
        self.assertIn("2027-01-07", visible(self.github.open[0]["body"]))

    def test_other_issues_and_pull_requests_are_left_alone(self):
        self.github.add(title="Other", body=None)
        self.github.add(title=rescan.TITLE, body="", pull_request={})
        self.run_report({"client": [vuln()]})
        self.assertEqual([i["body"] for i in self.github.open[:2]], [None, ""])
        self.assertEqual(len(self.github.open), 3)

    def test_unreadable_dates_start_again_and_say_so(self):
        for block in ("<!-- image-rescan {nonsense -->", '<!-- image-rescan {"a": 3} -->', "",
                      '<!-- image-rescan {"staging/client": {"CVE-2026-1 musl": "soon"}} -->'):
            with self.subTest(block):
                self.github = GitHub()
                self.github.add(title=rescan.TITLE, body=block)
                self.run_report({"client": [vuln()]})
                [issue] = self.github.issues.values()
                self.assertIn("2026-12-31", visible(issue["body"]))
                self.assertIn("could not be read", issue["body"])

    def test_a_secret_in_an_image_is_a_finding_without_its_text(self):
        self.assertEqual(self.run_report({"client": json.dumps({
            "ArtifactName": REF.format("client"), "Results": [{"Class": "secret", "Secrets": [
                {"RuleID": "private-key", "Severity": "HIGH", "Match": "s3cret"}]}]})}), 1)
        body = self.github.open[0]["body"]
        self.assertIn("private-key", body)
        self.assertNotIn("s3cret", body + self.summary)

    def test_a_fix_is_seen_when_the_same_finding_is_listed_twice(self):
        for pair in ([vuln(fixed=""), vuln()], [vuln(), vuln(fixed="")]):
            self.github = GitHub()
            self.assertEqual(self.run_report({"client": pair}), 1)

    # --- a scan that breaks ---

    def test_broken_scans_never_look_clean(self):
        wrong_image = json.dumps({"ArtifactName": "other:v1", "Results": [{"Class": "os-pkgs"}]})
        nothing_read = json.dumps({"ArtifactName": REF.format("client")})
        odd_shape = json.dumps({"ArtifactName": REF.format("client"), "Results": ["x"]})
        for name, scan in {"no report": None, "cut short": '{"Results": [', "empty": "",
                           "not a report": "[]", "wrong image": wrong_image,
                           "nothing read": nothing_read, "odd shape": odd_shape}.items():
            with self.subTest(name):
                self.github = GitHub()
                self.assertEqual(self.run_report({"client": scan, "admin": []}), 1)
                [issue] = self.github.open
                self.assertRegex(visible(issue["body"]), r"(?i)not scanned.*staging/client")

    def test_broken_scan_keeps_the_issue_open_and_its_dates(self):
        self.run_report({"client": [vuln()]})
        self.assertEqual(self.run_report({"client": None}, date(2026, 12, 8)), 1)
        self.assertEqual(len(self.github.open), 1)
        self.run_report({"client": [vuln()]}, date(2026, 12, 15))
        self.assertIn("2026-12-31", visible(self.github.open[0]["body"]))

    def test_no_list_of_images_is_a_broken_scan(self):
        self.run_report({"client": [vuln()]})
        self.assertEqual(self.run_report({}, listed=False), 1)
        [issue] = self.github.open
        self.assertRegex(visible(issue["body"]), "(?i)not scanned")
        self.assertIn("CVE-2026-1", issue["body"])  # its date is kept

    def test_an_empty_list_of_images_is_a_broken_scan(self):
        self.assertEqual(self.run_report({}), 1)
        self.assertEqual(len(self.github.open), 1)

    def test_github_failure_is_not_swallowed(self):
        def broken(*_):
            raise RuntimeError("gh failed")
        self.github = broken
        with self.assertRaises(RuntimeError):
            self.run_report({"client": []})

    def test_a_failed_comment_is_tried_again_by_the_next_scan(self):
        self.run_report({"client": [vuln()]})
        found, github = {"client": [vuln(), vuln("CVE-2026-2")]}, self.github

        def no_comments(method, path, payload=None):
            if path.endswith("/comments"):
                raise RuntimeError("gh failed")
            return github(method, path, payload)
        self.github = no_comments
        with self.assertRaises(RuntimeError):
            self.run_report(found)
        self.github = github
        self.run_report(found)
        self.assertIn("1 new", github.comments[-1])

    def test_an_image_on_an_end_of_life_system_is_not_clean(self):
        old = json.dumps({"ArtifactName": REF.format("client"), "Results": [{"Class": "os-pkgs"}],
                          "Metadata": {"OS": {"Family": "alpine", "Name": "3.1", "EOSL": True}}})
        self.run_report({"client": [vuln()]})
        self.assertEqual(self.run_report({"client": old, "admin": []}), 1)
        [issue] = self.github.open
        self.assertRegex(visible(issue["body"]), r"(?i)end-of-life.*staging/client")
        self.assertNotIn("Not scanned", issue["body"])
        self.assertRegex(self.github.comments[-1], "(?i)end-of-life")

    def test_unscanned_issue_closed_by_hand_is_reopened(self):
        self.run_report({"client": None})
        self.github.issues[1]["state"] = "closed"
        self.run_report({"client": None})
        self.assertEqual([(i["number"], i["state"]) for i in self.github.issues.values()],
                         [(1, "open")])

    def test_a_clean_issue_reopened_by_hand_is_used_without_a_warning(self):
        self.run_report({"client": [vuln()]})
        self.run_report({"client": []})
        self.github.issues[1]["state"] = "open"
        self.run_report({"client": [vuln()]})
        [issue] = self.github.issues.values()
        self.assertNotIn("could not be read", issue["body"])

    # --- hostile text ---

    def test_markdown_and_mentions_are_inert(self):
        nasty = "x`|@someone <b>[a](http://evil.test)\n# --> #1"
        self.run_report({"client": [
            vuln(nasty, pkg=nasty, fixed=nasty, InstalledVersion=nasty, Title=nasty)]})
        self.run_report({"client": None})  # the kept dates go through the body again
        texts = [i["body"] for i in self.github.issues.values()] + self.github.comments
        for text in texts:
            self.assertEqual(text.count("<!--"), text.count("-->"))
            outside_code = re.sub(r"`[^`\n]*`", "", text)
            for bad in ("@someone", "<b>", "evil.test"):
                self.assertNotIn(bad, visible(outside_code))
            self.assertNotIn("@someone", outside_code)

    def test_table_row_keeps_its_columns(self):
        self.run_report({"client": [vuln(pkg="a|b`c\nd")]})
        rows = [r for r in self.github.open[0]["body"].splitlines() if r.startswith("| [CVE")]
        self.assertEqual([r.count("|") for r in rows], [7])

    def test_long_report_fits_in_an_issue(self):
        many = [vuln(f"CVE-2026-{n:05}", pkg="package-with-a-long-name") for n in range(700)]
        self.run_report({"client": many + [vuln("CVE-2026-99999", "CRITICAL")]})
        body = self.github.open[0]["body"]
        self.assertLess(len(body), 65536)
        self.assertIn("CVE-2026-99999", visible(body))  # the worst come first
        self.assertRegex(visible(body), r"\d+ more")
        self.assertIn("CVE-2026-00699", body)  # every date is kept

    def test_dates_that_do_not_fit_are_left_out_and_it_says_so(self):
        many = {"client": [vuln(f"CVE-2026-{n:05}", pkg="long-name" * 5) for n in range(1500)]}
        for _ in range(2):  # the next scan must cope with an issue without dates
            self.assertEqual(self.run_report(many), 1)
            [issue] = self.github.issues.values()
            self.assertLess(len(issue["body"]), 65536)
            self.assertIn("CVE-2026-00000", visible(issue["body"]))
            self.assertIn("do not fit", visible(issue["body"]))


class ThirdPartyReport(unittest.TestCase):
    """A vendor's image gets a deadline only once a newer version corrects the finding (#994)."""

    REF = "quay.test/vendor/server:1.0"
    NEWEST = "quay.test/vendor/server:1.1"

    def setUp(self):
        self.github = GitHub()

    def run_report(self, found, today=DAY1, newest=NEWEST, after=(), hold=None, extra=(),
                   **report):
        """`after`: what the newer version still has; None if it could not be scanned."""
        image = {"env": "staging", "component": "vendor-server", "ref": self.REF,
                 "third_party": True}
        image.update({"hold": hold} if hold else {"newest": newest})
        with tempfile.TemporaryDirectory() as tmp:
            folder = Path(tmp)
            (folder / "images.json").write_text(json.dumps([image, *extra]))
            for suffix, ref, vulns in (("", self.REF, found), (".newer", newest, after)):
                if ref and vulns is not None:
                    (folder / f"staging-vendor-server{suffix}.json").write_text(json.dumps({
                        "ArtifactName": ref,
                        "Results": [{"Class": "os-pkgs", "Vulnerabilities": list(vulns)}],
                        **(report if not suffix else {})}))
            env = {**ENV, "GITHUB_STEP_SUMMARY": str(folder / "summary.md")}
            with contextlib.redirect_stdout(io.StringIO()):
                code = rescan.report(folder, env, today, self.github)
            self.summary = (folder / "summary.md").read_text(encoding="utf-8")
            return code

    def test_corrected_in_the_newer_version_reaches_the_issue_with_a_deadline(self):
        # Also without a package fix in Trivy's data: the newer image no longer has it.
        for found in ([vuln()], [vuln(fixed="")]):
            self.github = GitHub()
            self.assertEqual(self.run_report(found), 1)
            [issue] = self.github.open
            self.assertRegex(visible(issue["body"]), r"staging/vendor-server.*move from `1.0` to "
                             r"`1.1`: 0 critical, 1 high, earliest deadline 2026-12-31")
            self.assertNotIn("CVE-2026-1", visible(issue["body"]))
            self.assertRegex(self.summary, r"CVE-2026-1\b.*2026-12-31")

    def test_still_in_the_newer_version_it_waits_and_the_run_stays_green(self):
        for after in ([vuln()], [vuln(fixed="")], [vuln(pkg="musl-renamed")]):
            self.assertEqual(self.run_report([vuln()], after=after), 0)
            self.assertEqual(self.github.issues, {})
            self.assertRegex(self.summary, r"CVE-2026-1\b.*waiting for the vendor")

    def test_only_what_the_newer_version_corrects_has_a_deadline(self):
        found = [vuln(), vuln("CVE-2026-2")]
        self.assertEqual(self.run_report(found, after=[vuln("CVE-2026-2")]), 1)
        body = visible(self.github.open[0]["body"])
        self.assertIn("1 findings with a fix", body)
        self.assertRegex(self.summary, r"CVE-2026-1\b.*2026-12-31")
        self.assertRegex(self.summary, r"CVE-2026-2\b.*waiting for the vendor")

    def test_one_line_per_image_with_the_earliest_deadline_and_what_is_late(self):
        self.run_report([vuln()])
        found = [vuln(), vuln("CVE-2026-2", "CRITICAL"), vuln("CVE-2026-3", "CRITICAL")]
        self.run_report(found, date(2026, 12, 31))
        body = visible(self.github.open[0]["body"])
        [line] = [x for x in body.splitlines() if "move from" in x]
        self.assertIn("2 critical, 1 high, earliest deadline 2026-12-31 **PAST DEADLINE**", line)
        self.assertNotIn("###", body)

    def test_without_a_newer_version_it_waits(self):
        self.assertEqual(self.run_report([vuln()], newest=""), 0)
        self.assertRegex(self.summary, r"CVE-2026-1\b.*waiting for the vendor")

    def test_the_deadline_starts_when_the_corrected_version_appears(self):
        self.run_report([vuln()], after=[vuln()])
        self.run_report([vuln()], date(2026, 12, 8))
        self.assertIn("2027-01-07", visible(self.github.open[0]["body"]))

    def test_what_waits_is_counted_in_the_issue(self):
        other = {"env": "staging", "component": "client", "ref": REF.format("client")}
        self.run_report([vuln()], extra=[other])  # client has no report: there is an issue
        found = [vuln("CVE-2026-2", "CRITICAL"), vuln("CVE-2026-3")]
        self.run_report(found, after=found, extra=[other])
        body = visible(self.github.open[0]["body"])
        self.assertRegex(body, r"staging/vendor-server.*1 critical, 1 high.*waiting for the vendor")
        self.assertNotIn("CVE-2026-2", body)

    def test_only_waiting_closes_the_issue(self):
        self.run_report([vuln()])
        self.assertEqual(self.run_report([vuln()], after=[vuln()]), 0)
        self.assertEqual(self.github.open, [])

    def test_a_held_image_has_no_deadline(self):
        self.assertEqual(self.run_report([vuln()], hold="#890"), 0)
        self.assertIn("held until #890", self.summary)

    def test_an_end_of_life_system_counts_only_if_the_newer_version_left_it(self):
        old = {"Metadata": {"OS": {"EOSL": True}}}
        for nothing_better in ({"newest": ""}, {"hold": "#890"}):
            with self.subTest(nothing_better):
                self.assertEqual(self.run_report([], **nothing_better, **old), 0)
                self.assertRegex(self.summary, r"(?i)staging/vendor-server.*end-of-life")
        self.assertEqual(self.run_report([], **old), 1)

    def test_a_waiting_end_of_life_system_is_named_in_the_issue(self):
        other = {"env": "staging", "component": "client", "ref": REF.format("client")}
        old = {"Metadata": {"OS": {"EOSL": True}}}
        self.run_report([], newest="", extra=[other], **old)  # client has no report: an issue
        self.assertRegex(visible(self.github.open[0]["body"]),
                         r"(?i)staging/vendor-server.*end-of-life.*waiting for the vendor")

    def test_a_second_version_of_an_image_keeps_its_dates(self):
        def scan(components, today):
            images = [{"env": "staging", "component": c, "ref": f"q/{c}:1", "third_party": True,
                       "newest": "q/s:9", **({"base": "server"} if c != "server" else {})}
                      for c in components]
            with tempfile.TemporaryDirectory() as tmp:
                (Path(tmp) / "images.json").write_text(json.dumps(images))
                for i in images:
                    for suffix, ref, found in (("", i["ref"], [vuln()]), (".newer", "q/s:9", [])):
                        (Path(tmp) / f"staging-{i['component']}{suffix}.json").write_text(
                            json.dumps({"ArtifactName": ref,
                                        "Results": [{"Vulnerabilities": found}]}))
                env = {**ENV, "GITHUB_STEP_SUMMARY": str(Path(tmp) / "summary.md")}
                with contextlib.redirect_stdout(io.StringIO()):
                    rescan.report(tmp, env, today, self.github)

        scan(["server"], DAY1)
        scan(["server-1", "server-2"], date(2026, 12, 8))
        self.assertEqual(visible(self.github.open[0]["body"]).count("deadline 2026-12-31"), 2)
        scan(["server"], date(2026, 12, 15))
        self.assertIn("deadline 2026-12-31", visible(self.github.open[0]["body"]))

    def test_could_not_be_scanned_is_never_clean(self):
        self.assertEqual(self.run_report(None, newest=""), 1)
        self.assertRegex(visible(self.github.open[0]["body"]),
                         r"(?i)not scanned.*staging/vendor-server")

    def test_an_unchecked_newer_version_is_not_clean_and_keeps_the_dates(self):
        for unchecked in ({"after": None}, {"newest": None}):  # not scanned, not found out
            with self.subTest(unchecked):
                self.github = GitHub()
                self.run_report([vuln()])
                self.assertEqual(self.run_report([vuln()], date(2026, 12, 8), **unchecked), 1)
                self.assertRegex(visible(self.github.open[0]["body"]),
                                 r"(?i)not scanned.*staging/vendor-server")
                self.run_report([vuln()], date(2026, 12, 15))
                self.assertIn("2026-12-31", visible(self.github.open[0]["body"]))

    def test_a_clean_image_does_not_need_the_newer_version(self):
        self.assertEqual(self.run_report([], newest=None, after=None), 0)

    def test_the_newer_version_is_scanned_only_for_findings_we_could_act_on(self):
        def image(component, **more):
            return {"env": "staging", "component": component, "ref": f"q/{component}:1",
                    "third_party": True, **more}

        images = [image("vulnerable", newest="q/vulnerable:2"), image("clean", newest="q/c:2"),
                  image("latest", newest=""), image("unknown", newest=None),
                  image("held", hold="#890"), image("broken", newest="q/b:2"),
                  {"env": "staging", "component": "client", "ref": "q/client:1"}]
        with tempfile.TemporaryDirectory() as tmp:
            (Path(tmp) / "images.json").write_text(json.dumps(images))
            for i in images:
                if i["component"] != "broken":
                    found = [] if i["component"] == "clean" else [vuln()]
                    (Path(tmp) / f"staging-{i['component']}.json").write_text(json.dumps({
                        "ArtifactName": i["ref"], "Results": [{"Vulnerabilities": found}]}))
            self.assertEqual(rescan.to_compare(tmp), [("staging-vulnerable.newer",
                                                       "q/vulnerable:2")])


class ThirdPartyImages(unittest.TestCase):
    MANIFEST = """
      image: "ghcr.io/owner/repo/client:v1"
      - image: quay.test/jetstack/controller:v1.2.3
          - --acme-http01-solver-image=quay.test/jetstack/solver:v1.2.3
      imageName: ghcr.test/pg/postgis:18.4-3.6.4-system-trixie
      image:
        description: a field in a CRD
      image: docker.io/traefik:v3.8.3
      image: "quay.test/jetstack/controller:v1.2.3"
  SIDECAR_IMAGE: "ghcr.test/pg/sidecar:v0.16.0"
"""

    def listed(self, files, envs=("staging",)):
        ours = [{"env": env, "component": "client", "ref": "ghcr.io/owner/repo/client:v1"}
                for env in envs]
        with tempfile.TemporaryDirectory() as tmp:
            for name, text in files.items():
                (Path(tmp) / name).write_text(text, encoding="utf-8")
            return rescan.third_party("ghcr.io/owner/repo", ours,
                                      {"staging": tmp, "prod": tmp}, lambda ref: f"{ref}-new")

    def test_lists_every_image_that_is_not_ours_once(self):
        found = self.listed({"a.yaml": self.MANIFEST})
        self.assertEqual([(i["component"], i["ref"]) for i in found], [
            ("jetstack-controller", "quay.test/jetstack/controller:v1.2.3"),
            ("jetstack-solver", "quay.test/jetstack/solver:v1.2.3"),
            ("pg-postgis", "ghcr.test/pg/postgis:18.4-3.6.4-system-trixie"),
            ("pg-sidecar", "ghcr.test/pg/sidecar:v0.16.0"),
            ("traefik", "docker.io/traefik:v3.8.3")])
        self.assertTrue(all(i["third_party"] and i["env"] == "staging"
                            and i["newest"] == f"{i['ref']}-new" for i in found))

    def test_two_tags_of_one_image_are_both_listed(self):
        found = self.listed({"a.yaml": "image: busybox:1.36\nimage: busybox:1.37\n"})
        self.assertEqual([(i["component"], i["base"]) for i in found],
                         [("busybox-1.36", "busybox"), ("busybox-1.37", "busybox")])

    def test_two_digests_of_one_tag_do_not_share_a_name(self):
        found = self.listed({"a.yaml": f"image: q.test/minio:latest@sha256:{'a' * 64}\n"
                                       f"image: q.test/minio:latest@sha256:{'b' * 64}\n"})
        self.assertEqual([i["component"] for i in found],
                         [f"minio-{'a' * 12}", f"minio-{'b' * 12}"])

    def test_only_the_operator_is_held_and_the_database_has_deadlines(self):
        operator, database = self.listed({
            "a.yaml": "image: ghcr.io/cloudnative-pg/cloudnative-pg:1.30.2\n"
                      "imageName: ghcr.io/cloudnative-pg/postgis:18.4\n"})
        self.assertEqual(operator["hold"], "#890")
        self.assertNotIn("newest", operator)  # not looked up: nothing would be done with it
        self.assertNotIn("hold", database)
        self.assertIn("newest", database)

    def test_a_chart_that_failed_or_shows_no_image_is_listed_as_not_scanned(self):
        for files, name in (({"minio.failed": ""}, "minio"),
                            ({"traefik.yaml": "kind: Service\n"}, "traefik"),
                            ({}, "third-party")):
            with self.subTest(name):
                self.assertEqual(self.listed(files), [
                    {"env": "staging", "component": name, "ref": "", "third_party": True}])

    def test_an_environment_that_runs_nothing_is_left_out(self):
        self.assertEqual({i["env"] for i in self.listed({"a.yaml": self.MANIFEST})}, {"staging"})


class Newest(unittest.TestCase):
    def newest(self, ref, tags=(), digest=None):
        asked = []
        result = rescan.newest(ref, lambda *a: asked.append(a) or list(tags),
                               lambda *a: asked.append(a) or digest)
        self.asked = asked
        return result

    def test_the_highest_tag_of_the_same_kind(self):
        self.assertEqual(self.newest("quay.test/a/b:v1.2.3", ["v1.10.0", "v1.2.3", "v1.9.9"]),
                         "quay.test/a/b:v1.10.0")
        self.assertEqual(self.asked, [("quay.test", "a/b")])
        self.assertEqual(self.newest("x/y:17.10-bookworm", ["17.10-bookworm", "18.0-bookworm"]),
                         "x/y:18.0-bookworm")

    def test_postgres_stays_in_its_major(self):
        for repo, tags, expected in (
                ("docker.io/library/postgres", ["17.10-bookworm", "17.12-bookworm",
                                                "19.0-bookworm"], "17.12-bookworm"),
                ("ghcr.io/cloudnative-pg/postgis", ["18.4-3.6.4-system-trixie",
                                                    "19.0-3.6.4-system-trixie"], "")):
            with self.subTest(repo):
                self.assertEqual(self.newest(f"{repo}:{tags[0]}", tags),
                                 expected and f"{repo}:{expected}")

    def test_an_answer_without_the_running_tag_is_not_trusted(self):
        for tags in ([], ["1.0.0"], ["1.3.0"]):
            with self.subTest(tags):
                self.assertIsNone(self.newest("x/y:1.2.3", tags))

    def test_other_tags_do_not_count(self):
        self.assertEqual(self.newest("x/y:1.2.3", [
            "1.2.3", "1.2.2", "1.3.0-rc1", "2.0.0-alpine", "3", "latest", "v9.0.0"]), "")

    def test_docker_hub_short_names(self):
        self.newest("docker.io/traefik:v3.8.3")
        self.assertEqual(self.asked, [("docker.io", "library/traefik")])
        self.newest("journeyapps/powersync-service:1.23.2")
        self.assertEqual(self.asked, [("docker.io", "journeyapps/powersync-service")])

    def test_a_digest_pin_is_compared_with_what_its_tag_is_now(self):
        ref = "cgr.test/a/minio:latest@sha256:aaa"
        self.assertEqual(self.newest(ref, digest="sha256:bbb"),
                         "cgr.test/a/minio:latest@sha256:bbb")
        self.assertEqual(self.asked, [("cgr.test", "a/minio", "latest")])
        self.assertEqual(self.newest(ref, digest="sha256:aaa"), "")

    def test_what_cannot_be_told_is_unknown(self):
        def broken(*_):
            raise OSError("registry down")
        self.assertIsNone(rescan.newest("x/y:1.0", broken, broken))

        def cut_short(*_):
            raise http.client.IncompleteRead(b"")
        self.assertIsNone(rescan.newest("x/y:1.0", cut_short, cut_short))
        self.assertIsNone(self.newest("x/y:latest", ["1.0"]))
        self.assertIsNone(self.newest("x/y:1.0@sha256:aaa"))


class Images(unittest.TestCase):
    VALUES = {"services": {"services": {"identity": {"tag": "v1"}, "sync": {"tag": "v2"}}},
              "pwa": {"image": {"tag": "v1"}}, "admin": {"image": {"tag": "v1"}}}

    def test_lists_what_the_environment_runs(self):
        found = rescan.images("staging", self.VALUES, "ghcr.io/owner/repo")
        self.assertEqual({(i["component"], i["ref"]) for i in found}, {
            ("services-identity", "ghcr.io/owner/repo/services-identity:v1"),
            ("services-sync", "ghcr.io/owner/repo/services-sync:v2"),
            ("client", "ghcr.io/owner/repo/client:v1"),
            ("admin", "ghcr.io/owner/repo/admin:v1")})

    def test_an_environment_never_released_to_is_skipped(self):
        values = {"services": {"services": {"identity": {"tag": "v0.0.0"}}},
                  "pwa": {"image": {"tag": "latest"}}}
        self.assertEqual(rescan.images("prod", values, "r"), [])

    def test_a_component_without_a_release_tag_is_an_error(self):
        for values in ({}, {**self.VALUES, "admin": {}},
                       {**self.VALUES, "pwa": {"image": {"tag": "latest"}}},
                       {**self.VALUES, "services": {"services": {"identity": {}}}}):
            with self.subTest(values), self.assertRaises(SystemExit):
                rescan.images("prod", values, "r")


if __name__ == "__main__":
    unittest.main()
