import 'dart:async';
import 'dart:convert';

import 'package:beekeepingit_client/core/auth/auth_controller.dart';
import 'package:beekeepingit_client/core/auth/auth_platform.dart';
import 'package:beekeepingit_client/core/storage/local_prefs.dart';
import 'package:beekeepingit_client/core/sync/local_store.dart';
import 'package:fake_async/fake_async.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:openid_client/openid_client.dart';

/// A fake OIDC provider built entirely from an in-memory discovery document —
/// no `.well-known` network fetch. The [AuthController] flow (login redirect,
/// PKCE code→token exchange, refresh, front-channel logout) runs against these
/// endpoints, and `oidcIssuerProvider` is overridden to hand it back so the
/// tests exercise the real openid_client-driven code paths offline. Every
/// endpoint the controller reads (authorize / token / end-session) lives here,
/// mirroring how it comes from discovery in production.
const _authorizeUrl = 'https://idp.example/authorize';
const _tokenUrl = 'https://idp.example/token';
const _endSessionUrl = 'https://idp.example/end-session';

/// The production 5s deadline is wall clock, which a starved test isolate can
/// miss (#714). Tests about a deadline inject their own and run on fake time.
const _noDeadline = Duration(hours: 1);

Issuer fakeIssuer({String? revocationEndpoint}) => Issuer(
  OpenIdProviderMetadata.fromJson({
    'revocation_endpoint': ?revocationEndpoint,
    'issuer': 'https://idp.example/',
    'authorization_endpoint': _authorizeUrl,
    'token_endpoint': _tokenUrl,
    'end_session_endpoint': _endSessionUrl,
    // Flow only forwards scopes advertised as supported (openid_client filters
    // against this), so the authorize URL carries them only if listed here.
    // `offline_access` is advertised so the controller's request for it (#236)
    // survives that filter — mirrors the Authentik provider blueprint, which
    // maps offline_access + the refresh_token grant.
    'scopes_supported': ['openid', 'profile', 'email', 'offline_access'],
    'response_types_supported': ['code'],
    'subject_types_supported': ['public'],
    'id_token_signing_alg_values_supported': ['RS256'],
  }),
);

/// An in-memory [AuthPlatform] fake — no browser, no `package:web`, so these
/// tests run on the VM like the rest of `client/test/`. Models
/// sessionStorage and localStorage as two genuinely separate maps (#390) so
/// tests can exercise the sessionStorage→localStorage migration and prove a
/// simulated "browser restart" (which wipes sessionStorage but not
/// localStorage) still restores a session.
class FakeAuthPlatform implements AuthPlatform {
  FakeAuthPlatform({Uri? initialUri})
    : currentUri = initialUri ?? Uri.parse('https://app.example/apiaries') {
    _tabs = [this];
    _local = {};
  }

  /// Another tab of the same browser: its own sessionStorage, the same
  /// localStorage and lock.
  FakeAuthPlatform.tabOf(FakeAuthPlatform other)
    : currentUri = Uri.parse('https://app.example/home') {
    _tabs = other._tabs..add(this);
    _local = other._local;
    locks = other.locks;
  }

  late final List<FakeAuthPlatform> _tabs;
  final _storageEvents = StreamController<void>.broadcast();

  /// As in a browser, a tab hears of the other tabs' writes, not its own.
  void _tellOtherTabs() {
    for (final tab in _tabs) {
      if (tab != this) tab._storageEvents.add(null);
    }
  }

  @override
  Stream<void> get storageChanges => _storageEvents.stream;

  final restoredPages = StreamController<void>.broadcast();

  @override
  Stream<void> get pageRestored => restoredPages.stream;

  @override
  String get redirectUri => 'https://app.example/';

  @override
  Uri currentUri;

  String? assignedLocation;

  /// Every navigation asked for, in order.
  final assignedLocations = <String>[];
  Uri? replacedUri;
  final Map<String, String> _session = {};
  late final Map<String, String> _local;

  @override
  void assignLocation(String url) {
    assignedLocations.add(url);
    assignedLocation = url;
  }

  @override
  void replaceLocation(Uri uri) => replacedUri = uri;

  @override
  String? readSession(String key) => _session[key];

  @override
  void writeSession(String key, String value) => _session[key] = value;

  @override
  void removeSession(String key) => _session.remove(key);

  @override
  String? readLocal(String key) => _local[key];

  @override
  void writeLocal(String key, String value) {
    _local[key] = value;
    _tellOtherTabs();
  }

  @override
  void removeLocal(String key) {
    _local.remove(key);
    _tellOtherTabs();
  }

  /// The Web Locks API; null stands for a browser without it.
  FakeLocks? locks = FakeLocks();

  @override
  Future<T> withLock<T>(
    String name,
    Duration wait,
    Future<T> Function() body,
  ) => locks?.run(wait, body) ?? body();

  bool get hasAnySession => _session.isNotEmpty;
  bool get hasAnyLocal => _local.isNotEmpty;

  /// Simulates a full browser restart: sessionStorage is per-tab and wiped
  /// (#390's reported bug), but localStorage — and thus anything already
  /// migrated/persisted there — survives.
  void simulateBrowserRestart({Uri? newUri}) {
    _session.clear();
    if (newUri != null) currentUri = newUri;
  }
}

/// One origin's lock, shared by every tab over the same platform. A waiter that
/// gives up leaves the queue, as an aborted `navigator.locks.request` does.
class FakeLocks {
  bool _held = false;
  final _queue = <Completer<void>>[];

  Future<T> run<T>(Duration wait, Future<T> Function() body) async {
    if (_held) {
      final turn = Completer<void>();
      _queue.add(turn);
      try {
        await turn.future.timeout(wait);
      } on TimeoutException {
        _queue.remove(turn);
        rethrow;
      }
    }
    _held = true;
    try {
      return await body();
    } finally {
      if (_queue.isEmpty) {
        _held = false;
      } else {
        _queue.removeAt(0).complete();
      }
    }
  }
}

/// An in-memory [LocalPrefs] fake for the onboarding-cache-clearing
/// assertions (#390) — mirrors [FakeAuthPlatform]'s role for session storage.
class FakeLocalPrefs implements LocalPrefs {
  final Map<String, String> _store = {};

  @override
  String? read(String key) => _store[key];

  @override
  void write(String key, String value) => _store[key] = value;

  @override
  void remove(String key) => _store.remove(key);

  bool get isEmpty => _store.isEmpty;
}

/// A [FakeLocalStoreEngine] whose wipe NEVER COMPLETES — not one that throws.
/// The difference is the whole point of the #237 regression below: `logout()`
/// already caught a failing wipe, but an `await` that never returns is not a
/// failure it could catch, and it parked sign-out before any network call.
class HangingLocalStoreEngine extends FakeLocalStoreEngine {
  @override
  Future<void> clear() {
    clearCalls++;
    return Completer<void>().future; // never completes
  }
}

/// A fake [LocalStoreEngine] so `logout()`'s local-data wipe (#125) can be
/// asserted without standing up a real PowerSync database — mirrors
/// [FakeAuthPlatform]'s role for the session-storage side of `logout()`.
class FakeLocalStoreEngine implements LocalStoreEngine {
  int clearCalls = 0;

  @override
  Future<void> clear() async => clearCalls++;

  @override
  Future<void> execute(String sql, [List<Object?> args = const []]) async {}

  @override
  Future<Map<String, Object?>?> getOptional(
    String sql, [
    List<Object?> args = const [],
  ]) async => null;

  @override
  Future<List<Map<String, Object?>>> getAll(
    String sql, [
    List<Object?> args = const [],
  ]) async => const [];

  @override
  Stream<List<Map<String, Object?>>> watch(
    String sql, [
    List<Object?> args = const [],
  ]) => const Stream.empty();
}

/// Builds a container with the fake issuer wired in and (optionally) a session
/// already populated by driving the real code-exchange path in `build()`
/// (rather than poking notifier internals), so `accessToken()`/`logout()` tests
/// start from a realistic logged-in state. The seed session's token values and
/// expiry come entirely from what [client] returns for the code-exchange POST.
///
/// [localStore], when given, is injected as `AuthController`'s
/// `clearLocalStore` seam so `logout()`'s wipe (#125) can be asserted against
/// a [FakeLocalStoreEngine] instead of the real `localStoreProvider` (which
/// would need a real PowerSync database). [localPrefs], when given, is
/// injected so the onboarding-cache-clearing assertions (#390) can be made
/// against a [FakeLocalPrefs] instead of the real (VM-stubbed, always-empty)
/// `createLocalPrefs()`.
Future<(ProviderContainer, FakeAuthPlatform, AuthController)>
buildLoggedInContainer({
  required http.Client client,
  LocalStoreEngine? localStore,
  LocalPrefs? localPrefs,
  Duration? authNetworkTimeout,
}) async {
  final platform = FakeAuthPlatform(
    initialUri: Uri.parse(
      'https://app.example/?code=seed-code&state=seed-state',
    ),
  );
  platform.writeSession('bk.oauth_state', 'seed-state');
  platform.writeSession('bk.pkce_verifier', 'seed-verifier');

  final container = _container(
    platform,
    client,
    localStore: localStore,
    localPrefs: localPrefs,
    authNetworkTimeout: authNetworkTimeout,
  );
  final session = await container.read(authControllerProvider.future);
  expect(
    session,
    isNotNull,
    reason: 'seed login via code-exchange must succeed',
  );

  final notifier = container.read(authControllerProvider.notifier);
  return (container, platform, notifier);
}

ProviderContainer _container(
  FakeAuthPlatform platform,
  http.Client client, {
  LocalStoreEngine? localStore,
  LocalPrefs? localPrefs,
  Duration? authNetworkTimeout,
  String? registrationUrl,
  String? revocationEndpoint,
  Future<Issuer> Function()? discover,
}) {
  final container = ProviderContainer(
    // A failed discovery must fail at once, as in the app.
    retry: (_, _) => null,
    overrides: [
      // Fake discovery — no `.well-known` network call.
      oidcIssuerProvider.overrideWith(
        (ref) =>
            discover?.call() ??
            Future.value(fakeIssuer(revocationEndpoint: revocationEndpoint)),
      ),
      // The provider's account-creation entry point (#647) is deployment
      // config, so tests pin it explicitly instead of inheriting the
      // local-dev AppConfig default.
      if (registrationUrl != null)
        registrationUrlProvider.overrideWithValue(registrationUrl),
      authControllerProvider.overrideWith(
        () => AuthController(
          platform: platform,
          httpClient: client,
          clearLocalStore: localStore == null ? null : () async => localStore,
          localPrefs: localPrefs,
          authNetworkTimeout: authNetworkTimeout ?? _noDeadline,
        ),
      ),
    ],
  );
  addTearDown(container.dispose);
  return container;
}

http.Response _tokenResponse(
  http.BaseRequest request, {
  String access = 'access-1',
  String? refresh = 'refresh-1',
  String? idToken = 'id-token-1',
  int expiresIn = 300,
}) {
  return http.Response(
    jsonEncode({
      'access_token': access,
      'refresh_token': ?refresh,
      'id_token': ?idToken,
      'expires_in': expiresIn,
      'token_type': 'Bearer',
    }),
    200,
    // openid_client only JSON-decodes the token response when the content type
    // says so; without this it treats the body as an opaque string.
    headers: {'content-type': 'application/json'},
    // openid_client logs `response.request!.method` on every call; MockClient
    // only populates `Response.request` if we attach it, so pass `request`
    // through or that null-check crashes the exchange (see http MockClient).
    request: request,
  );
}

void main() {
  group('AuthSession value equality (MEDIUM-2)', () {
    // Built via a runtime function (not a `const` literal) so two "equal"
    // instances are genuinely distinct objects, not the same
    // const-canonicalized instance — otherwise this would pass even
    // without a custom `operator==`.
    AuthSession session({String access = 'a', DateTime? expiresAt}) =>
        AuthSession(
          accessToken: access,
          refreshToken: 'r',
          idToken: 'i',
          expiresAt: expiresAt ?? DateTime.utc(2026, 1, 1),
        );

    test('two distinct instances with the same fields are ==', () {
      final a = session();
      final b = session();

      expect(identical(a, b), isFalse, reason: 'test setup sanity check');
      expect(a, equals(b));
      expect(a.hashCode, equals(b.hashCode));
    });

    test('instances differing in any field are not ==', () {
      final base = session();

      expect(base, isNot(equals(session(access: 'other'))));
      expect(base, isNot(equals(session(expiresAt: DateTime.utc(2026, 2, 1)))));
    });
  });

  group('login()', () {
    test('redirects to the discovered authorize URL with PKCE challenge/state/redirect_uri', () async {
      final platform = FakeAuthPlatform();
      final client = MockClient((req) async => http.Response('not found', 404));
      final container = _container(platform, client);
      await container.read(authControllerProvider.future);

      await container.read(authControllerProvider.notifier).login();

      expect(platform.assignedLocation, isNotNull);
      final uri = Uri.parse(platform.assignedLocation!);
      // Endpoint comes from discovery, not a hard-coded AppConfig getter.
      expect('${uri.scheme}://${uri.host}${uri.path}', _authorizeUrl);
      expect(uri.queryParameters['response_type'], 'code');
      expect(uri.queryParameters['client_id'], 'beekeepingit-pwa');
      expect(uri.queryParameters['redirect_uri'], platform.redirectUri);
      expect(uri.queryParameters['code_challenge_method'], 'S256');
      expect(uri.queryParameters['code_challenge'], isNotEmpty);
      expect(uri.queryParameters['state'], isNotEmpty);
      final requestedScopes = (uri.queryParameters['scope'] ?? '').split(' ');
      expect(requestedScopes, contains('openid'));
      // #236: `offline_access` MUST be requested so the provider issues a
      // refresh token — build() restores a session on reload only from a
      // persisted refresh token, so omitting this logs the user out on a full
      // page reload (auth.md §7). Guards against a silent regression.
      expect(
        requestedScopes,
        contains('offline_access'),
        reason:
            'offline_access must be requested so a refresh token is issued '
            'for session restore on reload (#236, auth.md §7)',
      );

      // The verifier/state are persisted so the callback can validate them.
      expect(platform.readSession('bk.pkce_verifier'), isNotEmpty);
      expect(
        platform.readSession('bk.oauth_state'),
        uri.queryParameters['state'],
      );

      // No federation hint on the plain "Sign in" action (#363) — the
      // provider must show its own login form, not bounce to an upstream.
      expect(
        uri.queryParameters.containsKey('beekeepingit_idp'),
        isFalse,
        reason: 'login() without an idpHint must not send the federation hint',
      );
    });

    // #363 (FR-ONB-1, D-7). "Continue with Google" is the SAME authorize
    // request plus one extension parameter — that is what keeps the client
    // provider-agnostic (oidc-integration.md §1/§7): no vendor URL, no second
    // client id, no second issuer. Everything the services validate is
    // therefore unchanged, which is the whole point of D-7's boundary.
    test('login(idpHint:) adds beekeepingit_idp to the standard authorize URL '
        'and changes nothing else', () async {
      final platform = FakeAuthPlatform();
      final client = MockClient((req) async => http.Response('not found', 404));
      final container = _container(platform, client);
      await container.read(authControllerProvider.future);

      await container
          .read(authControllerProvider.notifier)
          .login(idpHint: kIdpHintGoogle);

      expect(platform.assignedLocation, isNotNull);
      final uri = Uri.parse(platform.assignedLocation!);
      expect(uri.queryParameters[kIdpHintParam], 'google');

      // Same endpoint, same flow, same client, same scopes — the hint rides
      // along, it does not replace anything.
      expect('${uri.scheme}://${uri.host}${uri.path}', _authorizeUrl);
      expect(uri.queryParameters['response_type'], 'code');
      expect(uri.queryParameters['client_id'], 'beekeepingit-pwa');
      expect(uri.queryParameters['redirect_uri'], platform.redirectUri);
      expect(uri.queryParameters['code_challenge_method'], 'S256');
      expect(uri.queryParameters['code_challenge'], isNotEmpty);
      expect(uri.queryParameters['state'], isNotEmpty);
      final requestedScopes = (uri.queryParameters['scope'] ?? '').split(' ');
      expect(requestedScopes, contains('openid'));
      expect(requestedScopes, contains('offline_access'));

      // PKCE/CSRF state is persisted exactly as on the password path, so
      // the callback completes through the same _exchangeCallback code.
      expect(platform.readSession('bk.pkce_verifier'), isNotEmpty);
      expect(
        platform.readSession('bk.oauth_state'),
        uri.queryParameters['state'],
      );
    });

    test('the hint parameter name is the frozen contract value', () {
      // Pinned deliberately: the Authentik policy that acts on this parameter
      // (blueprint `beekeepingit-idp-hint-redirect`) hardcodes the same
      // string, and it is published in oidc-integration.md §7. Renaming it on
      // one side only would silently stop federated sign-in from redirecting,
      // degrading it to a plain login with no failure anywhere.
      expect(kIdpHintParam, 'beekeepingit_idp');
      expect(kIdpHintGoogle, 'google');
    });
  });

  // #647 (FR-ONB-1, FR-UX-1, D-7). "Create account" is a DISTINCT entry point
  // on the login screen, but not a second, weaker request builder: it starts
  // the very same Authorization Code + PKCE authorize request as "Sign in"
  // and only wraps it in the provider's account-creation entry point, which
  // carries the pending authorize request in its return parameter and hands
  // the browser back to it once the account exists (auth.md 8.11's e2e-proven
  // `?next` chain — the app now puts the user on that chain directly instead
  // of telling them to hunt for the IdP's "Sign up." link).
  group('register() (#647)', () {
    const registrationUrl =
        'https://idp.example/if/flow/beekeepingit-enrollment/';

    test('sends the browser to the configured account-creation entry point '
        'carrying the SAME authorize request as login()', () async {
      final platform = FakeAuthPlatform();
      final client = MockClient((req) async => http.Response('not found', 404));
      final container = _container(
        platform,
        client,
        registrationUrl: registrationUrl,
      );
      await container.read(authControllerProvider.future);

      await container.read(authControllerProvider.notifier).register();

      expect(platform.assignedLocation, isNotNull);
      final entry = Uri.parse(platform.assignedLocation!);
      expect('${entry.scheme}://${entry.host}${entry.path}', registrationUrl);

      // The pending authorize request rides in the return parameter, and it is
      // RELATIVE — the provider's own executor stores `next` that way
      // (auth.md 8.13: `next=<the authorize path, relative>`), and a relative
      // target cannot be re-pointed at another origin.
      final next = entry.queryParameters[kRegistrationReturnParam];
      expect(next, isNotNull);
      expect(next, startsWith('/'));

      final authorize = Uri.parse('https://idp.example/').resolve(next!);
      expect(
        '${authorize.scheme}://${authorize.host}${authorize.path}',
        _authorizeUrl,
      );
      expect(authorize.queryParameters['response_type'], 'code');
      expect(authorize.queryParameters['client_id'], 'beekeepingit-pwa');
      expect(authorize.queryParameters['redirect_uri'], platform.redirectUri);
      expect(authorize.queryParameters['code_challenge_method'], 'S256');
      expect(authorize.queryParameters['code_challenge'], isNotEmpty);
      expect(authorize.queryParameters['state'], isNotEmpty);
      final requestedScopes = (authorize.queryParameters['scope'] ?? '').split(
        ' ',
      );
      expect(requestedScopes, contains('openid'));
      expect(requestedScopes, contains('offline_access'));
      // Creating an account is not a federated sign-in: no upstream hint.
      expect(authorize.queryParameters.containsKey(kIdpHintParam), isFalse);

      // PKCE/CSRF state is persisted exactly as on the sign-in path, so the
      // callback completes through the same _exchangeCallback code.
      expect(platform.readSession('bk.pkce_verifier'), isNotEmpty);
      expect(
        platform.readSession('bk.oauth_state'),
        authorize.queryParameters['state'],
      );
    });

    test('a discovery failure surfaces through loginErrorProvider instead of '
        'throwing (same offline affordance as login())', () async {
      final platform = FakeAuthPlatform();
      final client = MockClient((req) async => http.Response('not found', 404));
      final container = ProviderContainer(
        overrides: [
          oidcIssuerProvider.overrideWith(
            (ref) => Future<Issuer>.error(Exception('offline')),
          ),
          registrationUrlProvider.overrideWithValue(registrationUrl),
          authControllerProvider.overrideWith(
            () => AuthController(
              platform: platform,
              httpClient: client,
              authNetworkTimeout: _noDeadline,
            ),
          ),
        ],
      );
      addTearDown(container.dispose);
      await container.read(authControllerProvider.future);

      await container.read(authControllerProvider.notifier).register();

      expect(container.read(loginErrorProvider), isNotNull);
      expect(platform.assignedLocation, isNull);
    });

    test('an entry point on a FOREIGN origin falls back to the plain authorize '
        'request instead of stranding the user on a path that origin does not '
        'serve', () async {
      final platform = FakeAuthPlatform();
      final client = MockClient((req) async => http.Response('not found', 404));
      final container = _container(
        platform,
        client,
        // Same shape, wrong host: the return parameter is written
        // origin-relative, so it only resolves on the issuer's own origin.
        registrationUrl:
            'https://elsewhere.example/if/flow/beekeepingit-enrollment/',
      );
      await container.read(authControllerProvider.future);

      await container.read(authControllerProvider.notifier).register();

      final target = Uri.parse(platform.assignedLocation!);
      expect(
        '${target.scheme}://${target.host}${target.path}',
        _authorizeUrl,
        reason:
            'a misconfigured origin must degrade to the provider login page '
            '(which carries its own Sign up link), never to a dead end',
      );
      expect(
        target.queryParameters.containsKey(kRegistrationReturnParam),
        isFalse,
      );
      // The sign-in half of the request is untouched by the fall-back.
      expect(target.queryParameters['code_challenge_method'], 'S256');
      expect(
        platform.readSession('bk.oauth_state'),
        target.queryParameters['state'],
      );
    });

    test('a non-absolute entry point degrades the same way rather than '
        'throwing', () async {
      final platform = FakeAuthPlatform();
      final client = MockClient((req) async => http.Response('not found', 404));
      final container = _container(
        platform,
        client,
        registrationUrl: '/if/flow/beekeepingit-enrollment/',
      );
      await container.read(authControllerProvider.future);

      await container.read(authControllerProvider.notifier).register();

      final target = Uri.parse(platform.assignedLocation!);
      expect('${target.scheme}://${target.host}${target.path}', _authorizeUrl);
      expect(container.read(loginErrorProvider), isNull);
    });

    test('a `//`-prefixed authorize path falls back rather than emitting a '
        'PROTOCOL-relative return reference', () async {
      // The only shape in which "relative" would not mean "same origin":
      // `//evil.example/authorize` resolves to another HOST, not to a path
      // on the provider. It takes a malformed `authorization_endpoint` in
      // the discovery document to reach, so this is defence in depth — but
      // it is the one case that would falsify the open-redirect argument.
      final platform = FakeAuthPlatform();
      final client = MockClient((req) async => http.Response('not found', 404));
      final container = ProviderContainer(
        overrides: [
          oidcIssuerProvider.overrideWith(
            (ref) async => Issuer(
              OpenIdProviderMetadata.fromJson(const {
                'issuer': 'https://idp.example/',
                'authorization_endpoint':
                    'https://idp.example//evil.example/authorize',
                'token_endpoint': _tokenUrl,
                'end_session_endpoint': _endSessionUrl,
                'scopes_supported': ['openid', 'offline_access'],
                'response_types_supported': ['code'],
                'subject_types_supported': ['public'],
                'id_token_signing_alg_values_supported': ['RS256'],
              }),
            ),
          ),
          registrationUrlProvider.overrideWithValue(registrationUrl),
          authControllerProvider.overrideWith(
            () => AuthController(
              platform: platform,
              httpClient: client,
              authNetworkTimeout: _noDeadline,
            ),
          ),
        ],
      );
      addTearDown(container.dispose);
      await container.read(authControllerProvider.future);

      await container.read(authControllerProvider.notifier).register();

      final target = Uri.parse(platform.assignedLocation!);
      expect(target.host, 'idp.example');
      expect(
        target.queryParameters.containsKey(kRegistrationReturnParam),
        isFalse,
      );
    });

    test('the return parameter name is the frozen config contract value', () {
      // Pinned deliberately: the provider-side entry point this parameter is
      // sent to is deployment config (`OIDC_REGISTRATION_URL`), and the
      // parameter name is the other half of that contract — published in
      // oidc-integration.md 7. Renaming it on one side only would drop the
      // user at the IdP with no way back into the app.
      expect(kRegistrationReturnParam, 'next');
    });
  });

  group('code exchange (build())', () {
    test(
      'success populates AuthSession and persists the refresh + id token',
      () async {
        final client = MockClient((req) async {
          expect(req.url.toString(), _tokenUrl);
          final body = Uri(query: req.body).queryParameters;
          expect(body['grant_type'], 'authorization_code');
          expect(body['code'], 'the-code');
          expect(body['code_verifier'], 'verifier-abc');
          return _tokenResponse(
            req,
            access: 'access-xyz',
            refresh: 'refresh-xyz',
            idToken: 'id-xyz',
          );
        });

        final platform = FakeAuthPlatform(
          initialUri: Uri.parse(
            'https://app.example/?code=the-code&state=state-abc',
          ),
        );
        platform.writeSession('bk.oauth_state', 'state-abc');
        platform.writeSession('bk.pkce_verifier', 'verifier-abc');

        final container = _container(platform, client);
        final session = await container.read(authControllerProvider.future);

        expect(session, isNotNull);
        expect(session!.accessToken, 'access-xyz');
        expect(session.refreshToken, 'refresh-xyz');
        expect(session.idToken, 'id-xyz');
        // Durable storage (localStorage, #390) — not sessionStorage.
        expect(platform.readLocal('bk.refresh_token'), 'refresh-xyz');
        expect(platform.readLocal('bk.id_token'), 'id-xyz');
        // Callback params are stripped from the URL after exchange.
        expect(platform.replacedUri?.queryParameters, isEmpty);
        // Single-use PKCE artifacts are removed after the exchange.
        expect(platform.readSession('bk.pkce_verifier'), isNull);
        expect(platform.readSession('bk.oauth_state'), isNull);
      },
    );

    test('the address is cleaned as it is after the exchange, so a route the '
        'router added meanwhile stays (#912)', () async {
      final platform = FakeAuthPlatform(
        initialUri: Uri.parse('https://app.example/?code=c&state=s'),
      );
      platform.writeSession('bk.oauth_state', 's');
      platform.writeSession('bk.pkce_verifier', 'v');
      final client = MockClient((req) async {
        platform.currentUri = Uri.parse(
          'https://app.example/?code=c&state=s#/login',
        );
        return _tokenResponse(req);
      });

      await _container(platform, client).read(authControllerProvider.future);

      expect(platform.replacedUri.toString(), 'https://app.example/#/login');
    });

    test(
      'mismatched state throws (rejects CSRF) and session stays logged out',
      () async {
        final client = MockClient((req) async => _tokenResponse(req));
        final platform = FakeAuthPlatform(
          initialUri: Uri.parse(
            'https://app.example/?code=the-code&state=attacker-state',
          ),
        );
        platform.writeSession('bk.oauth_state', 'expected-state');
        platform.writeSession('bk.pkce_verifier', 'verifier-abc');

        final container = _container(platform, client);
        final session = await container.read(authControllerProvider.future);
        // build() swallows the ArgumentError openid_client throws on a state
        // mismatch and resolves to logged-out rather than throwing out.
        expect(session, isNull);
      },
    );
  });

  // #843 (FR-TEN-1, FR-TEN-2, NFR-SEC-1, D-38): a shared device still holding
  // user A's tokens. Nothing of A's may end up in B's new session.
  group('code exchange over another user\'s stored tokens (#843)', () {
    final revoked = <String>[];
    setUp(revoked.clear);

    Future<(AuthSession?, FakeAuthPlatform)> signInOverA(
      http.Response Function(http.Request) answer,
    ) async {
      final platform = FakeAuthPlatform(
        initialUri: Uri.parse('https://app.example/?code=c&state=s'),
      );
      platform.writeSession('bk.oauth_state', 's');
      platform.writeSession('bk.pkce_verifier', 'v');
      platform.writeLocal('bk.refresh_token', 'refresh-of-a');
      platform.writeLocal('bk.id_token', 'id-of-a');
      final container = _container(
        platform,
        MockClient((req) async {
          if (req.url.path != '/revoke') return answer(req);
          revoked.add(req.bodyFields['token']!);
          return http.Response('', 200, request: req);
        }),
        revocationEndpoint: 'https://idp.example/revoke',
      );
      final session = await container.read(authControllerProvider.future);
      await pumpEventQueue();
      return (session, platform);
    }

    test('without an id_token it is a failed login: nothing is stored and the '
        'new refresh token is revoked', () async {
      final (session, platform) = await signInOverA(
        (req) => _tokenResponse(req, refresh: 'refresh-of-b', idToken: null),
      );

      expect(session, isNull);
      expect(platform.readLocal('bk.refresh_token'), 'refresh-of-a');
      expect(platform.readLocal('bk.id_token'), 'id-of-a');
      expect(revoked, ['refresh-of-b']);
    });

    test(
      'without a refresh_token it signs in and removes the other user\'s',
      () async {
        final (session, platform) = await signInOverA(
          (req) => _tokenResponse(req, refresh: null, idToken: 'id-of-b'),
        );

        expect(session?.idToken, 'id-of-b');
        expect(session?.refreshToken, isEmpty);
        expect(platform.readLocal('bk.refresh_token'), isNull);
        expect(platform.readLocal('bk.id_token'), 'id-of-b');
      },
    );

    test('a refresh without an id_token keeps the stored one', () async {
      final platform = FakeAuthPlatform();
      platform.writeLocal('bk.refresh_token', 'refresh-of-a');
      platform.writeLocal('bk.id_token', 'id-of-a');
      final container = _container(
        platform,
        MockClient(
          (req) async =>
              _tokenResponse(req, refresh: 'refresh-2', idToken: null),
        ),
      );

      final session = await container.read(authControllerProvider.future);

      expect(session?.idToken, 'id-of-a');
      expect(platform.readLocal('bk.id_token'), 'id-of-a');
    });
  });

  group('accessToken()', () {
    test('returns the cached token when not expired', () async {
      final calls = <String>[];
      final client = MockClient((req) async {
        calls.add(req.url.toString());
        // Seed exchange only; a second call here would mean an unwanted refresh.
        return _tokenResponse(req, expiresIn: 300);
      });
      final (_, _, notifier) = await buildLoggedInContainer(client: client);
      calls.clear(); // ignore the seed code-exchange call itself

      final token = await notifier.accessToken();
      expect(token, 'access-1');
      expect(calls, isEmpty); // no refresh network call made — still fresh
    });

    test('refreshes when the access token is within 30s of expiry', () async {
      final client = MockClient((req) async {
        final body = Uri(query: req.body).queryParameters;
        if (body['grant_type'] == 'refresh_token') {
          return _tokenResponse(
            req,
            access: 'refreshed-token',
            refresh: 'refresh-2',
          );
        }
        // Seed code-exchange: expire almost immediately so accessToken() refreshes.
        return _tokenResponse(req, expiresIn: 5);
      });
      final (_, platform, notifier) = await buildLoggedInContainer(
        client: client,
      );

      final token = await notifier.accessToken();
      expect(token, 'refreshed-token');
      expect(platform.readLocal('bk.refresh_token'), 'refresh-2');
    });
  });

  group('refresh-token-rejected', () {
    test(
      'a rejected refresh token clears the session without throwing',
      () async {
        final client = MockClient((req) async {
          final body = Uri(query: req.body).queryParameters;
          if (body['grant_type'] == 'refresh_token') {
            return http.Response(
              jsonEncode({'error': 'invalid_grant'}),
              400,
              headers: {'content-type': 'application/json'},
              request: req,
            );
          }
          // Seed code-exchange: expire almost immediately to force a refresh.
          return _tokenResponse(req, refresh: 'revoked-refresh', expiresIn: 5);
        });
        final localStore = FakeLocalStoreEngine();
        final (_, platform, notifier) = await buildLoggedInContainer(
          client: client,
          localStore: localStore,
        );

        final token = await notifier.accessToken();

        expect(token, isNull);
        expect(notifier.state.value, isNull);
        expect(platform.readLocal('bk.refresh_token'), isNull);
        expect(platform.readLocal('bk.id_token'), isNull);
        // #390 regression: a genuine provider rejection must NOT wipe the
        // on-device PowerSync local store — that wipe stays exclusive to
        // explicit logout()/membership-loss purge (auth_controller.dart's
        // own `_refresh` note), so any queued offline writes survive a
        // subsequent re-login.
        expect(localStore.clearCalls, 0);
      },
    );
  });

  group('refresh-network-failure', () {
    test('refresh fails due to a network error, not rejection → session/tokens '
        'are retained', () async {
      final client = MockClient((req) async {
        final body = Uri(query: req.body).queryParameters;
        if (body['grant_type'] == 'refresh_token') {
          // A network/discovery failure while offline — distinct from a
          // provider-rejected grant (OpenIdException, covered by the
          // refresh-token-rejected group above). Offline-first: this must
          // NOT be treated the same as an explicit rejection.
          throw http.ClientException('Failed host lookup');
        }
        // Seed code-exchange: expire almost immediately to force a refresh.
        return _tokenResponse(req, refresh: 'refresh-keep', expiresIn: 5);
      });
      final (_, platform, notifier) = await buildLoggedInContainer(
        client: client,
      );

      final token = await notifier.accessToken();

      // The refresh token was never rejected — just unreachable — so the
      // session must be retained rather than wiped, and the stale access
      // token is still handed back rather than null.
      expect(token, 'access-1');
      expect(notifier.state.value, isNotNull);
      expect(platform.readLocal('bk.refresh_token'), 'refresh-keep');
      expect(platform.readLocal('bk.id_token'), isNotEmpty);
    });
  });

  group('session restore on boot (build()) — offline-first auth (#390)', () {
    test('restores the session from localStorage after a simulated browser '
        'restart (sessionStorage wiped, localStorage survives)', () async {
      // First "browser session": log in normally, which persists the
      // refresh/id token to localStorage (auth_controller.dart's
      // `_persist`).
      final client = MockClient((req) async {
        final body = Uri(query: req.body).queryParameters;
        if (body['grant_type'] == 'refresh_token') {
          return _tokenResponse(
            req,
            access: 'access-after-restart',
            refresh: 'refresh-after-restart',
          );
        }
        return _tokenResponse(req, refresh: 'refresh-before-restart');
      });
      final (container, platform, _) = await buildLoggedInContainer(
        client: client,
      );
      expect(platform.readLocal('bk.refresh_token'), 'refresh-before-restart');

      // Simulate the browser closing and reopening: sessionStorage (PKCE
      // artifacts, and pre-#390 this would have held the tokens too) is
      // wiped; localStorage is not. A fresh container/notifier stands in
      // for the fresh page load — build() must re-run and restore.
      platform.simulateBrowserRestart(
        newUri: Uri.parse('https://app.example/apiaries'),
      );
      container.dispose();
      final freshContainer = _container(platform, client);
      addTearDown(freshContainer.dispose);

      final restored = await freshContainer.read(authControllerProvider.future);

      expect(restored, isNotNull);
      expect(restored!.accessToken, 'access-after-restart');
      expect(restored.refreshToken, 'refresh-after-restart');
      expect(restored.isExpired, isFalse);
    });

    test(
      'sessionStorage→localStorage migration: a refresh token left over from '
      'before #390 is restored and rewritten to localStorage',
      () async {
        final platform = FakeAuthPlatform();
        // Simulates a pre-#390 session: tokens were written to sessionStorage.
        platform.writeSession('bk.refresh_token', 'legacy-refresh');
        platform.writeSession('bk.id_token', 'legacy-id');
        final client = MockClient(
          (req) async => _tokenResponse(
            req,
            access: 'migrated-access',
            refresh: 'migrated-refresh',
          ),
        );

        final container = _container(platform, client);
        addTearDown(container.dispose);
        final session = await container.read(authControllerProvider.future);

        expect(session, isNotNull);
        expect(session!.accessToken, 'migrated-access');
        // The legacy value migrated to localStorage...
        expect(platform.readLocal('bk.refresh_token'), 'migrated-refresh');
        // ...and no longer lives in sessionStorage.
        expect(platform.readSession('bk.refresh_token'), isNull);
      },
    );

    test(
      'offline boot (network failure restoring the session) resolves to a '
      'stale placeholder session, keeping the refresh token — not null',
      () async {
        final platform = FakeAuthPlatform();
        platform.writeLocal('bk.refresh_token', 'refresh-offline');
        platform.writeLocal('bk.id_token', 'id-offline');
        final client = MockClient((req) async {
          throw http.ClientException('Failed host lookup');
        });

        final container = _container(platform, client);
        addTearDown(container.dispose);
        final session = await container.read(authControllerProvider.future);

        expect(session, isNotNull);
        expect(session!.accessToken, isEmpty);
        expect(session.refreshToken, 'refresh-offline');
        expect(session.idToken, 'id-offline');
        expect(session.isExpired, isTrue);
        // The refresh token was never rejected — just unreachable — so it
        // must be retained for the next accessToken() retry, not wiped.
        expect(platform.readLocal('bk.refresh_token'), 'refresh-offline');

        // accessToken() must not hand back the empty placeholder token as a
        // bogus bearer token.
        final notifier = container.read(authControllerProvider.notifier);
        final token = await notifier.accessToken();
        expect(token, isNull);
      },
    );

    test('a provider rejection while restoring on boot clears the session and '
        'resolves to null (re-login required)', () async {
      final platform = FakeAuthPlatform();
      platform.writeLocal('bk.refresh_token', 'revoked-refresh');
      platform.writeLocal('bk.id_token', 'id-revoked');
      platform.writeLocal('bk.sign_in', 'sign-in-revoked');
      final client = MockClient(
        (req) async => http.Response(
          jsonEncode({'error': 'invalid_grant'}),
          400,
          headers: {'content-type': 'application/json'},
          request: req,
        ),
      );

      final localStore = FakeLocalStoreEngine();
      final container = ProviderContainer(
        overrides: [
          oidcIssuerProvider.overrideWith((ref) async => fakeIssuer()),
          authControllerProvider.overrideWith(
            () => AuthController(
              platform: platform,
              httpClient: client,
              clearLocalStore: () async => localStore,
              authNetworkTimeout: _noDeadline,
            ),
          ),
        ],
      );
      addTearDown(container.dispose);

      final session = await container.read(authControllerProvider.future);

      expect(session, isNull);
      expect(platform.readLocal('bk.refresh_token'), isNull);
      expect(platform.readLocal('bk.id_token'), isNull);
      expect(platform.readLocal('bk.sign_in'), isNull);
      // Rejection must not wipe the on-device PowerSync local store — that
      // wipe stays exclusive to explicit logout()/membership-loss purge.
      expect(localStore.clearCalls, 0);
    });

    test('a discovery/refresh hang during boot restore completes within the '
        'bounded timeout, falling back to a stale session', () {
      // Fake time, not a `Stopwatch` (#705, following #697/PR #704). "The boot
      // path finished in under 50ms of wall clock" is only a lower bound: a
      // starved isolate can be descheduled for far longer than the injected
      // 10ms timeout while the code under test behaves perfectly, and this is
      // the assertion that was observed failing (`Actual: <2632>`, and worse)
      // under concurrent load. Advancing the clock by hand removes the wall
      // clock entirely *and* strengthens the assertion: rather than "it was
      // fast enough", it now pins the fallback to the 10ms deadline exactly —
      // nothing at 9ms, the stale session at 10ms.
      fakeAsync((async) {
        final platform = FakeAuthPlatform();
        platform.writeLocal('bk.refresh_token', 'refresh-slow-link');
        final client = MockClient((req) async {
          // Never resolves within the test's short injected timeout —
          // stands in for a dead/very slow link during the refresh-token
          // POST. Comfortably past the timeout, so crossing the deadline
          // below cannot be the mock answering.
          await Future<void>.delayed(const Duration(milliseconds: 60));
          return _tokenResponse(req);
        });

        final container = _container(
          platform,
          client,
          // A short injected timeout (test-only seam) stands in for the
          // real 5s `_kAuthNetworkTimeout` so this test stays fast.
          authNetworkTimeout: const Duration(milliseconds: 10),
        );

        AuthSession? session;
        var settled = false;
        unawaited(
          container.read(authControllerProvider.future).then((s) {
            session = s;
            settled = true;
          }),
        );

        async.elapse(const Duration(milliseconds: 9));

        expect(
          settled,
          isFalse,
          reason: 'still inside the 10ms bounded timeout',
        );

        async.elapse(const Duration(milliseconds: 1));

        expect(
          settled,
          isTrue,
          reason:
              'the timeout fired at exactly 10ms — the mock does not answer '
              'until 60ms, so its own completion cannot be what produced '
              'this result',
        );
        expect(
          session,
          isA<AuthSession>()
              .having((s) => s.accessToken, 'accessToken', isEmpty)
              .having(
                (s) => s.refreshToken,
                'refreshToken',
                'refresh-slow-link',
              )
              .having((s) => s.isExpired, 'isExpired', isTrue),
        );
      });
    });
  });

  group('logout()', () {
    test('redirects to the front-channel end-session URL (id_token_hint) and clears local state', () async {
      final client = MockClient(
        (req) async => _tokenResponse(req, idToken: 'id-1'),
      );
      final (_, platform, notifier) = await buildLoggedInContainer(
        client: client,
        localStore: FakeLocalStoreEngine(),
      );
      // A leftover mid-flow-login artifact the defensive sweep must also clear.
      platform.writeSession('bk.pkce_verifier', 'leftover-verifier');

      await notifier.logout();

      // Front-channel RP-initiated logout: a browser redirect to the discovered
      // end_session_endpoint carrying the id_token_hint (replaces the previous
      // refresh-token POST to the provider's logout endpoint).
      //
      // Since #237 BOTH parameters are load-bearing, not belt-and-braces, but
      // they fail DIFFERENTLY (auth.md §8.18). The provider now allow-lists
      // post_logout_redirect_uri, and authentik REQUIRES id_token_hint
      // alongside it: drop the hint and sign-out is a 400 at the IdP. Drop
      // post_logout_redirect_uri and there is no 400 — EndSessionView.validate
      // simply plans no redirect, so the browser dead-ends on the session-end
      // interstitial instead of returning to /login. That is #237's original
      // symptom, which is exactly why this assertion pins it.
      // The redirect URI must stay the app's OWN origin (platform.redirectUri):
      // it has to match the allow-list exactly, and it is never computed from
      // anything a caller supplies.
      expect(platform.assignedLocation, isNotNull);
      // #958: by way of the provider's cancel step, which drops a flow left
      // unfinished there (the account page leaves one) and then follows `next`.
      // The provider refuses a `next` that names a host, so it must be a path.
      final assigned = Uri.parse(platform.assignedLocation!);
      expect(assigned.origin, Uri.parse(_endSessionUrl).origin);
      expect(assigned.path, '/flows/-/cancel/');
      expect(assigned.queryParameters.keys, ['next']);
      final next = assigned.queryParameters['next']!;
      expect(next, startsWith('/end-session?'));
      final logoutUri = assigned.resolve(next);
      expect(
        '${logoutUri.scheme}://${logoutUri.host}${logoutUri.path}',
        _endSessionUrl,
      );
      expect(logoutUri.queryParameters['id_token_hint'], 'id-1');
      expect(
        logoutUri.queryParameters['post_logout_redirect_uri'],
        platform.redirectUri,
      );

      expect(notifier.state.value, isNull);
      expect(platform.hasAnySession, isFalse);
      // #390: the refresh/id token now live in localStorage, not
      // sessionStorage — logout must clear that store too.
      expect(platform.hasAnyLocal, isFalse);
    });

    test(
      'degrades gracefully to locally-logged-out when discovery/redirect fails',
      () async {
        // Seed a session first with a working client...
        final (_, platform, notifier) = await buildLoggedInContainer(
          client: MockClient((req) async => _tokenResponse(req)),
          localStore: FakeLocalStoreEngine(),
        );

        await notifier.logout();

        // Local state is cleared FIRST, so even if the front-channel step can't
        // complete the user ends up logged out locally (offline-degrade).
        expect(notifier.state.value, isNull);
        expect(platform.hasAnySession, isFalse);
        expect(platform.hasAnyLocal, isFalse);
      },
    );

    // #237 REGRESSION. Every step before the front-channel redirect is
    // documented as best-effort and wrapped in a catch — but a catch only
    // handles a THROW. A local-store wipe that simply never completes (a
    // PowerSync teardown stall) used to park sign-out forever: no end-session
    // request, no navigation, and a UI still showing the user signed in. The
    // walking-skeleton e2e caught it as a confirmed "Sign out" click followed
    // by 60s of zero network activity. Every such step is now bounded, so the
    // redirect always happens.
    test('a local-store wipe that HANGS still reaches the end-session redirect (#237)', () {
      fakeAsync((async) {
        final localStore = HangingLocalStoreEngine();
        late FakeAuthPlatform platform;
        late AuthController notifier;
        unawaited(
          buildLoggedInContainer(
            client: MockClient((req) async => _tokenResponse(req)),
            localStore: localStore,
            authNetworkTimeout: const Duration(milliseconds: 20),
          ).then((built) => (_, platform, notifier) = built),
        );
        async.flushMicrotasks();

        var done = false;
        unawaited(notifier.logout().then((_) => done = true));
        async.elapse(const Duration(milliseconds: 19));

        expect(
          localStore.clearCalls,
          1,
          reason: 'the wipe is still attempted first, it just cannot block',
        );
        expect(platform.assignedLocation, isNull);

        async.elapse(const Duration(milliseconds: 1));

        expect(done, isTrue);
        expect(
          platform.assignedLocation,
          contains('end-session'),
          reason:
              'the front-channel end-session redirect must still be issued — '
              'that is the only thing that ends the provider SSO session',
        );
        expect(notifier.state.value, isNull);
        expect(platform.hasAnySession, isFalse);
      });
    });

    // #390: onboarding gate cache clearing — a second user on the same
    // shared browser must never see a prior user's cached profile/org.
    test(
      'clears the onboarding cache (profile/organization snapshots)',
      () async {
        final prefs = FakeLocalPrefs();
        prefs.write(kProfileCacheKey, '{"id":"prior-user"}');
        prefs.write(kOrganizationCacheKey, '{"id":"prior-org"}');
        final client = MockClient((req) async => _tokenResponse(req));
        final (_, _, notifier) = await buildLoggedInContainer(
          client: client,
          localStore: FakeLocalStoreEngine(),
          localPrefs: prefs,
        );

        await notifier.logout();

        expect(prefs.isEmpty, isTrue);
      },
    );

    // #81: sync/notification settings are device-local (LocalPrefs), not the
    // server-synced Profile resource — same shared-device privacy stance as
    // the onboarding cache above, so they're purged the same way.
    test('clears the device-local sync/notification settings (#81)', () async {
      final prefs = FakeLocalPrefs();
      prefs.write(kAutoSyncEnabledKey, 'false');
      prefs.write(kNotificationsEnabledKey, 'false');
      final client = MockClient((req) async => _tokenResponse(req));
      final (_, _, notifier) = await buildLoggedInContainer(
        client: client,
        localStore: FakeLocalStoreEngine(),
        localPrefs: prefs,
      );

      await notifier.logout();

      expect(prefs.isEmpty, isTrue);
    });

    // #82: a second user on the same shared device must never inherit the
    // prior user's notification toggles or "already notified" dedup state
    // (mirrors the onboarding-cache clearing test above).
    test(
      'clears the notification engine\'s preference + dedup state',
      () async {
        final prefs = FakeLocalPrefs();
        prefs.write(kNotificationPreferencesKey, '{"sync_failure":false}');
        prefs.write(kNotificationDedupStateKey, '{"wasFullySynced":true}');
        final client = MockClient((req) async => _tokenResponse(req));
        final (_, _, notifier) = await buildLoggedInContainer(
          client: client,
          localStore: FakeLocalStoreEngine(),
          localPrefs: prefs,
        );

        await notifier.logout();

        expect(prefs.isEmpty, isTrue);
      },
    );

    // #664/D-38: the marker naming whose OIDC subject the local store was
    // opened for. Logout has already wiped that store, so leaving the marker
    // behind would only keep a user identifier on a shared device — and
    // dropping it cannot weaken the guarantee, because a missing marker makes
    // the next sign-in purge (fail closed) rather than trust.
    test('clears the local-store owner marker (#664)', () async {
      final prefs = FakeLocalPrefs();
      prefs.write(kLocalStoreSubjectKey, 'sub-prior-user');
      final client = MockClient((req) async => _tokenResponse(req));
      final (_, _, notifier) = await buildLoggedInContainer(
        client: client,
        localStore: FakeLocalStoreEngine(),
        localPrefs: prefs,
      );

      await notifier.logout();

      expect(prefs.read(kLocalStoreSubjectKey), isNull);
    });

    test(
      'logging out with no session (already logged out) does not redirect',
      () async {
        final client = MockClient((req) async => _tokenResponse(req));
        final platform = FakeAuthPlatform();
        final container = _container(
          platform,
          client,
          localStore: FakeLocalStoreEngine(),
        );
        await container.read(
          authControllerProvider.future,
        ); // no code/refresh in URL → null session
        final notifier = container.read(authControllerProvider.notifier);

        await notifier.logout();

        expect(platform.assignedLocation, isNull);
        expect(notifier.state.value, isNull);
      },
    );

    // #125: logout must wipe the on-device local store, not just disconnect,
    // so a second user on the same shared browser never sees the previous
    // session's replicated rows.
    test('wipes the local store via LocalStoreEngine.clear()', () async {
      final localStore = FakeLocalStoreEngine();
      final client = MockClient((req) async => _tokenResponse(req));
      final (_, _, notifier) = await buildLoggedInContainer(
        client: client,
        localStore: localStore,
      );

      expect(localStore.clearCalls, 0);
      await notifier.logout();

      expect(localStore.clearCalls, 1);
      expect(notifier.state.value, isNull);
    });

    test(
      'a failing local-store wipe does not block logout (best-effort)',
      () async {
        final client = MockClient((req) async => _tokenResponse(req));
        final platform = FakeAuthPlatform(
          initialUri: Uri.parse(
            'https://app.example/?code=seed-code&state=seed-state',
          ),
        );
        platform.writeSession('bk.oauth_state', 'seed-state');
        platform.writeSession('bk.pkce_verifier', 'seed-verifier');
        final container = ProviderContainer(
          overrides: [
            oidcIssuerProvider.overrideWith((ref) async => fakeIssuer()),
            authControllerProvider.overrideWith(
              () => AuthController(
                platform: platform,
                httpClient: client,
                clearLocalStore: () async =>
                    throw StateError('store unavailable'),
                authNetworkTimeout: _noDeadline,
              ),
            ),
          ],
        );
        addTearDown(container.dispose);
        await container.read(authControllerProvider.future);
        final notifier = container.read(authControllerProvider.notifier);

        await notifier.logout();

        // Session-token clearing and the logged-out state transition still
        // happen even though the store wipe threw.
        expect(notifier.state.value, isNull);
        expect(platform.hasAnySession, isFalse);
      },
    );
  });

  // The link in an email opens in another tab or another browser, which holds
  // no verifier and no state for the sign-in that sent it (#1105).
  group('a callback this tab did not start (#1105)', () {
    final callback = Uri.parse('https://app.example/?code=c&state=elsewhere');

    /// No code may reach the provider.
    MockClient noExchange() => MockClient((req) async {
      final grant = req.bodyFields['grant_type'];
      expect(grant, isNot('authorization_code'));
      return _tokenResponse(req);
    });

    test('is not exchanged: the address is cleaned and one new sign-in '
        'starts', () async {
      final platform = FakeAuthPlatform(initialUri: callback);
      final container = _container(
        platform,
        MockClient((req) async => fail('no request expected: ${req.url}')),
      );

      final session = await container.read(authControllerProvider.future);

      expect(session, isNull);
      expect(platform.replacedUri.toString(), 'https://app.example/');
      expect(platform.assignedLocations, hasLength(1));
      final authorize = Uri.parse(platform.assignedLocation!);
      expect(authorize.path, '/authorize');
      expect(authorize.queryParameters['state'], startsWith('restart.'));
      expect(platform.readSession('bk.pkce_verifier'), isNotNull);
      expect(
        container.read(leavingForProviderProvider),
        Leaving.restartingSignIn,
      );
      expect(container.read(linkKeptSessionProvider), isFalse);
    });

    test('is not restarted again when it answers a restart', () async {
      final platform = FakeAuthPlatform(
        initialUri: Uri.parse(
          'https://app.example/?code=c&state=restart.elsewhere',
        ),
      );
      final container = _container(platform, noExchange());

      final session = await container.read(authControllerProvider.future);

      expect(session, isNull);
      expect(platform.replacedUri.toString(), 'https://app.example/');
      expect(platform.assignedLocations, isEmpty);
      expect(container.read(leavingForProviderProvider), isNull);
    });

    test('leaves a stored session as it was, restored', () async {
      final platform = FakeAuthPlatform(initialUri: callback);
      platform.writeLocal('bk.refresh_token', 'refresh-0');
      platform.writeLocal('bk.id_token', 'id-token-1');
      final grants = <String>[];
      final container = _container(
        platform,
        MockClient((req) async {
          grants.add(req.bodyFields['grant_type'] ?? req.url.path);
          return _tokenResponse(req);
        }),
        revocationEndpoint: 'https://idp.example/revoke',
      );

      final session = await container.read(authControllerProvider.future);
      await pumpEventQueue();

      expect(session?.accessToken, 'access-1');
      expect(grants, ['refresh_token']);
      expect(platform.replacedUri.toString(), 'https://app.example/');
      expect(platform.assignedLocations, isEmpty);
      expect(container.read(linkKeptSessionProvider), isTrue);
    });

    test('says that the stored session was kept when it cannot be renewed '
        'for now', () async {
      final platform = FakeAuthPlatform(initialUri: callback);
      platform.writeLocal('bk.refresh_token', 'refresh-0');
      platform.writeLocal('bk.id_token', 'id-token-1');
      final container = _container(
        platform,
        MockClient((req) async => throw http.ClientException('offline')),
      );

      final session = await container.read(authControllerProvider.future);

      expect(session?.refreshToken, 'refresh-0');
      expect(session?.accessToken, isEmpty);
      expect(platform.assignedLocations, isEmpty);
      expect(container.read(linkKeptSessionProvider), isTrue);
    });

    test('stops saying it on sign-out', () async {
      final platform = FakeAuthPlatform(initialUri: callback);
      platform.writeLocal('bk.refresh_token', 'refresh-0');
      platform.writeLocal('bk.id_token', 'id-token-1');
      final container = _container(
        platform,
        MockClient((req) async => _tokenResponse(req)),
        localStore: FakeLocalStoreEngine(),
        localPrefs: FakeLocalPrefs(),
      );
      await container.read(authControllerProvider.future);
      expect(container.read(linkKeptSessionProvider), isTrue);

      await container.read(authControllerProvider.notifier).logout();

      expect(container.read(linkKeptSessionProvider), isFalse);
    });

    test('says nothing for an ordinary start with a stored session', () async {
      final platform = FakeAuthPlatform();
      platform.writeLocal('bk.refresh_token', 'refresh-0');
      platform.writeLocal('bk.id_token', 'id-token-1');
      final container = _container(
        platform,
        MockClient((req) async => _tokenResponse(req)),
      );

      final session = await container.read(authControllerProvider.future);
      await pumpEventQueue();

      expect(session, isNotNull);
      expect(container.read(linkKeptSessionProvider), isFalse);
    });

    test('is restarted when the provider rejects the stored token', () async {
      final platform = FakeAuthPlatform(initialUri: callback);
      platform.writeLocal('bk.refresh_token', 'refresh-0');
      platform.writeLocal('bk.id_token', 'id-token-1');
      final container = _container(
        platform,
        MockClient(
          (req) async => http.Response(
            jsonEncode({'error': 'invalid_grant'}),
            400,
            headers: {'content-type': 'application/json'},
            request: req,
          ),
        ),
      );

      final session = await container.read(authControllerProvider.future);

      expect(session, isNull);
      expect(platform.assignedLocations, hasLength(1));
      expect(platform.assignedLocation, contains('state=restart.'));
      expect(container.read(linkKeptSessionProvider), isFalse);
    });

    test('is refused, not restarted, when this tab has a sign-in of its own '
        'under way', () async {
      final platform = FakeAuthPlatform(initialUri: callback);
      platform.writeSession('bk.pkce_verifier', 'stale-verifier');
      platform.writeSession('bk.oauth_state', 'stale-state');
      final container = _container(platform, noExchange());

      final session = await container.read(authControllerProvider.future);

      expect(session, isNull);
      expect(platform.assignedLocations, isEmpty);
    });

    test('shows the error on the sign-in page when the restart cannot '
        'begin', () async {
      final platform = FakeAuthPlatform(initialUri: callback);
      final container = _container(
        platform,
        noExchange(),
        discover: () async => throw Exception('offline'),
      );

      final session = await container.read(authControllerProvider.future);

      expect(session, isNull);
      expect(container.read(loginErrorProvider), isNotNull);
      expect(container.read(leavingForProviderProvider), isNull);
      expect(platform.assignedLocations, isEmpty);
    });

    test('gives up on a discovery that hangs, and does not navigate later', () {
      fakeAsync((async) {
        final platform = FakeAuthPlatform(initialUri: callback);
        final discovery = Completer<Issuer>();
        final container = _container(
          platform,
          noExchange(),
          discover: () => discovery.future,
          authNetworkTimeout: const Duration(seconds: 5),
        );
        var settled = false;
        unawaited(
          container
              .read(authControllerProvider.future)
              .then((_) => settled = true),
        );

        async.elapse(const Duration(seconds: 5));
        expect(settled, isTrue);
        expect(container.read(loginErrorProvider), isA<TimeoutException>());
        expect(container.read(leavingForProviderProvider), isNull);

        discovery.complete(fakeIssuer());
        async.flushMicrotasks();
        expect(platform.assignedLocations, isEmpty);
      });
    });
  });

  group('a code exchange that outlasts its limit', () {
    FakeAuthPlatform returning() =>
        FakeAuthPlatform(
            initialUri: Uri.parse('https://app.example/?code=c&state=s'),
          )
          ..writeSession('bk.oauth_state', 's')
          ..writeSession('bk.pkce_verifier', 'v');

    test('stores nothing when it answers late, and revokes that token', () {
      fakeAsync((async) {
        final platform = returning();
        final revoked = <String>[];
        final container = _container(
          platform,
          MockClient((req) async {
            if (req.url.path == '/revoke') {
              revoked.add(req.bodyFields['token']!);
              return http.Response('', 200, request: req);
            }
            await Future<void>.delayed(const Duration(seconds: 25));
            return _tokenResponse(req, refresh: 'late-refresh');
          }),
          revocationEndpoint: 'https://idp.example/revoke',
        );
        container.listen(authControllerProvider, (_, _) {});

        async.elapse(const Duration(seconds: 30));

        expect(platform.readLocal('bk.refresh_token'), isNull);
        expect(container.read(authControllerProvider).value, isNull);
        expect(revoked, ['late-refresh']);
      });
    });

    test('gives up a discovery still unanswered, so the next press asks '
        'again', () {
      fakeAsync((async) {
        final platform = returning();
        var lookups = 0;
        final container = _container(
          platform,
          MockClient((req) async => fail('no request expected: ${req.url}')),
          discover: () => ++lookups == 1
              ? Completer<Issuer>().future
              : Future.value(fakeIssuer()),
        );
        container.listen(authControllerProvider, (_, _) {});
        async.elapse(const Duration(seconds: 20));

        unawaited(container.read(authControllerProvider.notifier).login());
        async.elapse(const Duration(seconds: 1));

        expect(lookups, 2);
        expect(platform.assignedLocations, hasLength(1));
      });
    });
  });

  // A sign-in started while the sign-out is still on its way would replace that
  // navigation, and the provider's session would answer it (#1106).
  group('leaving for the provider (#1106)', () {
    Future<(ProviderContainer, FakeAuthPlatform, AuthController)> signedIn({
      Future<Issuer> Function()? discover,
    }) async {
      final platform = FakeAuthPlatform(
        initialUri: Uri.parse('https://app.example/?code=c&state=s'),
      );
      platform.writeSession('bk.oauth_state', 's');
      platform.writeSession('bk.pkce_verifier', 'v');
      final container = _container(
        platform,
        MockClient((req) async => _tokenResponse(req)),
        localStore: FakeLocalStoreEngine(),
        discover: discover,
      );
      await container.read(authControllerProvider.future);
      return (
        container,
        platform,
        container.read(authControllerProvider.notifier),
      );
    }

    test('is already so when the session ends, and neither sign-in nor '
        'account creation replaces the navigation', () async {
      final (container, platform, notifier) = await signedIn();
      Leaving? leavingAtSignOut;
      container.listen(authControllerProvider, (_, next) {
        if (next.value == null) {
          leavingAtSignOut = container.read(leavingForProviderProvider);
        }
      });

      await notifier.logout();
      await notifier.login();
      await notifier.register();

      expect(leavingAtSignOut, Leaving.signingOut);
      expect(platform.assignedLocations, hasLength(1));
      expect(platform.assignedLocation, contains('end-session'));
      expect(container.read(leavingForProviderProvider), Leaving.signingOut);
    });

    test('ends when the provider cannot be found, and sign-in can be tried '
        'again', () async {
      var offline = false;
      final (container, platform, notifier) = await signedIn(
        discover: () async =>
            offline ? throw Exception('offline') : fakeIssuer(),
      );
      offline = true;
      container.invalidate(oidcIssuerProvider);

      await notifier.logout();

      expect(notifier.state.value, isNull);
      expect(platform.assignedLocations, isEmpty);
      expect(container.read(leavingForProviderProvider), isNull);

      offline = false;
      await notifier.login();
      expect(platform.assignedLocations, hasLength(1));
    });

    test('ends after 20 seconds on a page that is still there', () {
      fakeAsync((async) {
        late ProviderContainer container;
        late AuthController notifier;
        unawaited(signedIn().then((built) => (container, _, notifier) = built));
        async.flushMicrotasks();
        unawaited(notifier.logout());
        async.flushMicrotasks();

        async.elapse(const Duration(seconds: 19));
        expect(container.read(leavingForProviderProvider), Leaving.signingOut);

        async.elapse(const Duration(seconds: 1));
        expect(container.read(leavingForProviderProvider), isNull);
      });
    });

    test('gives the navigation itself the whole bound, however long the steps '
        'before it took', () {
      fakeAsync((async) {
        var slow = false;
        late ProviderContainer container;
        late FakeAuthPlatform platform;
        late AuthController notifier;
        unawaited(
          signedIn(
            discover: () async {
              if (slow) {
                await Future<void>.delayed(const Duration(seconds: 15));
              }
              return fakeIssuer();
            },
          ).then((built) => (container, platform, notifier) = built),
        );
        async.flushMicrotasks();
        slow = true;
        container.invalidate(oidcIssuerProvider);
        unawaited(notifier.logout());

        for (var i = 0; platform.assignedLocations.isEmpty && i < 60; i++) {
          async.elapse(const Duration(seconds: 1));
        }
        expect(platform.assignedLocations, hasLength(1));
        async.elapse(const Duration(seconds: 19));

        expect(container.read(leavingForProviderProvider), Leaving.signingOut);
      });
    });

    test('ends when the browser shows the page again', () async {
      final (container, platform, notifier) = await signedIn();
      await notifier.logout();
      expect(container.read(leavingForProviderProvider), Leaving.signingOut);

      platform.restoredPages.add(null);
      await pumpEventQueue();

      expect(container.read(leavingForProviderProvider), isNull);
    });
  });
}
