# Seed-account removal and platform-operator probe (#899, NFR-SEC-1, NFR-TST-1), run inside the authentik worker:
# `env SEED_PROBE_BEFORE=<json> ak shell -c "$(cat authentik-accounts-probe.py)"`.
#
# Proves live what a render cannot: turning `global.seedDevData` off over a RUNNING environment
# deletes the seed users together with their sessions and tokens. helm-e2e.yml runs it twice:
#   1. without SEED_PROBE_BEFORE, after the e2e suite signed in with the seed users: prints
#      `SEED_PROBE_BEFORE=<json>` describing what exists, and fails if there is nothing to lose;
#   2. with that value, after the blueprint without seeding was applied to the ConfigMap: waits
#      for authentik to pick the file up by itself, then checks nothing is left and that the
#      same blueprint still applies when the users do not exist.
# It also changes the platform operator's password in 1 and checks in 2 that applying a file with
# another hash kept it, that a missing operator is created on a running environment, and that an
# account somebody registered under that username does not become an operator.
#
# Everything lives in one function for the reason given in authentik-federation-probe.py.
import sys


def _run():
    import json
    import os
    import time
    from authentik.blueprints.models import BlueprintInstance, BlueprintInstanceStatus
    from authentik.blueprints.v1.hash import blueprint_hash
    from authentik.blueprints.v1.importer import Importer
    from authentik.core.models import AuthenticatedSession, Group, Session, User
    from authentik.policies.expression.models import ExpressionPolicy
    from authentik.policies.types import PolicyRequest
    from authentik.providers.oauth2.models import AccessToken, RefreshToken
    from authentik.stages.password.models import PasswordDevice
    from rest_framework.test import APIClient

    seeds = [
        "test.beekeeper@beekeepingit.local",
        "unverified.beekeeper@beekeepingit.local",
        "non.operator@beekeepingit.local",
        "test.operator@beekeepingit.local",
    ]

    operator = User.objects.filter(username="platform-operator")
    group = Group.objects.get(name="platform-operator")
    changed = "changed-by-the-operator-" + str(group.pk)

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
        # The admin app is in nobody's list of applications (#940).
        client = APIClient()
        client.force_authenticate(User.objects.get(username=seeds[0]))
        listed = client.get("/api/v3/core/applications/@accessible/?page_size=100").json()
        slugs = sorted(app["slug"] for app in listed["results"])
        if "beekeepingit" not in slugs or "beekeepingit-admin" in slugs:
            print("FAIL: a normal user's applications are {}".format(slugs))
            return 1
        print("ok   the admin app is not in a normal user's applications")

        user = operator.get()
        PasswordDevice.set_password(user, changed)
        print("SEED_PROBE_BEFORE=" + json.dumps({"pks": pks, "sessions": sessions, "upn": user.attributes["upn"]}))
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
    check("the platform-operator group still exists", Group.objects.filter(pk=group.pk).exists())

    instance = BlueprintInstance.objects.get(path__endswith="/beekeepingit.yaml")
    content = instance.retrieve()
    digest = blueprint_hash(content)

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

    check("there is one platform operator", operator.count() == 1)
    user = operator.get()
    check("the operator's changed password is kept", user.check_password(changed))
    check("the operator's subject is kept", user.attributes["upn"] == before["upn"])

    reserved = ExpressionPolicy.objects.get(name="beekeepingit-enrollment-reserved-username")

    def may_register(username):
        request = PolicyRequest(user)
        request.context["prompt_data"] = {"username": username}
        return reserved.passes(request).passing

    check("nobody can register as Platform-Operator", not may_register("Platform-Operator"))
    check("other usernames can register", may_register("some.beekeeper"))
    for name in ("beekeepingit-enrollment-prompt", "beekeepingit-enrollment-prompt-pt"):
        check(f"{name} runs that check", reserved.promptstage_set.filter(name=name).exists())

    user.delete()
    check("it applies without an operator", Importer.from_string(content).apply())
    user = operator.first()
    check("a missing operator is created", user is not None and group in user.groups.all())
    check("with a usable password", user is not None and user.has_usable_password())

    operator.delete()
    User.objects.create(username="platform-operator", name="somebody else")
    check("it applies over a taken username", Importer.from_string(content).apply())
    check("a taken username is not promoted", group not in operator.get().groups.all())
    return 1 if failed else 0


sys.exit(_run())
