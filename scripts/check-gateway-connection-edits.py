#!/usr/bin/env python3
"""The gateway refuses changing a linked sign-in method (#563, NFR-SEC-1, auth.md §8.25).

Renders the gateway chart in every overlay: PUT and PATCH under authentik's source-connection API
must meet a middleware that lets nobody through, on both TLS and plain routers. DELETE, which
unlinks, must not. Run by helm-ci.yml after `helm dependency build`.
"""

import subprocess
import sys
from pathlib import Path

import yaml

CHART = Path(__file__).resolve().parent.parent / "infra/helm/beekeepingit"
API = "PathPrefix(`/api/v3/sources/user_connections`) && (Method(`PUT`) || Method(`PATCH`))"


def problems(env):
    overlay = ["-f", str(CHART / f"environments/{env}.yaml")] if env else []
    rendered = subprocess.run(
        ["helm", "template", "beekeepingit", str(CHART), *overlay,
         "--api-versions", "traefik.io/v1alpha1/Middleware"],
        check=True, capture_output=True, text=True, encoding="utf-8",
    ).stdout
    docs = [d for d in yaml.safe_load_all(rendered) if d]
    closed = {
        d["metadata"]["name"]
        for d in docs
        if d["kind"] == "Middleware"
        and d["spec"].get("ipAllowList") == {"sourceRange": ["255.255.255.255/32"]}
    }
    hosts = {
        rule["host"]
        for d in docs if d["kind"] == "Ingress"
        for rule in d["spec"]["rules"]
        if any(p["backend"]["service"]["name"] == "authentik-server" for p in rule["http"]["paths"])
    }
    found = []
    if not hosts:
        return ["no Ingress routes to authentik-server, nothing was checked"]
    for host in sorted(hosts):
        for tls in (True, False):
            match = f"Host(`{host}`) && {API}"
            if not any(
                route["match"] == match
                and [m["name"] for m in route.get("middlewares", [])][:1] != []
                and route["middlewares"][0]["name"] in closed
                and route.get("priority", 0) >= 1000
                for d in docs
                if d["kind"] == "IngressRoute" and ("tls" in d["spec"]) == tls
                for route in d["spec"]["routes"]
            ):
                found.append(f"no {'TLS' if tls else 'plain'} route refuses `{match}`")
    return found


def main():
    failed = False
    for env in ("", "dev", "staging", "prod"):
        for problem in problems(env):
            print(f"FAIL [{env or 'base'}] {problem}", file=sys.stderr)
            failed = True
    if not failed:
        print("ok: every overlay refuses PUT and PATCH on the source connections")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
