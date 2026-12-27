#!/usr/bin/env python3
"""List the images each environment runs, and turn their Trivy reports into ONE GitHub issue
(#540, #994, NFR-SEC-1). Used by .github/workflows/image-rescan.yml; tested by test-image-rescan.py.

    image-rescan.py images <registry> <env>=<helm values as JSON> ...   prints the list as JSON
    image-rescan.py third-party <registry> <images.json> <env>=<rendered charts> ...
                                        prints that list with the third-party images added
    image-rescan.py newer <folder>      prints the newer versions to scan too, as "<name> <ref>"
    image-rescan.py report <folder>    images.json + one <env>-<component>.json per image

`report` exits 1 when there is something to do, after the issue was written. An image without a
readable report is "not scanned", never clean. Everything read from a scan is untrusted text.
"""

import functools
import http.client
import json
import os
import re
import subprocess
import sys
import urllib.error
import urllib.parse
import urllib.request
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


# --- the third-party images ---

# Held: listed without a deadline. The CloudNativePG operator stays where it is until #890 (raising
# it to 1.31), as in renovate.json; remove the line when that issue is done.
HOLDS = {"ghcr.io/cloudnative-pg/cloudnative-pg": "#890"}
# Databases: a new major needs its data converted, so "newer" stays inside the major that runs.
SAME_MAJOR = {"docker.io/library/postgres", "ghcr.io/cloudnative-pg/postgis"}
# `image:`, a CloudNativePG `imageName:`, a `..._IMAGE:` setting (the backup plugin names its sidecar
# only so), and images passed to an operator as `--...-image=`.
IMAGE_LINE = re.compile(
    r"""(?:^\s*(?:-\s+)?(?:image|imageName|[A-Z0-9_]*_IMAGE):[ \t]*|-image=)["']?(\w[\w./:@-]*)""", re.M)


def parts(ref):
    """(repository, tag, digest); the tag and the digest may be empty."""
    name, _, digest = ref.partition("@")
    tag = name.rsplit("/", 1)[-1].partition(":")[2]
    return (name[:-len(tag) - 1] if tag else name), tag, digest


def location(repo):
    """(registry, path) of a repository, with Docker Hub's short names spelled out."""
    host, _, path = repo.partition("/")
    if not path or not ("." in host or ":" in host):
        host, path = "docker.io", repo
    return host, path if host != "docker.io" or "/" in path else f"library/{path}"


def rendered(env, folder):
    """What one environment's rendered charts run. A chart that failed, or that shows no image,
    is listed without a ref, so that it is reported as not scanned."""
    folder = Path(folder)
    refs, failed = {}, [p.stem for p in folder.glob("*.failed")]
    for path in sorted(folder.glob("*.yaml")):
        here = IMAGE_LINE.findall(path.read_text(encoding="utf-8"))
        if not here:
            failed.append(path.stem)
        refs.update(dict.fromkeys(here))
    if not refs and not failed:
        failed = ["third-party"]
    return list(refs), sorted(failed)


def third_party(own_registry, listed, folders, find_newest):
    """The entries to add to `listed`, for the environments that are in it."""
    found = []
    for env, folder in folders.items():
        if not any(image["env"] == env for image in listed):
            continue  # never released: nothing runs there
        refs, failed = rendered(env, folder)
        refs = [r for r in refs if not r.lower().startswith(f"{own_registry}/")]
        names = {r: "-".join(location(parts(r)[0])[1].split("/")).lower() for r in refs}
        names = {r: n.removeprefix("library-") for r, n in names.items()}
        for ref in sorted(refs, key=lambda r: (names[r], r)):
            name, (repo, tag, digest) = names[ref], parts(ref)
            entry = {"env": env, "component": name, "ref": ref, "third_party": True}
            if list(names.values()).count(name) > 1:  # two versions of one image
                suffix = digest.rpartition(":")[2][:12] or re.sub(r"[^\w.-]", "-", tag)
                entry.update(component=f"{name}-{suffix}", base=name)  # the dates go by `base`
            if repo in HOLDS:
                entry["hold"] = HOLDS[repo]
            else:
                entry["newest"] = find_newest(ref)
            found.append(entry)
        found += [{"env": env, "component": name, "ref": "", "third_party": True} for name in failed]
    return found


def registry_get(url, method="GET", token=None):
    """(headers, body) of a registry request, with the anonymous token the registry asks for."""
    headers = {"Accept": ", ".join(f"application/vnd.{kind}+json" for kind in (
        "oci.image.index.v1", "docker.distribution.manifest.list.v2",
        "oci.image.manifest.v1", "docker.distribution.manifest.v2"))}
    if token:
        headers["Authorization"] = f"Bearer {token}"
    try:
        request = urllib.request.Request(url, headers=headers, method=method)
        with urllib.request.urlopen(request, timeout=30) as response:
            return response.headers, response.read()
    except urllib.error.HTTPError as error:
        ask = dict(re.findall(r'(\w+)="([^"]*)"', error.headers.get("WWW-Authenticate", "")))
        if error.code != 401 or token or not ask.get("realm", "").startswith("https://"):
            raise
        query = urllib.parse.urlencode({k: ask[k] for k in ("service", "scope") if k in ask})
        with urllib.request.urlopen(f"{ask['realm']}?{query}", timeout=30) as response:
            answer = json.load(response)
        return registry_get(url, method, answer.get("token") or answer["access_token"])


def api(host):
    return "https://" + ("registry-1.docker.io" if host == "docker.io" else host)


def list_tags(host, path):
    url, tags = f"{api(host)}/v2/{path}/tags/list?n=1000", []
    while url:
        headers, body = registry_get(url)
        tags += json.loads(body)["tags"]
        more = re.match(r'<([^>]+)>;\s*rel="next"', headers.get("Link") or "")
        url = urllib.parse.urljoin(url, more.group(1)) if more else None
    return tags


def tag_digest(host, path, tag):
    return registry_get(f"{api(host)}/v2/{path}/manifests/{tag}", "HEAD")[0]["Docker-Content-Digest"]


def newest(ref, tags=list_tags, digest=tag_digest):
    """The newest version of this image as a ref, "" if it runs it, None if that cannot be told."""
    repo, tag, pinned = parts(ref)

    def kind(text):  # 17.10-bookworm compares with 17.11-bookworm, not with 18.0-alpine or an rc
        return re.sub(r"\d+", "0", text)

    def numbers(text):
        return [int(n) for n in re.findall(r"\d+", text)]

    try:
        if pinned:
            now = digest(*location(repo), tag or "latest")
            if not now:
                return None
            return "" if now == pinned else f"{repo}:{tag or 'latest'}@{now}"
        if not numbers(tag):
            return None
        found = tags(*location(repo))
        if tag not in found:  # an empty or partial answer would read as "nothing newer"
            return None
        fixed = 1 if "/".join(location(repo)) in SAME_MAJOR else 0
        higher = [t for t in found if kind(t) == kind(tag) and numbers(t) > numbers(tag)
                  and numbers(t)[:fixed] == numbers(tag)[:fixed]]
        return f"{repo}:{max(higher, key=numbers)}" if higher else ""
    except (OSError, http.client.HTTPException, ValueError, KeyError, TypeError) as error:
        print(f"{ref}: could not look for a newer version: {error!r}", file=sys.stderr)
        return None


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


def report_file(image):
    return f"{image['env']}-{image['component']}"


def actionable(image, read):
    """A vendor's image with something that moving to a newer version could put right."""
    return bool(image.get("third_party") and not image.get("hold") and read and any(read))


def to_compare(folder):
    """(report name, ref) of each newer version whose scan decides what has a deadline."""
    folder = Path(folder)
    listed = json.loads((folder / "images.json").read_text(encoding="utf-8"))
    return [(f"{report_file(i)}.newer", i["newest"]) for i in listed if i.get("newest")
            and actionable(i, read_report(folder / f"{report_file(i)}.json", i["ref"]))]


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


def totals(rows):
    return (f"{sum(r['severity'] == 'CRITICAL' for r in rows)} critical, "
            f"{sum(r['severity'] == 'HIGH' for r in rows)} high")


def version(ref):
    _, tag, digest = parts(ref)
    return f"{tag}@{digest.rpartition(':')[2][:12]}" if digest else tag


def move_lines(rows, moves):
    """One line per vendor image: the action, how much it is worth and by when."""
    images = {}
    for row in rows:
        images.setdefault(row["image"], []).append(row)
    lines = []
    urgency = {image: min((not r["late"], r["due"]) for r in here) for image, here in images.items()}
    for image, here in sorted(images.items(), key=lambda i: urgency[i[0]]):
        old, new = moves[image]
        late = " **PAST DEADLINE**" if any(r["late"] for r in here) else ""
        lines.append(f"- {cell(image)}: move from {cell(old)} to {cell(new)}: {totals(here)}, "
                     f"earliest deadline {min(r['due'] for r in here)}{late}\n")
    head = "\nThird-party images to move (the run lists each finding):\n\n"
    return head + "".join(lines) if lines else ""


def waiting_lines(rows, stale):
    """What has no deadline, per image. `stale`: {image: why} for the end-of-life systems that no
    newer version would put right."""
    images = {(image, why): [] for image, why in stale.items()}
    for row in rows:
        images.setdefault((row["image"], row["due"]), []).append(row)
    lines = [f"- {cell(image)}: {totals(here)}, "
             f"{'end-of-life system, ' if image in stale else ''}{why}\n"
             for (image, why), here in sorted(images.items())]
    return "\nNo deadline (the run lists each finding):\n\n" + "".join(lines) if lines else ""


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

    dates, new = {}, 0
    missing, old_systems, fixable, unfixed, waiting = [], [], [], [], []
    stale, moves, scanned, unscanned = {}, {}, set(), set()
    for image in listed:
        name = f"{image['env']}/{image['component']}"
        # One record for all the versions of an image, so that a second one does not restart it.
        record = f"{image['env']}/{image.get('base', image['component'])}"
        read = read_report(folder / f"{report_file(image)}.json", image["ref"])
        theirs, hold, unchecked = image.get("third_party"), image.get("hold"), False
        # What the newest version still has, and whether its system is end-of-life. None: there
        # is no newer version to compare with.
        after = None
        if actionable(image, read):
            newer = image.get("newest")
            if newer:
                after = read_report(folder / f"{report_file(image)}.newer.json", newer)
                unchecked = after is None
            else:
                unchecked = newer is None and not hold
        if read is None or unchecked:
            missing.append(name if read is None else f"{name} (its newer version)")
            unscanned.add(record)
            continue
        rows, end_of_life = read
        scanned.add(record)
        why = f"held until {hold}" if hold else "waiting for the vendor"
        # By CVE alone: a package that only changed its name has not been corrected.
        still = {r["id"] for r in after[0]} if after else set()
        if end_of_life:
            if not theirs or (after and not after[1]):
                old_systems.append(name)
            else:
                stale[name] = why
        for row in rows:
            row["image"] = name
            # A vendor's finding is ours to act on only once a newer version no longer has it.
            if theirs and (after is None or row["id"] in still):
                row["due"] = why
                waiting.append(row)
                continue
            if not row["fixable"] and not theirs:
                unfixed.append(row)
                continue
            since = before.get(record, {}).get(key(row))
            new += since is None
            since = since or today.isoformat()
            dates.setdefault(record, {})[key(row)] = since
            due = date.fromisoformat(since) + timedelta(DEADLINE_DAYS.get(row["severity"], 30))
            # The day itself counts: the scan is weekly, so "after" would show a week late.
            row.update(due=due.isoformat(), late=today >= due, theirs=theirs)
            if theirs:
                moves[name] = (version(image["ref"]), version(image["newest"]))
            fixable.append(row)
    # What was not scanned keeps its dates. Without a list, or with a chart that did not render
    # and so hides its images, that is everything not scanned.
    if not listed or any(not image["ref"] for image in listed):
        unscanned |= set(before) - scanned
    for record in unscanned & set(before):
        dates[record] = {**before[record], **dates.get(record, {})}
    broken = bool(missing) or not listed
    late = sum(row["late"] for row in fixable)

    counts = (f"{len(fixable)} findings with a fix ({new} new, {late} past their deadline), "
              f"{len(unfixed) + len(waiting)} without a fix we can take, "
              f"{len(listed) - len(missing)} of {len(listed)} images scanned on {today.isoformat()}. [Run]({run})")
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
        summary.write(f"{counts}\n{notes}{waiting_lines(waiting, stale)}"
                      f"{tables(fixable + unfixed + waiting, 900_000)}")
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
cache: move the base image. To accept a risk, add it to `.trivyignore` with the reason. For a
third-party image, move to its newest version (chart values, cluster script or gitops repository).

**Deadlines**, from the first scan that saw a fix (for a third-party image: that no longer found it \
in the newest version): critical {DEADLINE_DAYS['CRITICAL']} days, high {DEADLINE_DAYS['HIGH']} days.

The next scan rewrites this text and closes the issue when it is clean.
{move_lines([r for r in fixable if r["theirs"]], moves)}{waiting_lines(waiting, stale)}"""
    room = MAX_BODY - len(head) - MIN_TABLES
    state = dump_dates(dates)
    if len(state) > room:
        state = NO_DATES
        head += "\n**The dates do not fit in this issue**, so the deadlines start again every scan.\n"
    ours_to_fix = [r for r in fixable if not r["theirs"]]
    body = head + tables(ours_to_fix, MAX_BODY - len(head) - len(state)) + f"\n{state}\n"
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
    if len(argv) >= 4 and argv[0] == "third-party":
        listed = json.loads(Path(argv[2]).read_text(encoding="utf-8"))
        folders = dict(arg.split("=", 1) for arg in argv[3:])
        known = functools.cache(newest)  # the environments mostly run the same images
        print(json.dumps(listed + third_party(argv[1], listed, folders, known), indent=2))
        return 0
    if len(argv) == 2 and argv[0] == "newer":
        for name, ref in to_compare(argv[1]):
            print(name, ref)
        return 0
    if len(argv) == 2 and argv[0] == "report":
        return report(argv[1], os.environ, date.today(), call_gh)
    sys.exit(__doc__)


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
