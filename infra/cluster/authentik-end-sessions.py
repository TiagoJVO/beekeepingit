# Ends every login session and token of one person, or of everybody (#980, NFR-SEC-1).
# Piped to `ak shell` with END_SESSIONS_FOR set to a username, a user id or `everybody`:
# infra/README.md, "End every session".
import os
import sys

from django.db.models import Q

from authentik.core.models import Session, Token, User
from authentik.providers.oauth2.models import (
    AccessToken,
    AuthorizationCode,
    DeviceToken,
    RefreshToken,
)

who = os.environ.get("END_SESSIONS_FOR", "")
if who == "everybody":
    users = User.objects.filter(type__in=["internal", "external"])
else:
    match = Q(username=who) | (Q(pk=int(who)) if who.isdecimal() else Q())
    users = User.objects.filter(match) if who else User.objects.none()
    if users.count() != 1:
        sys.exit(f"END_SESSIONS_FOR must name exactly one account; {users.count()} match {who!r}")

# In this order: a login session can still issue a code, and a code a token.
rows = {
    "login sessions": Session.objects.filter(authenticatedsession__user__in=users),
    "authorization codes": AuthorizationCode.objects.filter(user__in=users),
    "access tokens": AccessToken.objects.filter(user__in=users),
    "refresh tokens": RefreshToken.objects.filter(user__in=users),
    "device tokens": DeviceToken.objects.filter(user__in=users),
    # App passwords, API tokens, recovery and email links. Authentik's own tokens stay.
    "other tokens": Token.objects.filter(user__in=users, managed__isnull=True).exclude(
        identifier="authentik-bootstrap-token"
    ),
}
deleted = dict.fromkeys(rows, 0)
for _ in range(5):
    for name, found in rows.items():
        count = found.all().count()
        if count:
            found.all().delete()
            deleted[name] += count
    left = sum(found.all().count() for found in rows.values())
    if not left:
        break

print(f"accounts: {users.count()}")
for name, count in deleted.items():
    print(f"deleted {name}: {count}")
if left:
    sys.exit(f"{left} rows are still there; run it again")
