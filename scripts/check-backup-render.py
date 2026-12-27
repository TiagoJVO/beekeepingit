#!/usr/bin/env python3
"""Check what the backup switch renders in the umbrella chart (NFR-DR-1, #92).

Run by helm-ci.yml. HELM overrides the helm command.
"""

import os
import re
import shlex
import subprocess
import sys

import yaml

CHART = "infra/helm/beekeepingit"
HELM = shlex.split(os.environ.get("HELM", "helm"))
CLUSTER = "beekeepingit-postgres"
PLUGIN = "barman-cloud.cloudnative-pg.io"
# The dev seed users get new ids and password hashes on every render.
RANDOM = re.compile(r'bcrypt_sha256[^"]+|[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}')

ON = ["--set", "global.backups.enabled=true"]
RESTORE = ON + [
    "--set-string", "global.backups.folder=2",
    "--set-string", "global.backups.restore.from=1",
    "--set-string", "global.backups.restore.targetTime=2026-01-02T03:04:05Z",
]


def helm(env, args):
    command = HELM + ["template", "beekeepingit", CHART, "-f", f"{CHART}/environments/{env}.yaml",
                      "--api-versions", "traefik.io/v1alpha1/Middleware"] + args
    return subprocess.run(command, capture_output=True, text=True, check=False)


def render(env, args=()):
    result = helm(env, list(args))
    check(result.returncode == 0, f"{env} {args}: render failed\n{result.stderr}")
    docs = {}
    for doc in yaml.safe_load_all(RANDOM.sub("random", result.stdout)):
        if doc:
            # Secrets hold random passwords and certificates, which differ on every render.
            if doc["kind"] == "Secret":
                doc = {"kind": "Secret"} | {"metadata": doc["metadata"]}
            key = (doc["kind"], doc["metadata"]["name"])
            check(key not in docs, f"{env}: {key} rendered twice")
            docs[key] = doc
    return docs


def check(ok, what):
    if not ok:
        sys.exit(f"::error::{what}")


def is_hook(doc):
    return "post-install" in doc["metadata"].get("annotations", {}).get("helm.sh/hook", "")


def replicas(docs):
    return {name: d["spec"]["replicas"] for (kind, name), d in docs.items() if kind == "Deployment"}


def auth_routes(docs):
    """Ingresses that send traffic to authentik."""
    return {
        name
        for (kind, name), d in docs.items()
        if kind == "Ingress"
        for rule in d["spec"].get("rules", [])
        for path in rule["http"]["paths"]
        if path["backend"]["service"]["name"].startswith("authentik")
    }


def changed(before, after):
    return {key for key in before.keys() & after.keys() if before[key] != after[key]}


def check_environment(env):
    off = render(env)
    cluster = ("Cluster", CLUSTER)
    for kind, name in off:
        check(kind not in ("ObjectStore", "ScheduledBackup", "CronJob"),
              f"{env}: {kind}/{name} renders with backups off")
    for field in ("plugins", "externalClusters"):
        check(field not in off[cluster]["spec"], f"{env}: spec.{field} renders with backups off")

    on = render(env, ON)
    store = ("ObjectStore", f"{CLUSTER}-backups")
    schedule = ("ScheduledBackup", f"{CLUSTER}-1")
    heartbeat = ("CronJob", f"{CLUSTER}-heartbeat")
    check(set(on) - set(off) == {store, schedule, heartbeat} and not set(off) - set(on),
          f"{env}: switching on adds {set(on) - set(off)}, removes {set(off) - set(on)}")
    check(changed(off, on) == {cluster}, f"{env}: switching on changes {changed(off, on)}")
    spec = dict(on[cluster]["spec"])
    plugins = spec.pop("plugins")
    check(spec == off[cluster]["spec"], f"{env}: switching on changes more than spec.plugins")
    check(plugins == [{"name": PLUGIN, "isWALArchiver": True,
                       "parameters": {"barmanObjectName": store[1], "serverName": "1"}}],
          f"{env}: unexpected plugins {plugins}")
    configuration = on[store]["spec"]["configuration"]
    check(configuration["destinationPath"] == f"s3://beekeepingit-backups-{env}/{env}/app",
          f"{env}: unexpected destinationPath {configuration['destinationPath']}")
    check("retentionPolicy" not in on[store]["spec"],
          f"{env}: the cluster's key cannot delete, so the plugin must not apply retention")
    check(on[schedule]["spec"]["immediate"] is True, f"{env}: a new folder must get a base backup")

    renamed = render(env, ON + ["--set-string", "global.backups.folder=2"])
    check(("ScheduledBackup", f"{CLUSTER}-2") in renamed and schedule not in renamed,
          f"{env}: the ScheduledBackup is not named by folder")

    restore = render(env, RESTORE)
    hooks = {key for key, doc in off.items() if is_hook(doc)}
    check(any(name.endswith("-migrate") for _, name in hooks), f"{env}: no migrate hook found")
    check(("Job", f"{CLUSTER}-schema-grants") in hooks, f"{env}: no grants hook found")
    check(not any(is_hook(doc) for doc in restore.values()), f"{env}: hooks render during a restore")
    before = replicas(off)
    held = {name for name, count in replicas(restore).items() if count == 0}
    want = set(before) - {"pwa", "admin", "beekeepingit-mailpit"}
    check({"sync", "beekeepingit-powersync", "identity"} <= want and held == want,
          f"{env}: at zero replicas {held}, expected {want}")
    check(all(count == before[name] for name, count in replicas(restore).items() if name not in held),
          f"{env}: a restore changes other replica counts")
    check(auth_routes(off), f"{env}: no auth route found")
    check(not auth_routes(restore),
          f"{env}: authentik stays public during a restore: {auth_routes(restore)}")

    spec = restore[cluster]["spec"]
    recovery = {"source": "backup", "database": "beekeepingit", "owner": "beekeepingit",
                "recoveryTarget": {"targetTime": "2026-01-02T03:04:05Z"}}
    check(spec["bootstrap"] == {"recovery": recovery}, f"{env}: unexpected {spec['bootstrap']}")
    check(spec["externalClusters"] == [{"name": "backup", "plugin": {
        "name": PLUGIN, "parameters": {"barmanObjectName": store[1], "serverName": "1"}}}],
        f"{env}: unexpected {spec['externalClusters']}")
    check(spec["plugins"][0]["parameters"]["serverName"] == "2",
          f"{env}: the restored database must archive into the new folder")


def check_values():
    off = render("dev", ["--set-string", "global.backups.folder=2",
                         "--set-string", "global.backups.restore.from=1",
                         "--set-string", "global.backups.restore.targetTime=2026-01-02T03:04:05Z"])
    check("plugins" not in off[("Cluster", CLUSTER)]["spec"]
          and ("ObjectStore", f"{CLUSTER}-backups") in off,
          "a restore with backups off must read the store and archive nothing")

    restore_2 = ["--set-string", "global.backups.folder=2", "--set-string"]
    refused = {
        "restore from the folder it archives to": ["--set-string", "global.backups.restore.from=1"],
        "a folder that is a number": ["--set", "global.backups.folder=2"],
        "a folder that is not a name": ["--set-string", "global.backups.folder=../1"],
        "enabled that is not a boolean": ["--set-string", "global.backups.enabled=false"],
        # The newest point is the first gap in the archive, which can be long past.
        "a restore without a target time": restore_2 + ["global.backups.restore.from=1"],
        "a restore without from": restore_2 + ["global.backups.restore.targetTime=2026-01-02T03:04:05Z"],
        "a target time without a zone": restore_2 + [
            "global.backups.restore.from=1",
            "--set-string", "global.backups.restore.targetTime=2026-01-02 03:04:05"],
        "a misspelt key": ["--set", "global.backups.enable=true"],
    }
    for what, args in refused.items():
        check(helm("dev", args).returncode != 0, f"the chart renders {what}")


def main():
    for env in ("dev", "staging", "prod"):
        check_environment(env)
        print(f"{env}: backups off, on and restore render as expected")
    check_values()
    print("bad values are refused")


if __name__ == "__main__":
    main()
