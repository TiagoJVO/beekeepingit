#!/usr/bin/env python3
"""Fail when a tracked module or Dockerfile is in a directory that .github/dependabot.yml does not
name for its ecosystem, so that nothing would ever update it (#996, NFR-SEC-1). Needs yq.

Run by `task repo:dependabot` -> `task repo:lint`.
"""

import fnmatch
import json
import subprocess
import sys
from pathlib import Path, PurePosixPath

ECOSYSTEMS = {"go.mod": "gomod", "package.json": "npm", "pubspec.yaml": "pub", "Dockerfile": "docker"}


def matches(pattern, directory):
    """Segment by segment, as Dependabot reads it: `*` never crosses a `/`."""
    want, got = pattern.strip("/").split("/"), directory.strip("/").split("/")
    return len(want) == len(got) and all(map(fnmatch.fnmatchcase, got, want))


def unwatched(updates, files):
    """The (path, ecosystem) of every file that no entry of `updates` covers."""
    found = []
    for path in files:
        ecosystem = ECOSYSTEMS.get(PurePosixPath(path).name)
        if ecosystem is None:
            continue
        directory = "/".join(PurePosixPath(path).parts[:-1])
        patterns = [
            pattern
            for update in updates
            if update["package-ecosystem"] == ecosystem
            for pattern in update.get("directories", []) + [update.get("directory")]
            if pattern is not None
        ]
        if not any(matches(pattern, directory) for pattern in patterns):
            found.append((path, ecosystem))
    return found


def main():
    root = Path(__file__).resolve().parent.parent
    config = subprocess.check_output(
        ["yq", "-o=json", ".", str(root / ".github" / "dependabot.yml")], text=True, encoding="utf-8"
    )
    files = subprocess.check_output(["git", "ls-files"], cwd=root, text=True, encoding="utf-8")
    missing = unwatched(json.loads(config)["updates"], files.splitlines())
    for path, ecosystem in missing:
        print(f"[dependabot] {path}: no `{ecosystem}` entry of .github/dependabot.yml names its "
              "directory", file=sys.stderr)
    if missing:
        return 1
    print("[dependabot] every module and Dockerfile is watched")
    return 0


if __name__ == "__main__":
    sys.exit(main())
