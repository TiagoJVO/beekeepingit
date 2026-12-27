#!/usr/bin/env python3
"""What the gateway refuses on the auth host (#563, #416, NFR-SEC-1, auth.md §8.21 and §8.25).

Renders the chart in every overlay, with the per-IP limits on. On both TLS and plain routers a
middleware that lets nobody through must meet: PUT and PATCH on authentik's source connections,
in every spelling of the path; and any spelling of an /api path with an encoded slash, which
would otherwise pass the path rules. Ordinary requests, DELETE included, must not. Run by
helm-ci.yml after `helm dependency build`.
"""

import itertools
import re
import subprocess
import sys
from pathlib import Path

import yaml

CHART = Path(__file__).resolve().parent.parent / "infra/helm/beekeepingit"
DENY_ALL = {"sourceRange": ["255.255.255.255/32"]}
EDITS = "/api/v3/sources/user_connections"
ORDINARY = (
    "/api/v3/flows/executor/default-authentication-flow/",
    "/api/v3/core/users/me/",
    "/application/o/token/",
    "/if/flow/default-authentication-flow/",
)


def spellings(path):
    """`path` with every choice of its inner slashes encoded, the literal one first."""
    parts = path.strip("/").split("/")
    for joints in itertools.product(("/", "%2F", "%2f"), repeat=len(parts) - 1):
        yield "/" + parts[0] + "".join(j + p for j, p in zip(joints, parts[1:]))


def problems(env):
    overlay = ["-f", str(CHART / f"environments/{env}.yaml")] if env else []
    rendered = subprocess.run(
        ["helm", "template", "beekeepingit", str(CHART), *overlay,
         "--set", "gateway.authRateLimits.enabled=true",
         "--api-versions", "traefik.io/v1alpha1/Middleware"],
        check=True, capture_output=True, text=True, encoding="utf-8",
    ).stdout
    docs = [d for d in yaml.safe_load_all(rendered) if d]
    middlewares = {d["metadata"]["name"]: d["spec"] for d in docs if d["kind"] == "Middleware"}
    closed = {n for n, spec in middlewares.items() if spec.get("ipAllowList") == DENY_ALL}
    hosts, limited = set(), set()
    for d in docs:
        if d["kind"] != "Ingress":
            continue
        chain = d["metadata"].get("annotations", {}).get(
            "traefik.ingress.kubernetes.io/router.middlewares", "")
        for rule in d["spec"]["rules"]:
            for p in rule["http"]["paths"]:
                if p["backend"]["service"]["name"] == "authentik-server":
                    hosts.add(rule["host"])
                    if any("rateLimit" in s and chain.endswith(f"-{n}@kubernetescrd")
                           for n, s in middlewares.items()):
                        limited.add(p["path"])
    if not hosts or not limited:
        return ["no auth host or no rate-limited path rendered, nothing was checked"]
    found = []
    for host, tls in itertools.product(sorted(hosts), (True, False)):
        where = f"{host} ({'TLS' if tls else 'plain'})"
        # (path pattern, methods or None for all) of every route that lets nobody through
        refused = []
        for d in docs:
            if d["kind"] != "IngressRoute" or ("tls" in d["spec"]) != tls:
                continue
            for route in d["spec"]["routes"]:
                first = (route.get("middlewares") or [{}])[0].get("name")
                parsed = re.fullmatch(
                    rf"Host\(`{re.escape(host)}`\) && PathRegexp\(`([^`]+)`\)"
                    r"(?: && \((Method\(`[A-Z]+`\)(?: \|\| Method\(`[A-Z]+`\))*)\))?",
                    route["match"],
                )
                if first in closed and parsed and route.get("priority", 0) >= 1000:
                    methods = parsed[2] and set(re.findall(r"`([A-Z]+)`", parsed[2]))
                    refused.append((re.compile(parsed[1]), methods))

        def is_refused(method, path):
            return any((m is None or method in m) and p.search(path) for p, m in refused)

        for method, path in itertools.product(("PUT", "PATCH"), spellings(EDITS + "/oauth")):
            if not is_refused(method, path):
                found.append(f"{where}: {method} {path} is not refused")
                break
        for path in sorted(limited):
            missed = [p for p in list(spellings(path))[1:] if not is_refused("POST", p)]
            if missed:
                found.append(f"{where}: {missed[0]} passes by the limit on {path}")
        for method, path in [("DELETE", EDITS + "/oauth/1/"), ("GET", EDITS + "/all/")] + [
            ("POST", p) for p in ORDINARY
        ]:
            if is_refused(method, path):
                found.append(f"{where}: {method} {path} is refused")
    return found


def main():
    failed = False
    for env in ("", "dev", "staging", "prod"):
        for problem in problems(env):
            print(f"FAIL [{env or 'base'}] {problem}", file=sys.stderr)
            failed = True
    if not failed:
        print("ok: every overlay refuses the edits and the encoded spellings at the gateway")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
