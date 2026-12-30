#!/usr/bin/env python3
"""Watch the database backups from outside the cluster and turn a fault into a GitHub issue
(#1024, D-40). Used by .github/workflows/backup-watch.yml; tested by test-backup-watch.py.

    backup-watch.py look <gitops checkout>   reads; writes `problems=<JSON>` to $GITHUB_OUTPUT
    backup-watch.py report                   opens and closes the issues from $PROBLEMS
    backup-watch.py newest <endpoint> <bucket> <environment> <folder>
        For the backup drill. Prints, as JSON, per database the newest finished base backup and
        the newest WAL file under <environment>/<database>/<folder>/, or null. The endpoint may be
        http. The key is in BACKUP_ACCESS_KEY and BACKUP_SECRET_KEY, the region in BACKUP_REGION
        (fr-par). Ends with 1 when the store cannot be listed.

The repository, its logs and its issues are public: no key, key id or response body goes into one.
"""

import hashlib
import hmac
import http.client
import importlib.util
import json
import os
import re
import subprocess
import sys
import time
import urllib.error
import urllib.parse
import urllib.request
import xml.etree.ElementTree
from datetime import date, datetime, timedelta, timezone
from pathlib import Path

spec = importlib.util.spec_from_file_location("maintenance", Path(__file__).with_name("maintenance.py"))
maintenance = importlib.util.module_from_spec(spec)
spec.loader.exec_module(maintenance)

ENDPOINT, REGION = "https://s3.fr-par.scw.cloud", "fr-par"
DATABASES = ("app", "authentik")
ENVIRONMENTS = ("staging", "prod")
KEY_DAYS = 30
BASE_LIMIT = timedelta(hours=26)  # a base backup every night
WAL_LIMIT = timedelta(minutes=60)  # the WAL is archived about every 10 minutes
RESTORE_GRACE = timedelta(hours=4)
# The folder names the chart allows. Only those go into the log.
SCHEMA = Path(__file__).resolve().parent.parent / "infra/helm/beekeepingit/values.schema.json"
FOLDER = json.loads(SCHEMA.read_text(encoding="utf-8"))["$defs"]["backupFolder"]["pattern"]
RUNBOOK = "docs/operations/backups.md#when-the-watch-reports-a-problem"


# --- the store ---


def signed_headers(endpoint, path, query, headers, access, secret, region, now):
    """`headers` with what AWS Signature Version 4 adds, for a GET with no body."""
    stamp = now.strftime("%Y%m%dT%H%M%SZ")
    empty = hashlib.sha256(b"").hexdigest()
    headers = {**headers, "Host": urllib.parse.urlsplit(endpoint).netloc,
               "x-amz-content-sha256": empty, "x-amz-date": stamp}
    lower = sorted((name.lower(), value.strip()) for name, value in headers.items())
    names = ";".join(name for name, _ in lower)
    request = "\n".join(["GET", urllib.parse.quote(path), query_string(query),
                         "".join(f"{name}:{value}\n" for name, value in lower), names, empty])
    scope = f"{stamp[:8]}/{region}/s3/aws4_request"
    text = "\n".join(["AWS4-HMAC-SHA256", stamp, scope, hashlib.sha256(request.encode()).hexdigest()])
    key = f"AWS4{secret}".encode()
    for part in scope.split("/"):
        key = hmac.new(key, part.encode(), hashlib.sha256).digest()
    signature = hmac.new(key, text.encode(), hashlib.sha256).hexdigest()
    headers["Authorization"] = (f"AWS4-HMAC-SHA256 Credential={access}/{scope},"
                                f"SignedHeaders={names},Signature={signature}")
    return headers


def query_string(query):
    encode = lambda text: urllib.parse.quote(text, safe="")
    return "&".join(f"{encode(k)}={encode(v)}" for k, v in sorted(query.items()))


def http_get(url, headers, read=True):
    """(status, body). A status of 0: no answer."""
    try:
        with urllib.request.urlopen(urllib.request.Request(url, headers=headers), timeout=30) as answer:
            return answer.status, answer.read() if read else b""
    except urllib.error.HTTPError as error:
        return error.code, error.read() if read else b""
    except (OSError, http.client.HTTPException):
        return 0, b""


class Refused(Exception):
    """A listing that did not work. Its words are the status and the error code, nothing else."""


def children(element, name):
    return [child for child in element if child.tag.rsplit("}", 1)[-1] == name]


def value(element, name):
    return next((child.text or "" for child in children(element, name)), "")


def when(text):
    return datetime.fromisoformat(text.replace("Z", "+00:00"))


class Store:
    def __init__(self, endpoint, bucket, access, secret, region=REGION, fetch=http_get,
                 wait=time.sleep, now=None):
        self.endpoint, self.bucket, self.region = endpoint.rstrip("/"), bucket, region
        self.access, self.secret = access, secret
        self.fetch, self.wait, self.now = fetch, wait, now

    def get(self, path, query=None, headers=None, read=True):
        query = query or {}
        headers = signed_headers(self.endpoint, path, query, headers or {}, self.access,
                                 self.secret, self.region, self.now or datetime.now(timezone.utc))
        url = f"{self.endpoint}{urllib.parse.quote(path)}?{query_string(query)}"
        return self.fetch(url.rstrip("?"), headers, read=read)

    def page(self, query):
        """One answer of ListObjectsV2. A fault is one that three tries see."""
        for attempt in range(3):
            if attempt:
                self.wait(10)
            status, body = self.get(f"/{self.bucket}", query)
            try:
                root = xml.etree.ElementTree.fromstring(body)
            except xml.etree.ElementTree.ParseError:
                root = None
            if status == 200 and root is not None and value(root, "IsTruncated"):
                return root
        code = value(root, "Code") if root is not None else ""
        code = f", {code}" if re.fullmatch(r"[A-Za-z0-9]{1,64}", code) else ""
        raise Refused(f"HTTP {status}{code}" if status else "no answer")

    def listing(self, prefix, delimiter=""):
        """(the objects as (key, time, size), the folders), of all pages."""
        query = {"list-type": "2", "prefix": prefix, **({"delimiter": delimiter} if delimiter else {})}
        objects, folders = [], []
        while True:
            root = self.page(query)
            objects += [(value(o, "Key"), when(value(o, "LastModified")), int(value(o, "Size")))
                        for o in children(root, "Contents")]
            folders += [value(f, "Prefix") for f in children(root, "CommonPrefixes")]
            if value(root, "IsTruncated") != "true":
                return objects, folders
            query["continuation-token"] = value(root, "NextContinuationToken")


def newest_files(store, environment, database, folder):
    """(the newest finished base backup, the newest WAL file), each (name, time) or None.
    Finished: its backup.info and a data.tar* that is not empty."""
    under = f"{environment}/{database}/{folder}"
    info, data = {}, set()
    for key, modified, size in store.listing(f"{under}/base/")[0]:
        backup, _, name = key[len(under) + len("/base/"):].rpartition("/")
        if name == "backup.info":
            info[backup] = modified
        elif name.startswith("data.tar") and size:
            data.add(backup)
    base = max(((b, t) for b, t in info.items() if b in data), key=lambda x: x[1], default=None)
    wal = max(store.listing(f"{under}/wals/")[0], key=lambda o: o[1], default=None)
    return base, (wal[0].rsplit("/", 1)[1], wal[1]) if wal else None


# --- since when a backup is due ---


def released(gitops, name, parse=None):
    """(what gitops gives the environment's release now, since when its `global.backups` is so).
    Since: the first commit on main (the merge) from which the value did not change."""
    path = f"apps/{name}/beekeepingit-helmrelease.yaml"

    def git(*args):
        return subprocess.run(["git", "-C", str(gitops), *args], check=True, capture_output=True,
                              text=True, encoding="utf-8").stdout

    def values(commit):
        return (parse or yaml)(git("show", f"{commit}:{path}"))["spec"]["values"]

    def backups(of):
        return (of.get("global") or {}).get("backups") or {}

    now, since = values("HEAD"), None
    for line in git("log", "--first-parent", "--format=%H %cI", "--", path).splitlines():
        commit, date_text = line.split()
        if backups(values(commit)) != backups(now):
            break
        since = when(date_text)
    return now, since


def yaml(text):
    done = subprocess.run(["yq", "-o=json", "."], input=text, check=True, capture_output=True,
                          text=True, encoding="utf-8")
    return json.loads(done.stdout)


def paused(pauses, since):
    """For how long of the time after `since` the cluster was paused."""
    return sum((max(to - max(start, since), timedelta()) for start, to in pauses), timedelta())


def cluster_pauses(env, name, gh, oldest, now):
    """The pauses that ended, the latest first, as [from, to], as far back as they can matter. A
    pause ends with the first run after it that worked. An `up` of a running cluster ends none."""
    found, after = [], []  # after: the runs since the next pause down, the latest first
    for off, conclusion, ended in maintenance.cluster_runs(env, name, gh):
        ended = when(ended)
        if off and after:
            worked = [t for t, result in after if result == "success"]
            found.append([ended, worked[-1] if worked else after[0][0]])
            after = []
        elif off and found:
            found[-1][0] = ended  # an earlier run of the same pause
        elif not off:
            after.append((ended, conclusion))
            # Nothing before a run that worked matters when it is older than every file and grace,
            # or the cluster has since run long enough for anything to be due.
            if conclusion == "success" and (ended <= min(oldest, now - RESTORE_GRACE)
                                            or now - ended - paused(found, ended) >= BASE_LIMIT):
                break
    return found


# --- the rules ---


def moment(at):
    return f"{at.astimezone(timezone.utc):%Y-%m-%d %H:%M:%S} UTC"


def key_date_problems(name, env, today):
    for suffix, words in (("APP_KEY_EXPIRES", "the app database's key"),
                          ("AUTHENTIK_KEY_EXPIRES", "the Authentik database's key"),
                          ("WATCH_KEY_EXPIRES", "the watch key")):
        variable = f"{name.upper()}_{suffix}"
        try:
            ends = date.fromisoformat(env.get(variable, ""))
        except ValueError:
            yield f"- no end date for {words} (variable `{variable}`)"
            continue
        if (ends - today).days <= KEY_DAYS:
            yield f"- {words} ends on {ends}"


def check(name, values, since, env, gh, now, fetch=http_get, wait=time.sleep, log=print):
    """What is wrong with the backups of an environment, "" when nothing is. The words hold times
    and no ages, so that they are the same from one hour to the next."""
    hosts = [h for h in map((values.get("gateway") or {}).get, maintenance.HOSTS) if h]
    if name == "prod" and hosts and all(h.endswith(".example") for h in hosts):
        log("prod: absent, not checked")
        return ""
    backups = (values.get("global") or {}).get("backups") or {}
    enabled, restore = bool(backups.get("enabled")), backups.get("restore")
    if not enabled and not restore:
        log(f"{name}: backups are off")
        return ""
    access, secret = (env.get(f"{name.upper()}_WATCH_{x}_KEY") for x in ("ACCESS", "SECRET"))
    if not access or not secret:
        return (f"- no watch key: the secrets `{name.upper()}_WATCH_ACCESS_KEY` and "
                f"`{name.upper()}_WATCH_SECRET_KEY` of the `backup-watch` environment")

    folder = str(backups.get("folder") or "1")
    wanted = {folder, str(restore["from"])} if restore else {folder}
    bucket = (((values.get("postgres") or {}).get("backup") or {}).get("bucket")
              or f"beekeepingit-backups-{name}")
    store = Store(ENDPOINT, bucket, access, secret, fetch=fetch, wait=wait, now=now)
    problems, newest = [], {}
    try:
        for database in DATABASES:
            under = f"{name}/{database}/"
            others = sorted({f[len(under):-1] for f in store.listing(under, "/")[1]} - wanted)
            if others:
                shown = [f for f in others if re.fullmatch(FOLDER, f)]
                more = [f"and {len(others) - len(shown)} more"] if len(shown) < len(others) else []
                log(f"{name} {database}: other folders: {', '.join(shown + more)}")
            newest[database] = newest_files(store, name, database, folder)
    except Refused as error:
        problems.append(f"- listing the bucket failed ({error})")

    # The bucket policy is what stops this key from reading, so it is tried, on a name that is not
    # there: a key that may read is told so (404). A file that is there is encrypted, and the store
    # can refuse it for the missing key alone (400), which would show nothing.
    if not problems:
        for database in DATABASES:
            path = f"/{bucket}/{name}/{database}/watch-read-test"
            for attempt in range(3):
                if attempt:
                    wait(10)
                status, _ = store.get(path, headers={"Range": "bytes=0-0"}, read=False)
                if status == 403:
                    break
            else:
                answer = f"HTTP {status}" if status else "no answer"
                problems.append(f"- the watch key is not refused a read ({answer})")
                break

    listed = len(newest) == len(DATABASES)
    problems += key_date_problems(name, env, now.date())
    if maintenance.cluster_state(env, name, gh) == "paused":
        log(f"{name}: paused, the times are not checked")
    elif enabled and listed:
        times = [found[1] for files in newest.values() for found in files if found]
        pauses = cluster_pauses(env, name, gh, min([since, *times]), now)
        start = max(since, pauses[0][1] if pauses else since)
        for database, (base, wal) in newest.items():
            for found, what, none, limit in (
                    (base, "finished base backup", "no finished base backup", BASE_LIMIT),
                    (wal, "WAL file", "no WAL file", WAL_LIMIT)):
                grace = RESTORE_GRACE if restore else limit
                # A base backup is nightly, so a pause moves its time by as long as it lasted: were
                # it counted anew, a cluster paused every day would never be late. The WAL gets its
                # whole time again.
                nightly = limit == BASE_LIMIT
                expected = since if nightly else start
                ends = expected + grace + (paused(pauses, since) if nightly else timedelta())
                if now < ends:
                    log(f"{name} {database}: {what}: grace until {moment(ends)}")
                    continue
                if found and now < found[1] + limit + (paused(pauses, found[1]) if nightly
                                                       else timedelta()):
                    continue
                if found:
                    problems.append(f"- `{database}`: the newest {what} in folder `{folder}` is "
                                    f"from {moment(found[1])}")
                else:
                    problems.append(f"- `{database}`: {none} in folder `{folder}`, "
                                    f"expected since {moment(expected)}")
    return "\n".join(problems)


# --- the two jobs ---


def look(gitops, env, gh, now, fetch=http_get, wait=time.sleep, read=released):
    """An environment that cannot be looked at is left out, which the report takes as broken."""
    problems, notes, code = {}, [], 0

    def log(line):
        print(line)
        notes.append(line)

    for name in ENVIRONMENTS:
        try:
            values, since = read(gitops, name)
            problems[name] = check(name, values, since, env, gh, now, fetch, wait, log)
            log(f"{name}: {problems[name] or 'ok'}")
        except Exception as error:  # noqa: BLE001 - whatever it is, this was not checked
            log(f"{name}: not checked ({type(error).__name__})")  # its words may hold an answer
            code = 1
    with open(env["GITHUB_OUTPUT"], "a", encoding="utf-8") as output:
        output.write(f"problems={json.dumps(problems)}\n")
    with open(env["GITHUB_STEP_SUMMARY"], "a", encoding="utf-8") as summary:
        summary.write("".join(f"{line}\n\n" for line in notes))
    return code


def report(env, today, gh):
    try:
        problems = json.loads(env.get("PROBLEMS", ""))
        checked = [name for name in ENVIRONMENTS if isinstance(problems.get(name), str)]
    except (ValueError, AttributeError):
        checked = []
    complete = len(checked) == len(ENVIRONMENTS) and env.get("LOOK_RESULT") == "success"
    issues, status = maintenance.our_issues(env, gh), 0
    for name in checked:
        status |= maintenance.condition(env, today, gh, issues, f"backup-{name}",
                                        f"The {name} database backups need attention",
                                        problems[name], RUNBOOK)
    return status | maintenance.condition(
        env, today, gh, issues, "backup-watch-broken", "The backup watch is broken",
        "" if complete else "- the `look` job gave no complete answer", RUNBOOK)


def newest(endpoint, bucket, environment, folder, env):
    store = Store(endpoint, bucket, env["BACKUP_ACCESS_KEY"], env["BACKUP_SECRET_KEY"],
                  env.get("BACKUP_REGION", REGION), wait=lambda _: time.sleep(1))

    def shown(found):
        return found and {"name": found[0], "time": f"{found[1]:%Y-%m-%dT%H:%M:%SZ}"}

    try:
        found = {database: newest_files(store, environment, database, folder)
                 for database in DATABASES}
    except Refused as error:
        print(f"listing the bucket failed ({error})", file=sys.stderr)
        return 1
    print(json.dumps({d: {"base": shown(b), "wal": shown(w)} for d, (b, w) in found.items()}))
    return 0


def main(argv):
    env = os.environ
    if len(argv) == 2 and argv[0] == "look":
        return look(argv[1], env, maintenance.image_rescan.call_gh, datetime.now(timezone.utc))
    if argv == ["report"]:
        return report(env, date.today(), maintenance.image_rescan.call_gh)
    if len(argv) == 5 and argv[0] == "newest":
        return newest(*argv[1:], env)
    sys.exit(__doc__)


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
