#!/usr/bin/env python3
"""Turn what is due, late or broken into GitHub issues (#997, #540, D-39). Used by
.github/workflows/maintenance.yml and email-check.yml, and by backup-watch.py; tested by test-maintenance.py.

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
import time
import urllib.error
import urllib.request
from datetime import date, timedelta
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
LABELS = ["type/task", "priority/high", "area/infra"]
LATE_DAYS = 14
LATE = "<!-- maintenance-late -->"
BOT = "github-actions[bot]"
TOKEN_DAYS = 30
WEEKLY_DAYS = 10  # a weekly run, plus three days for one that starts late
# (marker, name, repository, workflow file). No repository: this one. Both repositories are public.
WEEKLY = (("backup-drill", "backup drill", None, "backup-drill.yml"),
          ("minio-image", "MinIO image check", "TiagoJVO/beekeepingit-gitops", "minio-image.yml"),
          ("deploy-token", "deploy token check", "TiagoJVO/beekeepingit-gitops", "deploy-token.yml"))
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


def remind(env, gh, issue, today):
    """One comment when an issue is still open LATE_DAYS after it was opened."""
    if today < date.fromisoformat(issue["created_at"][:10]) + timedelta(LATE_DAYS):
        return
    path = f"repos/{env['GITHUB_REPOSITORY']}/issues/{issue['number']}/comments?per_page=100"
    if not any(c["user"]["login"] == BOT and LATE in c["body"] for c in gh("GET", path)):
        comment(env, gh, issue, f"Still open after {LATE_DAYS} days.\n{LATE}")


def condition(env, today, gh, issues, key, title, problem, runbook):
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
        return 1
    remind(env, gh, issue, today)
    if issue["body"].replace("\r\n", "\n").strip() != body.strip():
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
        remind(env, gh, issue, today)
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
                   f"{link(env, task['runbook'])}\n\n<!-- maintenance:{task['id']} -->\n")


# --- the sites ---


def cluster_runs(env, name, gh):
    """The cluster-ops runs that did something to this cluster, the one that started last first, as
    (it paused the cluster, conclusion, end)."""
    repo = f"repos/{env['GITHUB_REPOSITORY']}/actions"
    runs = gh("GET", f"{repo}/workflows/cluster-ops.yml/runs?status=completed&per_page=100")
    for run in sorted(runs["workflow_runs"], key=lambda r: r["run_started_at"], reverse=True):
        for job in gh("GET", f"{repo}/runs/{run['id']}/jobs")["jobs"]:
            found = re.fullmatch(rf"(up|down|scale-up|scale-down) {name} cluster", job["name"])
            ran = job["conclusion"] not in ("skipped", "cancelled") or (
                job["conclusion"] == "cancelled" and job["runner_id"])  # no runner: it never started
            if found and ran:
                off = found[1] in ("down", "scale-down") and job["conclusion"] == "success"
                yield off, job["conclusion"], job.get("completed_at")


def cluster_state(env, name, gh):
    """'paused' or 'running', from the cluster-ops run that started last."""
    off, *_ = next(cluster_runs(env, name, gh), (False,))
    return "paused" if off else "running"


def resumed_today(env, name, today, gh):
    """Whether cluster-ops started this cluster today: what runs at night has not had its night."""
    off, _, end = next(cluster_runs(env, name, gh), (False, None, None))
    return not off and bool(end) and end[:10] == today.isoformat()


def https_get(host):
    """(the certificate's start and end, the status of GET /). Verifies the chain and the name."""
    connection = http.client.HTTPSConnection(host, timeout=15, context=ssl.create_default_context())
    try:
        connection.connect()
        cert = connection.sock.getpeercert()
        connection.request("GET", "/")
        return cert["notBefore"], cert["notAfter"], connection.getresponse().status
    finally:
        connection.close()


def look(host, today, fetch):
    try:
        start, end, status = fetch(host)
    except socket.gaierror as error:
        return "DNS did not answer" if error.errno == socket.EAI_AGAIN else "no DNS record"
    except ssl.SSLCertVerificationError:
        return "the certificate is not valid for this name, or has ended"
    except (OSError, http.client.HTTPException):
        return "no answer"
    start, end = (date.fromtimestamp(ssl.cert_time_to_seconds(t)) for t in (start, end))
    # cert-manager renews with a third of the lifetime left, whatever the lifetime is.
    if (end - today).days <= (end - start).days / 4:
        return f"the certificate ends on {end} and was not renewed"
    return f"answers with error {status}" if status >= 400 else None


def probe(host, today, fetch=https_get, wait=time.sleep):
    """What is wrong with this site, or None. A fault is one that three tries see."""
    problem = look(host, today, fetch)
    for _ in range(2):
        if problem:
            wait(10)
            problem = look(host, today, fetch)
    return problem


def https_body(host, path):
    """(the status, the start of the body) of GET `path`."""
    connection = http.client.HTTPSConnection(host, timeout=15, context=ssl.create_default_context())
    try:
        connection.request("GET", path)
        response = connection.getresponse()
        return response.status, response.read(10_000)
    finally:
        connection.close()


def sync_health(host, fetch=https_body, wait=time.sleep):
    """What is wrong with PowerSync behind the app's host, or None, after up to three tries. It only
    sees that PowerSync is down: its probe stays good when replication has stopped."""
    for tries_left in (2, 1, 0):
        try:
            status, body = fetch(host, "/sync-stream/probes/liveness")
            # A route that is not there answers 200 with the app's page, so the body is read.
            if status == 200 and json.loads(body)["ready"] is True:
                return None
        except (OSError, http.client.HTTPException, ValueError, KeyError, TypeError):
            pass
        if tries_left:
            wait(10)
    return "PowerSync is down or not ready"


def nightly_jobs(host, fetch=https_body, wait=time.sleep):
    """What is wrong with the nightly erasure and compaction behind the app's host, "" when
    nothing is, None when the release there has neither, after up to three tries."""
    for tries_left in (2, 1, 0):
        try:
            status, body = fetch(host, "/v1/organizations/purge-status")
            if status == 401:  # a release from before them asks for a token
                return None
            # A route that is not there answers 200 with the app's page, so the body is read.
            overdue = json.loads(body)["overdue"] if status == 200 else None
            if overdue is False:
                return ""
            if overdue is True:
                return ("A deleted organization waits for its data to be erased, or a nightly job "
                        "(that erasure, or PowerSync's compaction) has not finished, for more than "
                        "36 hours.")
        except (OSError, http.client.HTTPException, ValueError, KeyError, TypeError):
            pass
        if tries_left:
            wait(10)
    return "The state of the nightly erasure and compaction could not be read."


# --- the weekly checks ---


def weekly_problem(gh, repo, workflow, today, limit=WEEKLY_DAYS, only_schedule=False):
    """What is wrong with a weekly check, "" when nothing is, None while its last run goes on.
    With `only_schedule`, only that the schedule runs is asked: a completed scheduled run within
    `limit` days that did its work, failed or not.
    The words hold dates and no ages, so that they are the same from one day to the next."""
    path = f"repos/{repo}/actions/workflows/{workflow}"
    found = gh("GET", path)
    where = f"[`{workflow}`](https://github.com/{repo}/actions/workflows/{workflow})"
    if found["state"] != "active":
        return f"{where} is switched off (`{found['state']}`)."
    # Not `push`: it does not show that the schedule runs. No status filter: it would hide a run
    # that has not ended.
    events = ("schedule",) if only_schedule else ("schedule", "workflow_dispatch")
    runs = [r for r in gh("GET", f"{path}/runs?branch=main&per_page=100")["workflow_runs"]
            if r["event"] in events and (not only_schedule or (
                r["status"] == "completed"
                and r["conclusion"] not in ("startup_failure", "cancelled")))]
    last = max(runs, key=lambda r: r["run_started_at"], default=None)
    since = date.fromisoformat((last["run_started_at"] if last else found["created_at"])[:10])
    if (today - since).days > limit:
        if last:
            return f"{where} has not run since {since}."
        return f"{where} never ran since it was added on {since}."
    if not last or only_schedule:
        return ""
    if last["status"] != "completed":
        return None
    if last["conclusion"] == "success":
        return ""
    return f"The run of {where} on {since} did not pass (`{last['conclusion']}`)."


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
    words = {"missing": "is not set", "rejected": "is refused by GitHub",
             "none": "may never end: GitHub gave no expiry date"}
    try:
        expires = date.fromisoformat(state)
    except ValueError:
        return f"The token that opens the release pull request {words.get(state, 'could not be checked')}."
    if (expires - today).days > TOKEN_DAYS:
        return None
    return f"The token that opens the release pull request expires on {expires}. Replace it."


# --- the runs ---


def run(tasks, hosts, env, today, gh, probe=probe, sync=sync_health, nightly=nightly_jobs):
    issues, failed, status = our_issues(env, gh), [], 0

    def attempt(what, action):
        """A part that fails is reported as broken and does not stop the others."""
        try:
            return action() or 0
        except Exception as error:  # noqa: BLE001 - whatever it is, this was not checked
            print(f"{what}: {error!r}")
            failed.append(f"- {what}")
            return 1

    def site(name, gateway):
        names = [gateway[h] for h in HOSTS if gateway.get(h)]
        if not names:
            raise ValueError("no host")
        if name == "prod" and all(host.endswith(".example") for host in names):
            print("prod: absent, not checked")
        elif cluster_state(env, name, gh) == "paused":
            print(f"{name}: paused, not checked")
        else:
            wrong = [(host, probe(host, today)) for host in names]
            app = gateway.get("appHost")
            late, found = None, 0  # None: not looked at, its issue stays as it is
            if app and not dict(wrong)[app]:  # behind a failing host it says nothing more
                wrong.append((f"{app}/sync-stream", sync(app)))
                late = None if resumed_today(env, name, today, gh) else nightly(app)
            if late is not None:
                found = condition(env, today, gh, issues, f"nightly-{name}",
                                  f"The {name} nightly erasure or compaction is late", late,
                                  f"{DOCS}#a-nightly-job-is-late")
            wrong += [(h, "no host in gitops") for h in HOSTS if not gateway.get(h)]
            return found | condition(env, today, gh, issues, f"site-{name}",
                             f"The {name} site or its certificate needs attention",
                             "\n".join(f"- `{host}`: {why}" for host, why in wrong if why),
                             f"{DOCS}#a-certificate-or-a-site-fails")

    def weekly(key, name, repo, workflow):
        repo = repo or env["GITHUB_REPOSITORY"]
        problem = weekly_problem(gh, repo, workflow, today)
        if problem is None:
            print(f"{key}: a run has not ended, left as it is")
            return 0
        return condition(env, today, gh, issues, key, f"The {name} needs attention", problem,
                         f"{DOCS}#a-weekly-check-fails-or-is-off")

    for task in tasks:
        status |= attempt(f"the table row `{task.get('id', '?')}` failed",
                          lambda: due_task(env, gh, issues, task, today))
    for name, gateway in hosts.items():
        status |= attempt(f"the {name} site was not checked", lambda: site(name, gateway))
    for check in WEEKLY:
        status |= attempt(f"the weekly check `{check[3]}` was not checked", lambda: weekly(*check))
    status |= attempt("the backup watch was not checked", lambda: condition(
        env, today, gh, issues, "backup-watch-stopped", "The backup watch does not run",
        weekly_problem(gh, env["GITHUB_REPOSITORY"], "backup-watch.yml", today, limit=1,
                       only_schedule=True), f"{DOCS}#the-backup-watch-does-not-run"))
    status |= attempt("the release token was not reported", lambda: condition(
        env, today, gh, issues, "release-token", "The release token needs attention",
        token_problem(env.get("TOKEN_STATE", ""), today), f"{DOCS}#replace-keys-and-passwords"))
    if env.get("KEEPALIVE") != "success":
        failed.append("- the schedules could not be kept switched on")
    return status | condition(env, today, gh, issues, "broken", "The maintenance check is broken",
                              "\n".join(failed), f"{DOCS}#the-check-is-broken")


def email(result, env, today, gh):
    problem = None if result == "success" else (
        "The daily email check did not pass: the relay refuses the login or the sender, the key "
        "ends within 30 days or has no expiry date set, or the check did not run. See the "
        f"[runs](https://github.com/{env['GITHUB_REPOSITORY']}/actions/workflows/email-check.yml).")
    return condition(env, today, gh, our_issues(env, gh), "email-key", "The email check fails",
                     problem, "infra/README.md#when-email-fails")


def read_json(path, default):
    try:
        return json.loads(Path(path).read_text(encoding="utf-8"))
    except (OSError, ValueError):
        return default


def main(argv):
    env = os.environ
    if argv == ["token"]:
        state = token_state(env.get("TOKEN", ""))
        print(f"token: {state}")  # a date or a word, never the token
        with open(env["GITHUB_OUTPUT"], "a", encoding="utf-8") as output:
            output.write(f"state={state}\n")
        return 0
    if len(argv) == 2 and argv[0] == "email":
        return email(argv[1], env, date.today(), image_rescan.call_gh)
    if len(argv) == 2 and argv[0] == "run":
        # What cannot be read is reported as broken, never skipped.
        tasks = read_json(ROOT / ".github" / "maintenance.json", [{}])
        hosts = {name: read_json(Path(argv[1]) / f"{name}.json", None)
                 for name in ("staging", "prod")}
        return run(tasks, hosts, env, date.today(), image_rescan.call_gh)
    sys.exit(__doc__)


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
