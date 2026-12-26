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
  * the `platform-operator` group exists everywhere.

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


def blueprint_entries(manifests):
    for doc in re.split(r"^---$", manifests, flags=re.M):
        if re.search(r"^  name: beekeepingit-authentik-blueprint$", doc, flags=re.M):
            text = uncommented(doc)
            # The list indentation, so an entry is found whatever its first key is.
            indent = re.search(r"^ +entries:\n( +)- ", text, flags=re.M).group(1)
            entries = re.split(rf"^{indent}- +", text, flags=re.M)[1:]
            if any(field(e, "model") is None for e in entries):
                sys.exit("✗ [seed-accounts] a blueprint entry has no readable `model`")
            return entries
    sys.exit("✗ [seed-accounts] no authentik blueprint ConfigMap in the render")


def field(entry, key):
    found = re.search(rf"\b{key}[\"']?: *([^\s,}}]+)", entry)
    return found.group(1).strip("\"'") if found else None


def users(entries):
    """{username: entry} for every user entry in the blueprint."""
    return {field(e, "username"): e for e in entries if field(e, "model") == USER_MODEL}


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
        if any(re.search(r"\bpassword(_hash)?[\"']?:\s*\S", e) for e in entries):
            problems.append(f"{name}: the blueprint sets a literal password")
        if any(password in manifests for password in passwords):
            problems.append(f"{name}: the seed password appears in the render")
        if "SEED_DEV_DATA" in uncommented(manifests):
            problems.append(f"{name}: a service would seed dev data (SEED_DEV_DATA)")
        if not has_operator_group(entries):
            problems.append(f"{name}: the platform-operator group is missing")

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
