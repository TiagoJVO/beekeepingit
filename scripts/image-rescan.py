#!/usr/bin/env python3
"""List the images each environment runs, and turn their Trivy reports into ONE GitHub issue
(#540, NFR-SEC-1). Used by .github/workflows/image-rescan.yml; tested by test-image-rescan.py.

    image-rescan.py images <registry> <env>=<helm values as JSON> ...   prints the list as JSON
    image-rescan.py report <folder>    images.json + one <env>-<component>.json per image

`report` exits 1 when there is something to do, after the issue was written. An image without a
readable report is "not scanned", never clean. Everything read from a scan is untrusted text.
"""

import json
import os
import re
import subprocess
import sys
from datetime import date, timedelta
from pathlib import Path

TITLE = "Weekly image scan: released images need attention"
LABELS = ["type/task", "priority/high", "area/security"]
# Days to deploy a fix, counted from the first scan that saw one: Trivy does not say when a fix
# was published.
DEADLINE_DAYS = {"CRITICAL": 7, "HIGH": 30}
NEVER_RELEASED = "v0.0.0"  # the gitops repo's tag for an environment before its first release
# GitHub refuses a body over 65536 characters; the closing lines need the rest.
MAX_BODY = 64000
MIN_TABLES = 10000  # kept free for the findings when the hidden dates are long
# The hidden comment in an issue that a clean scan closed, and in one without room for its dates.
CLEAN = "<!-- image-rescan clean -->"
NO_DATES = "<!-- image-rescan none -->"
HEADER = ("| Vulnerability | Severity | Package | Installed | Fixed in | Deadline |\n"
          "| --- | --- | --- | --- | --- | --- |\n")


# --- which images ---


def images(env, values, registry):
    """The images in one environment's Helm values, or [] if it never had a release."""
    services = (values.get("services") or {}).get("services") or {}
    tags = {f"services-{name}": (service or {}).get("tag") for name, service in services.items()}
    if tags and set(tags.values()) == {NEVER_RELEASED}:
        return []
    for component, key in (("client", "pwa"), ("admin", "admin")):
        tags[component] = ((values.get(key) or {}).get("image") or {}).get("tag")
    wrong = sorted(c for c, tag in tags.items() if tag in (None, "", "latest", NEVER_RELEASED))
    if wrong or not services:
        sys.exit(f"{env}: no release tag for {', '.join(wrong) or 'any service'}")
    return [{"env": env, "component": c, "ref": f"{registry}/{c}:{tag}"} for c, tag in tags.items()]


# --- reading the reports ---


def read_report(path, ref):
    """(vulnerabilities and secrets, is its system end-of-life), or None if the report does not
    prove that `ref` was scanned."""
    try:
        data = json.loads(path.read_text(encoding="utf-8"))
        if data["ArtifactName"] != ref or not data["Results"]:
            return None
        found = {}
        for result in data["Results"]:
            for v in result.get("Vulnerabilities") or []:
                row = {
                    "id": str(v["VulnerabilityID"]), "severity": str(v["Severity"]),
                    "pkg": str(v["PkgName"]), "installed": str(v.get("InstalledVersion", "")),
                    "fixed": str(v.get("FixedVersion", "")),
                    "fixable": v.get("Status") == "fixed" or bool(v.get("FixedVersion")),
                }
                if row["fixable"] or key(row) not in found:
                    found[key(row)] = row
            for secret in result.get("Secrets") or []:  # the rule only: this text is public
                row = {"id": str(secret["RuleID"]), "severity": str(secret["Severity"]),
                       "pkg": "secret in the image", "installed": "",
                       "fixed": "remove and replace it", "fixable": True}
                found[key(row)] = row
        end_of_life = bool(((data.get("Metadata") or {}).get("OS") or {}).get("EOSL"))
        return list(found.values()), end_of_life
    except (OSError, ValueError, KeyError, TypeError, AttributeError):
        return None


def key(row):
    return f"{row['id']} {row['pkg']}"


# --- the dates kept in the issue ---


def dump_dates(dates):
    """As JSON in an HTML comment that no text inside it can end, and that mentions nobody."""
    text = json.dumps(dates, separators=(",", ":"))
    for char in "<>&@#":
        text = text.replace(char, f"\\u{ord(char):04x}")
    return f"<!-- image-rescan {text} -->"


def load_dates(body):
    """{"env/component": {"id package": "YYYY-MM-DD"}}, or None if it cannot be read."""
    match = re.search(r"<!-- image-rescan (.*?) -->", body or "", re.S)
    try:
        dates = json.loads(match.group(1))
        for rows in dates.values():
            for day in rows.values():
                date.fromisoformat(day)
        return dates
    except (AttributeError, ValueError, TypeError):
        return None


# --- writing ---


def cell(text):
    """Untrusted text as a code span: no Markdown, HTML, mention or table break survives."""
    return f"`{re.sub(r'[^A-Za-z0-9._:/+~,()@ -]', '?', text)[:80].strip() or '-'}`"


def table_row(row, deadline):
    name = cell(row["id"])
    if re.fullmatch(r"CVE-\d{4}-\d+", row["id"]):
        name = f"[{row['id']}](https://nvd.nist.gov/vuln/detail/{row['id']})"
    cells = [name, cell(row["severity"]), cell(row["pkg"]), cell(row["installed"]),
             cell(row["fixed"]), deadline]
    return f"| {' | '.join(cells)} |\n"


def tables(rows, limit):
    """One table per image, the most urgent rows first, in at most `limit` characters."""
    rows = sorted(rows, key=lambda r: (not r.get("late"), r["severity"] != "CRITICAL",
                                       r.get("due", ""), r["image"], r["id"], r["pkg"]))
    sections, used = {}, 0
    for shown, row in enumerate(rows):
        due = row.get("due", "no fix yet") + (" **PAST DEADLINE**" if row.get("late") else "")
        line = table_row(row, due)
        start = "" if row["image"] in sections else f"\n### {row['image']}\n\n{HEADER}"
        used += len(start) + len(line)
        if used > limit:
            return "".join(sections.values()) + f"\n**{len(rows) - shown} more** are in the run.\n"
        sections[row["image"]] = sections.get(row["image"], "") + start + line
    return "".join(sections.values())


def report(folder, env, today, gh):
    folder, run = Path(folder), env["RUN_URL"]
    try:
        listed = json.loads((folder / "images.json").read_text(encoding="utf-8"))
    except (OSError, ValueError):
        listed = []

    issues = f"repos/{env['GITHUB_REPOSITORY']}/issues"
    # Only issues this workflow wrote: anyone can open one with the same title in a public repo.
    ours = gh("GET", f"{issues}?state=all&creator=github-actions%5Bbot%5D&per_page=100")
    issue = next((i for i in ours if "pull_request" not in i and (
        i["title"] == TITLE or "<!-- image-rescan " in (i["body"] or ""))), None)
    was_clean = bool(issue) and CLEAN in (issue["body"] or "")
    before = {} if not issue or was_clean else load_dates(issue["body"])
    if was_clean and issue["state"] == "closed":
        issue = None  # done with: anything found now gets a new issue
    unreadable, before = before is None, before or {}
    reopened = "Reopened: it is not clean yet. " if issue and issue["state"] == "closed" else ""

    # An image that was not scanned keeps the dates it had; without a list, they all do.
    dates, new = {} if listed else dict(before), 0
    missing, old_systems, fixable, unfixed = [], [], [], []
    for image in listed:
        name = f"{image['env']}/{image['component']}"
        read = read_report(folder / f"{image['env']}-{image['component']}.json", image["ref"])
        if read is None:
            missing.append(name)
            if name in before:
                dates[name] = before[name]
            continue
        rows, end_of_life = read
        if end_of_life:
            old_systems.append(name)
        for row in rows:
            row["image"] = name
            if not row["fixable"]:
                unfixed.append(row)
                continue
            since = before.get(name, {}).get(key(row))
            new += since is None
            since = since or today.isoformat()
            dates.setdefault(name, {})[key(row)] = since
            due = date.fromisoformat(since) + timedelta(DEADLINE_DAYS.get(row["severity"], 30))
            # The day itself counts: the scan is weekly, so "after" would show a week late.
            row.update(due=due.isoformat(), late=today >= due)
            fixable.append(row)
    broken = bool(missing) or not listed
    late = sum(row["late"] for row in fixable)

    counts = (f"{len(fixable)} findings with a fix ({new} new, {late} past their deadline), "
              f"{len(unfixed)} without a fix, {len(listed) - len(missing)} of {len(listed)} images "
              f"scanned on {today.isoformat()}. [Run]({run})")
    notes = ""
    if broken:
        notes += (f"\n**Not scanned: {', '.join(missing) or 'every image'}.** Nothing is known about "
                  "them this week; the run says why. Dates found earlier are kept.\n")
    if old_systems:
        notes += (f"\n**End-of-life system: {', '.join(old_systems)}.** It gets no more fixes, so the "
                  "scan can miss vulnerabilities. Move the base image to a supported version.\n")
    if unreadable:
        notes += "\nThe dates in this issue could not be read, so the deadlines start again today.\n"

    with open(env["GITHUB_STEP_SUMMARY"], "a", encoding="utf-8") as summary:
        summary.write(f"{counts}\n{notes}{tables(fixable + unfixed, 900_000)}")
    print(counts, notes)

    if not fixable and not broken and not old_systems:
        if issue:
            gh("PATCH", f"{issues}/{issue['number']}", {
                "state": "closed", "body": f"The last scan was clean. {counts}\n\n{CLEAN}\n"})
            gh("POST", f"{issues}/{issue['number']}/comments",
               {"body": f"Closed: the scan is clean. {counts}"})
        return 0

    head = f"""The weekly scan of the images that each environment runs found work to do.

{counts}
{notes}
**What to do:** update the base image or the module on `main`, then release to the environment. If
the release's own scan still reports an Alpine package, its `apk upgrade` layer came from the build
cache: move the base image. To accept a risk, add it to `.trivyignore` with the reason.

**Deadlines**, from the first scan that saw a fix: critical {DEADLINE_DAYS['CRITICAL']} days, high \
{DEADLINE_DAYS['HIGH']} days.

The next scan rewrites this text and closes the issue when it is clean.
"""
    state = dump_dates(dates)
    if len(head) + len(state) + MIN_TABLES > MAX_BODY:
        state = NO_DATES
        head += "\n**The dates do not fit in this issue**, so the deadlines start again every scan.\n"
    body = head + tables(fixable, MAX_BODY - len(head) - len(state)) + f"\n{state}\n"
    if not issue:
        gh("POST", issues, {"title": TITLE, "body": body, "labels": LABELS,
                            "assignees": [env["GITHUB_REPOSITORY_OWNER"]]})
        return 1
    # An edited body notifies nobody; a comment does. Silent when nothing changed. It goes before the
    # dates are saved: if it fails, the next scan still sees the findings as new.
    if reopened or new or late or broken or old_systems:
        gh("POST", f"{issues}/{issue['number']}/comments", {"body": f"{reopened}{counts}\n{notes}"})
    gh("PATCH", f"{issues}/{issue['number']}", {"state": "open", "body": body})
    return 1


def call_gh(method, path, payload=None):
    done = subprocess.run(
        ["gh", "api", "--method", method, path, *(["--input", "-"] if payload else [])],
        input=json.dumps(payload) if payload else None, stdout=subprocess.PIPE, text=True,
        encoding="utf-8", check=True)
    return json.loads(done.stdout)


def main(argv):
    if len(argv) >= 3 and argv[0] == "images":
        found = []
        for arg in argv[2:]:
            env, path = arg.split("=", 1)
            here = images(env, json.loads(Path(path).read_text(encoding="utf-8")), argv[1])
            print(f"{env}: {len(here)} images", file=sys.stderr)
            found += here
        if not found:
            sys.exit("no environment runs a release")
        print(json.dumps(found, indent=2))
        return 0
    if len(argv) == 2 and argv[0] == "report":
        return report(argv[1], os.environ, date.today(), call_gh)
    sys.exit(__doc__)


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
