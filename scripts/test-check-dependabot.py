#!/usr/bin/env python3
"""Behaviour test for check-dependabot.py (#996, NFR-SEC-1). Stdlib-only.

Run by `task repo:dependabot` -> `task repo:lint`.
"""

import importlib.util
import unittest
from pathlib import Path

SCRIPT = Path(__file__).resolve().parent / "check-dependabot.py"
spec = importlib.util.spec_from_file_location("check_dependabot", SCRIPT)
check = importlib.util.module_from_spec(spec)
spec.loader.exec_module(check)

UPDATES = [
    {"package-ecosystem": "github-actions", "directory": "/"},
    {"package-ecosystem": "gomod", "directories": ["/services/*"]},
    {"package-ecosystem": "npm", "directories": ["/admin", "/client/e2e"]},
    {"package-ecosystem": "pub", "directory": "/client"},
    {"package-ecosystem": "docker", "directories": ["/client", "/services/*"]},
]

FILES = [
    "README.md",
    "services/apiaries/go.mod",
    "services/apiaries/Dockerfile",
    "admin/package.json",
    "client/e2e/package.json",
    "client/pubspec.yaml",
    "client/Dockerfile",
]


class Unwatched(unittest.TestCase):
    def test_every_file_watched(self):
        self.assertEqual(check.unwatched(UPDATES, FILES), [])

    def test_missing_module_in_each_ecosystem(self):
        for path, ecosystem in (
            ("tools/gen/go.mod", "gomod"),
            ("tools/gen/package.json", "npm"),
            ("tools/gen/pubspec.yaml", "pub"),
            ("tools/gen/Dockerfile", "docker"),
        ):
            with self.subTest(ecosystem):
                self.assertEqual(check.unwatched(UPDATES, FILES + [path]), [(path, ecosystem)])

    def test_a_star_is_one_directory_only(self):
        path = "services/apiaries/tools/go.mod"
        self.assertEqual(check.unwatched(UPDATES, [path]), [(path, "gomod")])

    def test_directory_named_for_another_ecosystem(self):
        # admin/ is listed for npm only.
        self.assertEqual(
            check.unwatched(UPDATES, ["admin/Dockerfile"]), [("admin/Dockerfile", "docker")]
        )

    def test_root(self):
        self.assertEqual(check.unwatched(UPDATES, ["package.json"]), [("package.json", "npm")])
        root = [{"package-ecosystem": "npm", "directory": "/"}]
        self.assertEqual(check.unwatched(root, ["package.json"]), [])


if __name__ == "__main__":
    unittest.main()
