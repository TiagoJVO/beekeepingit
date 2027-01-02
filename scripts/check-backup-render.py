#!/usr/bin/env python3
"""Check what the backup switch and the switch for Authentik's own database render in the umbrella
chart (NFR-DR-1, D-40, #92).

Run by helm-ci.yml. HELM overrides the helm command.
"""

import contextlib
import http.server
import json
import os
import re
import shlex
import subprocess
import sys
import tempfile
import threading

import yaml

CHART = "infra/helm/beekeepingit"
HELM = shlex.split(os.environ.get("HELM", "helm"))
CLUSTER = "beekeepingit-postgres"
AUTHENTIK_CLUSTER = "authentik-db"
AUTHENTIK_SECRET = "beekeepingit-authentik-db"
# The most WAL a replication slot may hold in the app's database: 40% of its volume, 512MB at least.
SLOT_WAL_LIMIT = {"dev": "512MB", "staging": "4096MB", "prod": "4096MB"}
# Each database: its Cluster, its folder in the store, and the database and owner inside it.
APP = (CLUSTER, "app", "beekeepingit")
# The nightly purge of deleted organizations and PowerSync's compaction (#506), not a part of the
# backups.
NIGHTLY = (("CronJob", "organization-purge"), ("CronJob", "beekeepingit-powersync-compact"))
AUTHENTIK = (AUTHENTIK_CLUSTER, "authentik", "authentik")
PLUGIN = "barman-cloud.cloudnative-pg.io"
# The dev seed users get new ids and password hashes on every render.
RANDOM = re.compile(r'bcrypt_sha256[^"]+|[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}')

# What an overlay itself says about backups follows its environment, so each render states it.
OFF = ["--set", "global.backups.enabled=false"]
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
    result = helm(env, OFF + list(args))
    check(result.returncode == 0, f"{env} {args}: render failed\n{result.stderr}")
    docs = {}
    for doc in yaml.safe_load_all(RANDOM.sub("random", result.stdout)):
        if doc:
            # Secrets hold random passwords and certificates, which differ on every render.
            if doc["kind"] == "Secret":
                doc = secret_facts(doc)
            key = (doc["kind"], doc["metadata"]["name"])
            check(key not in docs, f"{env}: {key} rendered twice")
            docs[key] = doc
    return docs


def secret_facts(doc):
    """What of a Secret does not change from one render to the next."""
    data = doc.get("stringData") or {}
    kept = {k: data[k] for k in ("username", "AUTHENTIK_POSTGRESQL__HOST") if k in data}
    return {"kind": "Secret", "metadata": doc["metadata"], "type": doc.get("type"), "stringData": kept}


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


def own(on):
    return ["--set", f"global.authentikCnpgCluster={'true' if on else 'false'}"]


def check_environment(env, authentik):
    databases = [APP] + ([AUTHENTIK] if authentik else [])
    clusters = {("Cluster", name) for name, _, _ in databases}
    flag = own(authentik)
    off = render(env, flag)
    for job in NIGHTLY:
        check(job in off, f"{env}: {job[1]} does not render")
    for kind, name in off:
        check((kind, name) in NIGHTLY or kind not in ("ObjectStore", "ScheduledBackup", "CronJob"),
              f"{env}: {kind}/{name} renders with backups off")
    check({key for key in off if key[0] == "Cluster"} == clusters, f"{env}: unexpected Clusters")
    for cluster in clusters:
        for field in ("plugins", "externalClusters"):
            check(field not in off[cluster]["spec"],
                  f"{env}: {cluster[1]} spec.{field} renders with backups off")

    on = render(env, flag + ON)
    added = {key for name, _, _ in databases for key in (
        ("ObjectStore", f"{name}-backups"), ("ScheduledBackup", f"{name}-1"),
        ("CronJob", f"{name}-heartbeat"))}
    check(set(on) - set(off) == added and not set(off) - set(on),
          f"{env}: switching on adds {set(on) - set(off)}, removes {set(off) - set(on)}")
    check(changed(off, on) == clusters, f"{env}: switching on changes {changed(off, on)}")
    app_store = on[("ObjectStore", f"{CLUSTER}-backups")]["spec"]
    for name, path, database in databases:
        cluster, store = ("Cluster", name), f"{name}-backups"
        spec = dict(on[cluster]["spec"])
        plugins = spec.pop("plugins")
        check(spec == off[cluster]["spec"], f"{env}: switching on changes more than spec.plugins")
        check(plugins == [{"name": PLUGIN, "isWALArchiver": True,
                           "parameters": {"barmanObjectName": store, "serverName": "1"}}],
              f"{env}: unexpected plugins {plugins}")
        stored = on[("ObjectStore", store)]["spec"]
        destination = stored["configuration"]["destinationPath"]
        check(destination == f"s3://beekeepingit-backups-{env}/{env}/{path}",
              f"{env}: unexpected destinationPath {destination}")
        # Each database's own storage key and encryption key (#1035).
        keys = {field: {"name": f"beekeepingit-backup-{path}", "key": key} for field, key in (
            ("accessKeyId", "ACCESS_KEY_ID"), ("secretAccessKey", "ACCESS_SECRET_KEY"),
            ("sseCustomerKey", "SSE_KEY"))}
        check(stored["configuration"]["s3Credentials"] == keys,
              f"{env}: unexpected {stored['configuration']['s3Credentials']}")
        # The plugin takes one or the other, and `encryption` would ask the store for its own key.
        check(not any("encryption" in (stored["configuration"].get(part) or {}) for part in ("data", "wal")),
              f"{env}: {store} sets `encryption` beside its own key")
        check("endpointCA" not in stored["configuration"], f"{env}: {store} trusts another authority")
        # The same values for both databases, but for the folder and the keys.
        own_to_each = {"destinationPath": None, "s3Credentials": None}
        same = dict(stored, configuration=dict(stored["configuration"], **own_to_each))
        app = dict(app_store, configuration=dict(app_store["configuration"], **own_to_each))
        check(same == app, f"{env}: {store} differs from the app's in more than its path and keys")
        check("retentionPolicy" not in stored,
              f"{env}: the cluster's key cannot delete, so the plugin must not apply retention")
        schedule = on[("ScheduledBackup", f"{name}-1")]["spec"]
        check(schedule["immediate"] is True and schedule["cluster"]["name"] == name,
              f"{env}: a new folder of {name} must get a base backup")
        beat = on[("CronJob", f"{name}-heartbeat")]["spec"]["jobTemplate"]["spec"]["template"]
        variables = {e["name"]: e for e in beat["spec"]["containers"][0]["env"]}
        secret = AUTHENTIK_SECRET if database == "authentik" else f"{name}-app"
        check(variables["PGHOST"]["value"] == f"{name}-rw"
              and variables["PGDATABASE"]["value"] == database
              and variables["PGPASSWORD"]["valueFrom"]["secretKeyRef"]["name"] == secret,
              f"{env}: the heartbeat of {name} writes elsewhere")

    renamed = render(env, flag + ON + ["--set-string", "global.backups.folder=2"])
    for name, _, _ in databases:
        check(("ScheduledBackup", f"{name}-2") in renamed
              and ("ScheduledBackup", f"{name}-1") not in renamed,
              f"{env}: the ScheduledBackup of {name} is not named by folder")

    restore = render(env, flag + RESTORE)
    hooks = {key for key, doc in off.items() if is_hook(doc)}
    check(any(name.endswith("-migrate") for _, name in hooks), f"{env}: no migrate hook found")
    check(("Job", f"{CLUSTER}-schema-grants") in hooks, f"{env}: no grants hook found")
    check((("Job", f"{AUTHENTIK_CLUSTER}-grants") in hooks) == authentik,
          f"{env}: unexpected grants hook for {AUTHENTIK_CLUSTER}")
    check(not any(is_hook(doc) for doc in restore.values()), f"{env}: hooks render during a restore")
    check(not any(job in restore for job in NIGHTLY), f"{env}: a nightly job renders during a restore")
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

    for name, _, database in databases:
        spec = restore[("Cluster", name)]["spec"]
        recovery = {"source": "backup", "database": database, "owner": database,
                    "recoveryTarget": {"targetTime": "2026-01-02T03:04:05Z"}}
        if database == "authentik":
            recovery["secret"] = {"name": AUTHENTIK_SECRET}
        check(spec["bootstrap"] == {"recovery": recovery}, f"{env}: unexpected {spec['bootstrap']}")
        check(spec["externalClusters"] == [{"name": "backup", "plugin": {
            "name": PLUGIN, "parameters": {"barmanObjectName": f"{name}-backups", "serverName": "1"}}}],
            f"{env}: unexpected {spec['externalClusters']}")
        check(spec["plugins"][0]["parameters"]["serverName"] == "2",
              f"{env}: the restored database must archive into the new folder")


def selects(selector, labels):
    if any(labels.get(k) != v for k, v in (selector.get("matchLabels") or {}).items()):
        return False
    for rule in selector.get("matchExpressions") or []:
        inside = labels.get(rule["key"]) in rule["values"]
        if inside != (rule["operator"] == "In"):
            return False
    return True


def policies(docs):
    return [d["spec"] for (kind, _), d in docs.items() if kind == "NetworkPolicy"]


def peers(rule_peers):
    """A NetworkPolicy's `from` or `to` as comparable tuples."""
    for peer in rule_peers:
        for kind, selector in peer.items():
            yield kind, tuple(sorted((selector.get("matchLabels") or selector).items()))


def check_authentik_database(env):
    """Authentik's own database: off leaves no trace, on is a second Cluster that only Authentik,
    its jobs and CloudNativePG reach."""
    off, on = render(env, own(False)), render(env, own(True))
    check(not any(AUTHENTIK_CLUSTER in name for _, name in off)
          and not any(AUTHENTIK_CLUSTER in str(spec) for spec in policies(off)),
          f"{env}: something of {AUTHENTIK_CLUSTER} renders with its switch off")
    config = ("Secret", "beekeepingit-authentik-config")
    check(off[config]["stringData"]["AUTHENTIK_POSTGRESQL__HOST"] == "authentik-postgresql",
          f"{env}: Authentik left its bundled database with the switch off")
    check(on[config]["stringData"]["AUTHENTIK_POSTGRESQL__HOST"] == f"{AUTHENTIK_CLUSTER}-rw",
          f"{env}: Authentik does not use its own database")
    secret = on[("Secret", AUTHENTIK_SECRET)]
    check(secret["type"] == "kubernetes.io/basic-auth"
          and secret["stringData"]["username"] == "authentik",
          f"{env}: CNPG needs a basic-auth Secret with the owner's name")
    # Without this label CloudNativePG does not apply a replaced password (#1093).
    unlabelled = [name for (kind, name), d in on.items() if kind == "Secret"
                  and d["type"] == "kubernetes.io/basic-auth"
                  and d["metadata"]["labels"].get("cnpg.io/reload") != "true"]
    check(not unlabelled, f"{env}: no cnpg.io/reload on {unlabelled}")
    check({key for key in off.keys() ^ on.keys() if key[0] != "NetworkPolicy"} == {
        ("Secret", AUTHENTIK_SECRET), ("Cluster", AUTHENTIK_CLUSTER),
        ("Job", f"{AUTHENTIK_CLUSTER}-grants")}, f"{env}: unexpected objects for the second database")
    check(changed(off, on) == {config}, f"{env}: the switch changes {changed(off, on)}")

    app, spec = on[("Cluster", CLUSTER)]["spec"], on[("Cluster", AUTHENTIK_CLUSTER)]["spec"]
    check(spec["instances"] == 1 and spec["imageName"] == app["imageName"],
          f"{env}: unexpected instances or image")
    check(spec["bootstrap"] == {"initdb": {
        "database": "authentik", "owner": "authentik", "secret": {"name": AUTHENTIK_SECRET}}},
        f"{env}: unexpected {spec['bootstrap']}")
    check(spec["resources"]["requests"]["memory"] == "256Mi"
          and spec["resources"]["limits"]["memory"] == "512Mi", f"{env}: unexpected resources")
    # What the bundled Postgres it replaces allows (authentik's chart, `extendedConfiguration`).
    check(spec["postgresql"]["parameters"] == {"max_connections": "500"},
          f"{env}: unexpected {spec.get('postgresql')}")
    # Helm must not delete the accounts when the value goes off or the chart is rolled back.
    annotations = on[("Cluster", AUTHENTIK_CLUSTER)]["metadata"].get("annotations", {})
    check(annotations.get("helm.sh/resource-policy") == "keep",
          f"{env}: Helm would delete {AUTHENTIK_CLUSTER}")

    server = {"app.kubernetes.io/name": "authentik", "app.kubernetes.io/instance": "authentik",
              "app.kubernetes.io/component": "server"}
    for policy in policies(on):
        if "Egress" in policy["policyTypes"]:
            for labels in (server, dict(server, **{"app.kubernetes.io/component": "worker"})):
                check(not selects(policy["podSelector"], labels),
                      f"{env}: an egress rule confines Authentik itself: {policy}")
    database_pod = {"cnpg.io/cluster": AUTHENTIK_CLUSTER, "app.kubernetes.io/name": "postgresql",
                    "app.kubernetes.io/instance": AUTHENTIK_CLUSTER}
    selecting = [p for p in policies(on) if selects(p["podSelector"], database_pod)]
    check(any(not p.get("ingress") and "Ingress" in p["policyTypes"] for p in selecting),
          f"{env}: the database is not default-denied")
    reaching = {(peer, port["port"]) for p in selecting for rule in p.get("ingress") or []
                for peer in peers(rule["from"]) for port in rule["ports"]}
    cnpg = ("namespaceSelector", (("kubernetes.io/metadata.name", "cnpg-system"),))
    authentik = ("podSelector", (("app.kubernetes.io/instance", "authentik"),
                                 ("app.kubernetes.io/name", "authentik")))
    jobs = ("podSelector", (("app.kubernetes.io/name", AUTHENTIK_CLUSTER),))
    itself = ("podSelector", (("cnpg.io/cluster", AUTHENTIK_CLUSTER),))
    want = {(authentik, 5432), (jobs, 5432), (itself, 5432), (cnpg, 5432), (cnpg, 8000)}
    check(reaching == want, f"{env}: the database is reachable by {reaching}")
    grants = on[("Job", f"{AUTHENTIK_CLUSTER}-grants")]["spec"]["template"]
    check(grants["metadata"]["labels"]["app.kubernetes.io/name"] == AUTHENTIK_CLUSTER,
          f"{env}: the network rules do not know the grants Job")
    leaving = {(peer, port["port"]) for p in policies(on)
               if "Egress" in p["policyTypes"]
               and selects(p["podSelector"], grants["metadata"]["labels"])
               for rule in p.get("egress") or [] if "to" in rule
               for peer in peers(rule["to"]) for port in rule["ports"]}
    check((itself, 5432) in leaving, f"{env}: the jobs cannot leave for the database")


BUNDLED_PVC = "data-authentik-postgresql-0"


def discovery():
    """The API server's answers to helm asking what it serves: every kind the chart renders."""
    kinds = {"v1": {"PersistentVolumeClaim", "Secret"}, "postgresql.cnpg.io/v1": {"Cluster"}}
    for doc in yaml.safe_load_all(helm("dev", []).stdout):
        if doc:
            kinds.setdefault(doc["apiVersion"], set()).add(doc["kind"])

    def plural(kind):
        name = kind.lower()
        return name[:-1] + "ies" if name.endswith("y") else name + ("es" if name.endswith("s") else "s")

    groups = {}
    for api_version in kinds:
        if "/" in api_version:
            group, version = api_version.split("/")
            groups.setdefault(group, []).append({"groupVersion": api_version, "version": version})
    answers = {
        "/version": {"major": "1", "minor": "34", "gitVersion": "v1.34.0"},
        "/api": {"kind": "APIVersions", "versions": ["v1"]},
        "/apis": {"kind": "APIGroupList", "groups": [
            {"name": name, "versions": versions, "preferredVersion": versions[0]}
            for name, versions in groups.items()]},
    }
    for api_version, served in kinds.items():
        answers[("/apis/" if "/" in api_version else "/api/") + api_version] = {
            "kind": "APIResourceList", "groupVersion": api_version, "resources": [
                {"name": plural(kind), "kind": kind, "namespaced": True, "verbs": ["get", "list"]}
                for kind in sorted(served)]}
    return answers


class FakeCluster(http.server.BaseHTTPRequestHandler):
    """Enough of the Kubernetes API for the chart's `lookup`: `server.objects` maps a path to an
    object, and every other object is not found."""

    def do_GET(self):
        body = self.server.objects.get(self.path.split("?")[0])
        status = 200 if body else 404
        body = body or {"kind": "Status", "apiVersion": "v1", "status": "Failure",
                        "reason": "NotFound", "code": 404}
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.end_headers()
        self.wfile.write(json.dumps(body).encode())

    def log_message(self, *args):
        pass


@contextlib.contextmanager
def fake_cluster(objects):
    """Yields the helm arguments that render against a cluster holding `objects`."""
    server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), FakeCluster)
    server.objects = discovery() | objects
    threading.Thread(target=server.serve_forever, daemon=True).start()
    try:
        with tempfile.TemporaryDirectory() as directory:
            kubeconfig = os.path.join(directory, "kubeconfig")
            with open(kubeconfig, "w", encoding="utf-8") as file:
                yaml.safe_dump({"apiVersion": "v1", "kind": "Config", "current-context": "fake",
                                "clusters": [{"name": "fake", "cluster": {
                                    "server": f"http://127.0.0.1:{server.server_port}"}}],
                                "users": [{"name": "fake", "user": {}}],
                                "contexts": [{"name": "fake", "context": {
                                    "cluster": "fake", "user": "fake"}}]}, file)
            yield ["--dry-run=server", "--disable-openapi-validation", "--kubeconfig", kubeconfig]
    finally:
        server.shutdown()
        server.server_close()


def check_guard():
    """Never an empty database over the bundled one: its volume is there and `authentik-db` is not."""
    namespace = "/namespaces/beekeepingit-dev"
    volume = {f"/api/v1{namespace}/persistentvolumeclaims/{BUNDLED_PVC}": {
        "apiVersion": "v1", "kind": "PersistentVolumeClaim", "metadata": {"name": BUNDLED_PVC}}}
    cluster = {f"/apis/postgresql.cnpg.io/v1{namespace}/clusters/{AUTHENTIK_CLUSTER}": {
        "apiVersion": "postgresql.cnpg.io/v1", "kind": "Cluster",
        # Owned by the release, or helm would refuse to take it over.
        "metadata": {"name": AUTHENTIK_CLUSTER, "labels": {"app.kubernetes.io/managed-by": "Helm"},
                     "annotations": {"meta.helm.sh/release-name": "beekeepingit",
                                     "meta.helm.sh/release-namespace": "default"}}}}
    for what, objects, authentik, renders in (
        ("a new environment", {}, True, True),
        ("the bundled database is there", volume, True, False),
        ("the bundled database is there, and stays in use", volume, False, True),
        ("the move is already made", volume | cluster, True, True),
    ):
        with fake_cluster(objects) as args:
            result = helm("dev", own(authentik) + args)
        check((result.returncode == 0) == renders,
              f"{what}: renders={result.returncode == 0}, expected {renders}\n{result.stderr}")
        check(renders or BUNDLED_PVC in result.stderr,
              f"{what}: refused for another reason\n{result.stderr}")


def check_slot_wal_limit(env):
    parameters = render(env)[("Cluster", CLUSTER)]["spec"]["postgresql"]["parameters"]
    got = parameters.get("max_slot_wal_keep_size")
    check(got == SLOT_WAL_LIMIT[env],
          f"{env}: max_slot_wal_keep_size is {got}, expected {SLOT_WAL_LIMIT[env]}")


def check_values():
    off = render("dev", ["--set-string", "global.backups.folder=2",
                         "--set-string", "global.backups.restore.from=1",
                         "--set-string", "global.backups.restore.targetTime=2026-01-02T03:04:05Z"])
    check("plugins" not in off[("Cluster", CLUSTER)]["spec"]
          and ("ObjectStore", f"{CLUSTER}-backups") in off,
          "a restore with backups off must read the store and archive nothing")

    restore_2 = ["--set-string", "global.backups.folder=2", "--set-string"]
    trusted = render("dev", ON + ["--set", "postgres.backup.endpointCA.name=store-ca",
                                  "--set", "postgres.backup.endpointCA.key=ca.crt"])
    for name in (CLUSTER, AUTHENTIK_CLUSTER):
        check(trusted[("ObjectStore", f"{name}-backups")]["spec"]["configuration"]["endpointCA"]
              == {"name": "store-ca", "key": "ca.crt"}, f"{name}: endpointCA is not set")

    refused = {
        "restore from the folder it archives to": ["--set-string", "global.backups.restore.from=1"],
        "a folder that is a number": ["--set", "global.backups.folder=2"],
        "a folder that is not a name": ["--set-string", "global.backups.folder=../1"],
        # The setup script tries the keys under this name.
        "the folder 'probe'": ["--set-string", "global.backups.folder=probe"],
        "enabled that is not a boolean": ["--set-string", "global.backups.enabled=false"],
        # The newest point is the first gap in the archive, which can be long past.
        "a restore without a target time": restore_2 + ["global.backups.restore.from=1"],
        "a restore without from": restore_2 + ["global.backups.restore.targetTime=2026-01-02T03:04:05Z"],
        "a target time without a zone": restore_2 + [
            "global.backups.restore.from=1",
            "--set-string", "global.backups.restore.targetTime=2026-01-02 03:04:05"],
        "a storage size that is not whole Gi": ["--set-string", "postgres.storageSize=1500Mi"],
        "a misspelt key": ["--set", "global.backups.enable=true"],
        "a switch for Authentik's database that is not a boolean": [
            "--set-string", "global.authentikCnpgCluster=false"],
    }
    for what, args in refused.items():
        check(helm("dev", args).returncode != 0, f"the chart renders {what}")


def main():
    for env in ("dev", "staging", "prod"):
        for authentik in (False, True):
            check_environment(env, authentik)
        check_authentik_database(env)
        check_slot_wal_limit(env)
        print(f"{env}: backups off, on and restore render as expected")
    # The chart has it off. dev.yaml turns it on, so that CI runs with it; the other overlays follow
    # their environment's gitops values.
    result = subprocess.run(HELM + ["template", "beekeepingit", CHART], capture_output=True,
                            text=True, check=True)
    check(f"name: {AUTHENTIK_CLUSTER}\n" not in result.stdout,
          "global.authentikCnpgCluster is on by default")
    check(("Cluster", AUTHENTIK_CLUSTER) in render("dev"), "dev.yaml must have CI run with it")
    check_guard()
    print("an empty database over the bundled one is refused")
    check_values()
    print("bad values are refused")


if __name__ == "__main__":
    main()
