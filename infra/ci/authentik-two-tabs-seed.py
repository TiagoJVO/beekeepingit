# Fed to `ak shell` by authentik-two-tabs-test.sh: a public client like the PWA's
# and two unused sign-ins (authorization codes) for one user.
import base64
import hashlib
from datetime import timedelta

from django.utils import timezone

from authentik.core.models import Application, User
from authentik.flows.models import Flow
from authentik.providers.oauth2.models import (
    AuthorizationCode,
    OAuth2Provider,
    RedirectURI,
    RedirectURIMatchingMode,
    ScopeMapping,
)

flow = Flow.objects.create(
    name="two-tabs", slug="two-tabs", title="two-tabs", designation="authorization"
)
provider = OAuth2Provider.objects.create(
    name="two-tabs",
    client_id="beekeepingit-pwa",
    client_type="public",
    authorization_flow=flow,
    invalidation_flow=flow,
    grant_types=["authorization_code", "refresh_token"],
    # Under the app's 30 s margin, so every accessToken() renews.
    access_token_validity="seconds=20",
)
provider.redirect_uris = [RedirectURI(RedirectURIMatchingMode.STRICT, "https://app.example/")]
provider.save()
for scope in ("openid", "offline_access"):
    mapping = ScopeMapping.objects.create(
        name=f"two-tabs-{scope}", scope_name=scope, expression="return {}"
    )
    provider.property_mappings.add(mapping)
Application.objects.create(name="two-tabs", slug="two-tabs", provider=provider)

user = User.objects.create(username="two-tabs", name="two-tabs")
digest = hashlib.sha256(b"two-tabs-verifier-two-tabs-verifier-two-tabs").digest()
for code in ("two-tabs-code-1", "two-tabs-code-2"):
    AuthorizationCode.objects.create(
        provider=provider,
        user=user,
        code=code,
        expires=timezone.now() + timedelta(minutes=30),
        auth_time=timezone.now(),
        _scope="openid offline_access",
        code_challenge=base64.urlsafe_b64encode(digest).decode().rstrip("="),
        code_challenge_method="S256",
    )
print("seeded")
