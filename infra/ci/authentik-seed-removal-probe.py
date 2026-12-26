# Seed-account removal probe (#899, NFR-SEC-1, NFR-TST-1), run inside the authentik worker:
# `env SEED_PROBE_BEFORE=<json> ak shell -c "$(cat authentik-seed-removal-probe.py)"`.
#
# Proves live what a render cannot: turning `global.seedDevData` off over a RUNNING environment
# deletes the seed users together with their sessions and tokens. helm-e2e.yml runs it twice:
#   1. without SEED_PROBE_BEFORE, after the e2e suite signed in with the seed users: prints
#      `SEED_PROBE_BEFORE=<json>` describing what exists, and fails if there is nothing to lose;
#   2. with that value, after the blueprint without seeding was applied to the ConfigMap: waits
#      for authentik to pick the file up by itself, then checks nothing is left and that the
#      same blueprint still applies when the users do not exist.
#
# Everything lives in one function for the reason given in authentik-federation-probe.py.
import sys


def _run():
    import json
    import os
    import time
    from hashlib import sha512

    from authentik.blueprints.models import BlueprintInstance, BlueprintInstanceStatus
    from authentik.blueprints.v1.importer import Importer
    from authentik.core.models import AuthenticatedSession, Group, Session, User
    from authentik.providers.oauth2.models import AccessToken, RefreshToken

    seeds = [
        "test.beekeeper@beekeepingit.local",
        "unverified.beekeeper@beekeepingit.local",
        "non.operator@beekeepingit.local",
    ]

    def tokens(pks):
        return sum(
            model.objects.including_expired().filter(user_id__in=pks).count()
            for model in (AccessToken, RefreshToken)
        )

    before = os.environ.get("SEED_PROBE_BEFORE")
    if not before:
        pks = list(User.objects.filter(username__in=seeds).values_list("pk", flat=True))
        sessions = list(
            AuthenticatedSession.objects.filter(user_id__in=pks).values_list("pk", flat=True)
        )
        print("seed users {}, sessions {}, tokens {}".format(len(pks), len(sessions), tokens(pks)))
        if len(pks) != len(seeds) or not sessions or not tokens(pks):
            print("FAIL: expected every seed user, with at least one session and token")
            return 1
        print("SEED_PROBE_BEFORE=" + json.dumps({"pks": pks, "sessions": sessions}))
        return 0

    before = json.loads(before)
    deadline = time.monotonic() + 420
    while User.objects.filter(username__in=seeds).exists() and time.monotonic() < deadline:
        time.sleep(5)

    failed = []

    def check(label, ok):
        print("{} {}".format("ok  " if ok else "FAIL", label))
        if not ok:
            failed.append(label)

    check("seed users are gone", not User.objects.filter(pk__in=before["pks"]).exists())
    check("their sessions are gone", not Session.objects.filter(pk__in=before["sessions"]).exists())
    check("their access and refresh tokens are gone", tokens(before["pks"]) == 0)
    check("platform-operator still exists", Group.objects.filter(name="platform-operator").exists())

    instance = BlueprintInstance.objects.get(path__endswith="/beekeepingit.yaml")
    content = instance.retrieve()
    digest = sha512(content.encode()).hexdigest()

    # The row still says SUCCESSFUL from the previous file, so compare the hash as well. It is
    # updated just after the import commits, which is when the users disappear.
    def applied():
        instance.refresh_from_db()
        return (
            instance.status == BlueprintInstanceStatus.SUCCESSFUL
            and instance.last_applied_hash == digest
        )

    while not applied() and time.monotonic() < deadline:
        time.sleep(5)
    check("authentik applied this file", applied())
    check("the mounted blueprint is the one without seeds", "state: absent" in content)
    valid, logs = Importer.from_string(content).validate()
    check("it still validates with no seed users left", valid)
    if not valid:
        print(logs)
    check("it still applies with no seed users left", Importer.from_string(content).apply())
    return 1 if failed else 0


sys.exit(_run())
