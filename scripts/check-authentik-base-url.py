#!/usr/bin/env python3
# Authentik 2026.11 does not start without a base URL, and it stores the first value it is given
# (NFR-SEC-1, D-7, #1003). So in every overlay it must be the origin of the issuer the services
# trust, and a release that forgets `global.authOrigin` must fail instead of storing dev's.
# Needs helm and PyYAML, after `helm dependency build`. No cluster.
import subprocess
import sys
from pathlib import Path
from urllib.parse import urlsplit

import yaml

CHART = Path(__file__).resolve().parent.parent / "infra/helm/beekeepingit"
failed = []


def render(env, *extra):
    values = ["-f", str(CHART / f"environments/{env}.yaml")] if env else []
    return subprocess.run(
        ["helm", "template", "beekeepingit", str(CHART), *values, *extra],
        capture_output=True, text=True, check=False,
    )


def check(label, ok, detail=""):
    print(("ok   " if ok else "FAIL ") + label + ("" if ok else f" -- {detail}"))
    if not ok:
        failed.append(label)


for env in (None, "dev", "staging", "prod"):
    name = env or "base values"
    run = render(env)
    if run.returncode:
        check(f"{name}: renders", False, run.stderr[-500:])
        continue
    docs = {
        (d["kind"], d["metadata"]["name"]): d for d in yaml.safe_load_all(run.stdout) if d
    }
    secret = docs["Secret", "beekeepingit-authentik-config"]["stringData"]
    pod = docs["Deployment", "identity"]["spec"]["template"]["spec"]
    issuer = next(
        e["value"] for e in pod["containers"][0]["env"] if e["name"] == "OIDC_ISSUER_URL"
    )
    url = urlsplit(issuer)
    base = secret.get("AUTHENTIK_WEB__BASE_URL")
    check(f"{name}: the base URL is the issuer's origin", base == f"{url.scheme}://{url.netloc}",
          f"{base} for issuer {issuer}")

# A real environment whose values lack global.authOrigin keeps the dev default.
run = render("staging", "--set", "global.authOrigin=https://auth.beekeepingit.local:8443")
check("another host than the issuer's is refused",
      run.returncode != 0 and "global.authOrigin" in run.stderr, run.stderr[-300:] or "it rendered")

if failed:
    sys.exit(f"{len(failed)} base URL check(s) failed")
