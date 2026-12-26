#!/usr/bin/env python3
"""Turn what is due, late or broken into GitHub issues (#997, #540, D-39). Used by
.github/workflows/maintenance.yml and email-check.yml; tested by test-maintenance.py.

    maintenance.py run <folder>        folder: staging.json and prod.json, each the gateway values
    maintenance.py token               writes what is known about $TOKEN to $GITHUB_OUTPUT
    maintenance.py email <job result>  the outcome of the email check

The issues are public: no key, secret or account name goes into one.
"""

import calendar
import http.client
import importlib.util
import json
import os
import re
import socket
import ssl
import sys
import urllib.error
import urllib.request
from datetime import date, timedelta
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
LABELS = ["type/task", "priority/high", "area/infra"]
LATE_DAYS = 14
LATE = "<!-- maintenance-late -->"
BOT = "github-actions[bot]"
CERT_DAYS = 21  # cert-manager renews with 30 days left
TOKEN_DAYS = 30
HOSTS = ("appHost", "authHost", "adminHost")
DOCS = "docs/operations/maintenance.md"

spec = importlib.util.spec_from_file_location("image_rescan", Path(__file__).with_name("image-rescan.py"))
image_rescan = importlib.util.module_from_spec(spec)
spec.loader.exec_module(image_rescan)


# --- issues ---


def our_issues(env, gh):
    """Only what a workflow wrote: anyone can open an issue in a public repository."""
    path = (f"repos/{env['GITHUB_REPOSITORY']}/issues"
            "?state=all&creator=github-actions%5Bbot%5D&per_page=100&page=")
    found, page = [], 1
    while True:
        batch = gh("GET", f"{path}{page}")
        found += batch
        if len(batch) < 100:
            return [i for i in found if "pull_request" not in i]
        page += 1


def marked(issues, key):
    return [i for i in issues if f"<!-- maintenance:{key} -->" in (i["body"] or "")]


def link(env, runbook):
    return f"[What to do](https://github.com/{env['GITHUB_REPOSITORY']}/blob/main/{runbook})"


def open_issue(env, gh, title, body):
    gh("POST", f"repos/{env['GITHUB_REPOSITORY']}/issues",
       {"title": title, "body": body, "labels": LABELS,
        "assignees": [env["GITHUB_REPOSITORY_OWNER"]]})


def comment(env, gh, issue, body):
    gh("POST", f"repos/{env['GITHUB_REPOSITORY']}/issues/{issue['number']}/comments", {"body": body})


def condition(env, gh, issues, key, title, problem, runbook):
    """One open issue while `problem` is not empty; closed when it is. Returns 1 or 0."""
    print(f"{key}: {problem or 'ok'}")
    issue = next((i for i in marked(issues, key) if i["state"] == "open"), None)
    if not problem:
        if issue:
            comment(env, gh, issue, f"Closed: the check is good again. [Run]({env['RUN_URL']})")
            gh("PATCH", f"repos/{env['GITHUB_REPOSITORY']}/issues/{issue['number']}",
               {"state": "closed"})
        return 0
    body = (f"{problem}\n\n{link(env, runbook)}\n\nThis issue closes itself when the check is good "
            f"again.\n\n<!-- maintenance:{key} -->\n")
    if not issue:
        open_issue(env, gh, title, body)
    elif issue["body"].replace("\r\n", "\n").strip() != body.strip():
        # An edited body notifies nobody; a comment does.
        comment(env, gh, issue, f"This changed. [Run]({env['RUN_URL']})\n\n{problem}")
        gh("PATCH", f"repos/{env['GITHUB_REPOSITORY']}/issues/{issue['number']}", {"body": body})
    return 1


# --- the table ---


def add_months(day, months):
    year, month = divmod(day.year * 12 + day.month - 1 + months, 12)
    return date(year, month + 1, min(day.day, calendar.monthrange(year, month + 1)[1]))


def due_task(env, gh, issues, task, today):
    """Closing the issue means done. A fixed date reopens until the table changes."""
    mine = marked(issues, task["id"])
    issue = next((i for i in mine if i["state"] == "open"), None)
    if issue:
        found = re.search(r"<!-- due:(\d{4}-\d\d-\d\d) -->", issue["body"])
        if found and today >= date.fromisoformat(found[1]) + timedelta(LATE_DAYS):
            said = gh("GET", f"repos/{env['GITHUB_REPOSITORY']}/issues/{issue['number']}"
                             "/comments?per_page=100")
            if not any(c["user"]["login"] == BOT and LATE in c["body"] for c in said):
                comment(env, gh, issue, f"Still open, {LATE_DAYS} days after {found[1]}.\n{LATE}")
        return
    closed = [i["closed_at"][:10] for i in mine if i["closed_at"]]
    if "date" in task:
        due = date.fromisoformat(task["date"])
    elif closed:
        due = add_months(date.fromisoformat(max(closed)), task["every_months"])
    else:
        due = date.fromisoformat(task["first"])
    if today >= due - timedelta(task.get("remind_days", 0)):
        again = "Change the date in `.github/maintenance.json` too." if "date" in task else ""
        open_issue(env, gh, f"Maintenance due: {task['title']}",
                   f"Due on {due}. Close this issue when it is done. {again}\n\n"
                   f"{link(env, task['runbook'])}\n\n<!-- maintenance:{task['id']} -->\n"
                   f"<!-- due:{due} -->\n")


# --- the sites ---


def cluster_state(env, name, gh):
    """'paused', 'absent' (prod before its first `up`) or 'running', from the cluster-ops runs."""
    repo = f"repos/{env['GITHUB_REPOSITORY']}/actions"
    runs = gh("GET", f"{repo}/workflows/cluster-ops.yml/runs?status=completed&per_page=100")
    latest = None
    for run in runs["workflow_runs"]:  # newest first
        for job in gh("GET", f"{repo}/runs/{run['id']}/jobs")["jobs"]:
            found = re.fullmatch(rf"(up|down|scale-up|scale-down) {name} cluster", job["name"])
            if not found or job["conclusion"] == "skipped":
                continue
            done = job["conclusion"] == "success"
            if not latest:
                latest = found[1]
                if done and latest in ("down", "scale-down"):
                    return "paused"
            if name != "prod" or (done and found[1] == "up"):
                return "running"
    return "absent" if name == "prod" else "running"


def https_get(host):
    """(the certificate's end, the status of GET /). Verifies the chain and the name."""
    connection = http.client.HTTPSConnection(host, timeout=30, context=ssl.create_default_context())
    try:
        connection.connect()
        end = connection.sock.getpeercert()["notAfter"]
        connection.request("GET", "/")
        return end, connection.getresponse().status
    finally:
        connection.close()


def probe(host, today, fetch=https_get):
    """What is wrong with this site, or None."""
    try:
        end, status = fetch(host)
    except socket.gaierror:
        return "no DNS record"
    except ssl.SSLCertVerificationError:
        return "the certificate is not valid for this name, or has ended"
    except (OSError, http.client.HTTPException):
        return "no answer"
    end = date.fromtimestamp(ssl.cert_time_to_seconds(end))
    if (end - today).days <= CERT_DAYS:
        return f"the certificate ends on {end} and was not renewed"
    return f"answers with error {status}" if status >= 500 else None


# --- the release token ---


def token_headers(token):
    request = urllib.request.Request("https://api.github.com/rate_limit",
                                     headers={"Authorization": f"Bearer {token}"})
    with urllib.request.urlopen(request, timeout=30) as response:
        return response.headers


def token_state(token, fetch=token_headers):
    """The expiry date, 'none', 'missing', 'rejected' or 'unknown'. Never the token."""
    if not token:
        return "missing"
    try:
        expires = fetch(token).get("github-authentication-token-expiration")
        return date.fromisoformat(expires[:10]).isoformat() if expires else "none"
    except urllib.error.HTTPError as error:
        return "rejected" if error.code == 401 else "unknown"
    except (OSError, ValueError):
        return "unknown"


def token_problem(state, today):
    words = {"missing": "is not set", "rejected": "is refused by GitHub"}
    try:
        expires = date.fromisoformat(state)
    except ValueError:
        if state == "none":
            return None
        return f"The token that opens the release pull request {words.get(state, 'could not be checked')}."
    if (expires - today).days > TOKEN_DAYS:
        return None
    return f"The token that opens the release pull request expires on {expires}. Replace it."


# --- the runs ---


def run(tasks, hosts, env, today, gh, probe=probe):
    issues, failed, status = our_issues(env, gh), [], 0
    for task in tasks:
        try:
            due_task(env, gh, issues, task, today)
        except (KeyError, TypeError, ValueError):
            failed.append(f"- the table row `{task.get('id', '?')}` cannot be read")
    for name, gateway in hosts.items():
        try:
            names = [gateway[h] for h in HOSTS if gateway.get(h)]
            if not names:
                raise ValueError
            state = cluster_state(env, name, gh)
        except Exception:  # noqa: BLE001 - whatever it is, this environment was not checked
            failed.append(f"- the {name} site was not checked")
            continue
        if state != "running":
            print(f"{name}: {state}, not checked")
            continue
        wrong = [(host, probe(host, today)) for host in names]
        status |= condition(env, gh, issues, f"site-{name}",
                            f"The {name} site or its certificate needs attention",
                            "\n".join(f"- `{host}`: {why}" for host, why in wrong if why),
                            f"{DOCS}#a-certificate-or-a-site-fails")
    status |= condition(env, gh, issues, "release-token", "The release token needs attention",
                        token_problem(env.get("TOKEN_STATE", ""), today),
                        f"{DOCS}#replace-keys-and-passwords")
    if env.get("KEEPALIVE") != "success":
        failed.append("- the schedules could not be kept switched on")
    return status | condition(env, gh, issues, "broken", "The maintenance check is broken",
                              "\n".join(failed), f"{DOCS}#the-check-is-broken")


def email(result, env, gh):
    problem = None if result == "success" else (
        "The daily email check did not pass: the relay refuses the login or the sender, the key "
        "ends within 30 days, or the check did not run. See the "
        f"[runs](https://github.com/{env['GITHUB_REPOSITORY']}/actions/workflows/email-check.yml).")
    return condition(env, gh, our_issues(env, gh), "email-key", "The email check fails", problem,
                     "infra/README.md#when-email-fails")


def read_json(path, default):
    try:
        return json.loads(Path(path).read_text(encoding="utf-8"))
    except (OSError, ValueError):
        return default


def main(argv):
    env = os.environ
    if argv == ["token"]:
        with open(env["GITHUB_OUTPUT"], "a", encoding="utf-8") as output:
            output.write(f"state={token_state(env.get('TOKEN', ''))}\n")
        return 0
    if len(argv) == 2 and argv[0] == "email":
        return email(argv[1], env, image_rescan.call_gh)
    if len(argv) == 2 and argv[0] == "run":
        # What cannot be read is reported as broken, never skipped.
        tasks = read_json(ROOT / ".github" / "maintenance.json", [{}])
        hosts = {name: read_json(Path(argv[1]) / f"{name}.json", None)
                 for name in ("staging", "prod")}
        return run(tasks, hosts, env, date.today(), image_rescan.call_gh)
    sys.exit(__doc__)


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
