#!/usr/bin/env python3
"""Guard: seed accounts and seed data render in dev/CI only (#899, NFR-SEC-1, FR-TEN-2).

The seed users have a published password and one of them is a platform operator, so an
environment that renders them by accident is open to anyone who reads this repo. Nothing
fails when that happens: login works, the app works. Hence this check on what each
environment actually RENDERS, which also catches a default that flips or an overlay that
forgets an override.

  * base values, staging and prod: no seed user except as a `state: absent` removal, no
    literal password, no SEED_DEV_DATA;
  * every user dev seeds has such a removal, so a new seed user cannot be left behind on a
    cluster that once ran with seeding on;
  * dev still seeds (e2e signs in with these users);
  * turning the switch on outside dev refuses to render;
  * the `platform-operator` group exists everywhere, with one operator account created once
    (`state: created`, or a deploy would reset its password) from a bcrypt hash, whose password
    is long, different on every render, and only in its Secret.

Needs `helm` on PATH and the chart's dependencies built (`helm dependency build`). Stdlib
only: the blueprint carries authentik `!Tags`, so entries are read as text.
Run by .github/workflows/helm-ci.yml.
"""

import re
import subprocess
import sys
from pathlib import Path

CHART = Path(__file__).resolve().parent.parent / "infra/helm/beekeepingit"
SWITCH = "global.seedDevData=true"
USER_MODEL = "authentik_core.user"
OPERATOR = "platform-operator"
OPERATOR_SECRET = "beekeepingit-platform-operator"
BCRYPT = r"bcrypt_sha256\$\$2a\$\d\d\$[./A-Za-z0-9]{53}"


def helm(*args):
    return subprocess.run(
        ["helm", "template", "beekeepingit", str(CHART), *args],
        capture_output=True,
        text=True,
        encoding="utf-8",
    )


def render(env):
    """Rendered manifests for an overlay, or for the bare chart defaults (env=None)."""
    result = helm(*(["-f", str(CHART / f"environments/{env}.yaml")] if env else []))
    if result.returncode:
        sys.exit(f"✗ [seed-accounts] {env or 'base values'} does not render:\n{result.stderr}")
    return result.stdout


def uncommented(text):
    return "\n".join(line for line in text.splitlines() if not line.lstrip().startswith("#"))


def document(manifests, name):
    for doc in re.split(r"^---$", manifests, flags=re.M):
        if re.search(rf"^  name: {name}$", doc, flags=re.M):
            return uncommented(doc)
    return ""


def blueprint_entries(manifests):
    text = document(manifests, "beekeepingit-authentik-blueprint")
    if not text:
        sys.exit("✗ [seed-accounts] no authentik blueprint ConfigMap in the render")
    # The list indentation, so an entry is found whatever its first key is.
    indent = re.search(r"^ +entries:\n( +)- ", text, flags=re.M).group(1)
    entries = re.split(rf"^{indent}- +", text, flags=re.M)[1:]
    if any(field(e, "model") is None for e in entries):
        sys.exit("✗ [seed-accounts] a blueprint entry has no readable `model`")
    return entries


def field(entry, key):
    found = re.search(rf"\b{key}[\"']?: *([^\s,}}]+)", entry)
    return found.group(1).strip("\"'") if found else None


def users(entries):
    """{username: entry} for every user entry in the blueprint except the operator."""
    found = {field(e, "username"): e for e in entries if field(e, "model") == USER_MODEL}
    found.pop(OPERATOR, None)
    return found


def operator_problems(manifests, entries):
    found = [
        e
        for e in entries
        if field(e, "model") == USER_MODEL and field(e, "username") == OPERATOR
    ]
    if len(found) != 1:
        return [f"expected one {OPERATOR} account, found {len(found)}"]
    entry, problems = found[0], []
    if field(entry, "state") != "created":
        problems.append(f"{OPERATOR} must be `state: created`, or a deploy resets its password")
    if not re.fullmatch(BCRYPT, field(entry, "password_hash") or ""):
        problems.append(f"{OPERATOR} has no bcrypt password hash")
    if not (field(entry, "email") or "").endswith("@beekeepingit.invalid"):
        problems.append(f"{OPERATOR} must default to an address nobody can own")
    if "groups: [!KeyOf group-platform-operator]" not in entry:
        problems.append(f"{OPERATOR} is not in the group")
    password = field(document(manifests, OPERATOR_SECRET), "password") or ""
    if len(password) < 32:
        problems.append(f"the {OPERATOR_SECRET} Secret has no strong generated password")
    elif manifests.count(password) != 1:
        problems.append(f"the {OPERATOR} password is rendered outside its Secret")
    return problems


def is_absent(entry):
    return re.search(r"^ +state: absent$", entry, flags=re.M) is not None


def has_operator_group(entries):
    return any(
        field(e, "model") == "authentik_core.group"
        and field(e, "name") == "platform-operator"
        and not is_absent(e)
        for e in entries
    )


def main():
    problems = []

    dev = render("dev")
    dev_entries = blueprint_entries(dev)
    seeds = users(dev_entries)
    passwords = {field(e, "password") for e in seeds.values()} - {None}
    if not seeds or len(passwords) == 0 or any(is_absent(e) for e in seeds.values()):
        problems.append("dev: the seed users the e2e suite signs in with are not rendered")
    if dev.count("name: SEED_DEV_DATA") != 2:
        problems.append("dev: identity and organizations must both get SEED_DEV_DATA")
    if not has_operator_group(dev_entries):
        problems.append("dev: the platform-operator group is missing")
    problems += [f"dev: {p}" for p in operator_problems(dev, dev_entries)]
    operator_passwords = [field(document(dev, OPERATOR_SECRET), "password")]

    for env in (None, "staging", "prod"):
        name = env or "base values"
        manifests = render(env)
        entries = blueprint_entries(manifests)
        found = users(entries)
        for username, entry in found.items():
            if not is_absent(entry):
                problems.append(f"{name}: renders the user {username}")
        for username in seeds.keys() - found.keys():
            problems.append(f"{name}: a leftover {username} is not removed (`state: absent`)")
        problems += [f"{name}: {p}" for p in operator_problems(manifests, entries)]
        operator_passwords.append(field(document(manifests, OPERATOR_SECRET), "password"))
        if any(
            re.search(r"\bpassword[\"']?:\s*\S", e)
            or ("password_hash" in e and field(e, "username") != OPERATOR)
            for e in entries
        ):
            problems.append(f"{name}: the blueprint sets a literal password")
        if any(password in manifests for password in passwords):
            problems.append(f"{name}: the seed password appears in the render")
        if "SEED_DEV_DATA" in uncommented(manifests):
            problems.append(f"{name}: a service would seed dev data (SEED_DEV_DATA)")
        if not has_operator_group(entries):
            problems.append(f"{name}: the platform-operator group is missing")

    if len(set(operator_passwords)) != len(operator_passwords):
        problems.append(f"the {OPERATOR} password is the same in two renders")

    for env in ("staging", "prod"):
        result = helm("-f", str(CHART / f"environments/{env}.yaml"), "--set", SWITCH)
        if result.returncode == 0:
            problems.append(f"{env}: renders with {SWITCH}, which must be refused outside dev")
        elif "seedDevData" not in result.stderr:
            problems.append(f"{env}: {SWITCH} fails for another reason:\n{result.stderr}")

    for problem in problems:
        print(f"✗ [seed-accounts] {problem}", file=sys.stderr)
    if problems:
        return 1
    print(f"› [seed-accounts] {len(seeds)} seed users in dev only, removed everywhere else")
    return 0


if __name__ == "__main__":
    sys.exit(main())
