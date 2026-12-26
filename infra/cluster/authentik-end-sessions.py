# Ends every login session and token of one person, or of everybody (#980, NFR-SEC-1).
# Piped to `ak shell` with END_SESSIONS_FOR set to a username or user id, or with
# END_SESSIONS_EVERYBODY=yes: infra/README.md, "End every session".
import os
import sys
import time

from django.db.models import Q

from authentik.core.models import Session, Token, User
from authentik.providers.oauth2.models import (
    AccessToken,
    AuthorizationCode,
    DeviceToken,
    RefreshToken,
)

who = os.environ.get("END_SESSIONS_FOR", "")
everybody = os.environ.get("END_SESSIONS_EVERYBODY", "")
if everybody:
    if everybody != "yes" or who:
        sys.exit("for everybody, set END_SESSIONS_EVERYBODY=yes and no END_SESSIONS_FOR")
    users = User.objects.filter(type__in=["internal", "external"])
else:
    match = Q(username=who) | (Q(pk=int(who)) if who.isdecimal() else Q())
    users = User.objects.filter(match) if who else User.objects.none()
    if users.count() != 1:
        sys.exit(f"END_SESSIONS_FOR must name exactly one account; {users.count()} match {who!r}")
    user = users.get()
    print(f"matched id={user.pk} username={user.username!r} email={user.email!r}")
    # Anybody may register somebody else's email address as their username.
    others = User.objects.filter(Q(username__iexact=who) | Q(email__iexact=who)).exclude(pk=user.pk)
    if others:
        ids = ", ".join(str(other.pk) for other in others)
        sys.exit(f"stopped: other accounts (id {ids}) also have {who!r} as username or email")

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
left = 0
for attempt in range(6):
    if attempt:
        # A refresh in flight can still save a token: a later pass must find nothing.
        time.sleep(5)
    left = 0
    for name, found in rows.items():
        count = found.all().count()
        if count:
            found.all().delete()
            deleted[name] += count
            left += count
    if attempt and not left:
        break

print(f"accounts: {users.count()}")
for name, count in deleted.items():
    print(f"deleted {name}: {count}")
if left:
    sys.exit(f"new rows kept appearing ({left} in the last pass); run it again")
