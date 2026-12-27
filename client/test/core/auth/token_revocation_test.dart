import 'dart:async';
import 'dart:convert';

import 'package:beekeepingit_client/core/auth/auth_controller.dart';
import 'package:beekeepingit_client/core/auth/token_revocation.dart';
import 'package:beekeepingit_client/core/storage/local_prefs.dart';
import 'package:fake_async/fake_async.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:openid_client/openid_client.dart';

import 'auth_controller_test.dart'
    show FakeAuthPlatform, FakeLocalPrefs, FakeLocalStoreEngine;

const _revokeUrl = 'https://idp.example/revoke';

/// The discovery metadata authentik really publishes for this flow: a
/// revocation endpoint, and `client_secret_basic` among the auth methods —
/// which is what makes openid_client's own `Credential.revoke()` attach an
/// `Authorization` header.
Issuer _issuer() => Issuer(
  OpenIdProviderMetadata.fromJson(const {
    'issuer': 'https://idp.example/',
    'authorization_endpoint': 'https://idp.example/authorize',
    'token_endpoint': 'https://idp.example/token',
    'end_session_endpoint': 'https://idp.example/end-session',
    'revocation_endpoint': _revokeUrl,
    'token_endpoint_auth_methods_supported': [
      'client_secret_post',
      'client_secret_basic',
    ],
    'scopes_supported': ['openid', 'profile', 'email', 'offline_access'],
    'response_types_supported': ['code'],
    'subject_types_supported': ['public'],
    'id_token_signing_alg_values_supported': ['RS256'],
  }),
);

/// A provider that behaves like the deployed one does to a BROWSER: it tracks
/// which refresh tokens are redeemable, and a revocation carrying an
/// `Authorization` header never reaches it, because authentik's revoke view
/// answers the CORS preflight that header triggers without any CORS headers.
class _FakeProvider {
  final Set<String> redeemable = {};
  final List<http.Request> revocations = [];

  /// The refresh tokens presented for redemption, in order.
  final List<String?> redeemed = [];
  bool online = true;
  int revokeStatus = 200;

  /// authentik marks a rotated token as used only at the end of the request,
  /// so two overlapping refreshes of one token can both succeed.
  bool allowsDoubleRedemption = false;

  /// The signed-in user; when set, id tokens carry it as their `sub`.
  String? subject;
  int _minted = 0;
  int expiresIn = 300;

  /// When set, token responses wait for it (to hold a refresh in flight).
  Completer<void>? tokenGate;

  /// When set, discovery waits for it.
  Completer<void>? discoveryGate;

  late final http.Client client = MockClient(_handle);

  Future<Issuer> discover() async {
    if (!online) throw http.ClientException('offline');
    await discoveryGate?.future;
    return _issuer();
  }

  Future<http.Response> _handle(http.Request request) async {
    if (!online) throw http.ClientException('offline', request.url);
    if (request.url.toString() == _revokeUrl) {
      if (request.headers.keys.any((k) => k.toLowerCase() == 'authorization')) {
        throw http.ClientException('CORS preflight blocked', request.url);
      }
      revocations.add(request);
      if (revokeStatus == 200) {
        redeemable.remove(request.bodyFields['token']);
      }
      return http.Response('{}', revokeStatus, request: request);
    }
    final fields = request.bodyFields;
    if (fields['grant_type'] == 'refresh_token') {
      redeemed.add(fields['refresh_token']);
    }
    if (fields['grant_type'] == 'refresh_token' &&
        !redeemable.remove(fields['refresh_token']) &&
        !allowsDoubleRedemption) {
      await tokenGate?.future;
      return http.Response(
        '{"error":"invalid_grant"}',
        400,
        headers: {'content-type': 'application/json'},
        request: request,
      );
    }
    final refresh = 'refresh-${++_minted}';
    redeemable.add(refresh);
    await tokenGate?.future;
    return http.Response(
      jsonEncode({
        'access_token': 'access-$_minted',
        'refresh_token': refresh,
        'id_token': subject == null
            ? 'id-$_minted'
            : 'h.${base64Url.encode(utf8.encode('{"sub":"$subject"}'))}.s',
        'expires_in': expiresIn,
        'token_type': 'Bearer',
      }),
      200,
      headers: {'content-type': 'application/json'},
      request: request,
    );
  }
}

String _idFor(String subject) =>
    'h.${base64Url.encode(utf8.encode('{"sub":"$subject"}'))}.s';

/// A provider that never answers, over a client that can abort the request.
class _HangingClient extends http.BaseClient {
  int aborted = 0;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final trigger = request is http.Abortable ? request.abortTrigger : null;
    if (trigger == null) return Completer<http.StreamedResponse>().future;
    await trigger;
    aborted++;
    throw http.RequestAbortedException(request.url);
  }
}

/// Records which session keys are written, in order.
class _OrderedPlatform extends FakeAuthPlatform {
  _OrderedPlatform()
    : super(initialUri: Uri.parse('https://app.example/?code=c&state=s'));

  final written = <String>[];

  @override
  void writeLocal(String key, String value) {
    if (key == 'bk.id_token' || key == 'bk.refresh_token') written.add(key);
    super.writeLocal(key, value);
  }
}

/// localStorage with no room left for the retry record. Throws a plain object,
/// as a JS `QuotaExceededError` surfaces in Dart: neither Exception nor Error.
class _FullStoragePlatform extends FakeAuthPlatform {
  _FullStoragePlatform()
    : super(initialUri: Uri.parse('https://app.example/?code=c&state=s'));

  @override
  void writeLocal(String key, String value) {
    // ignore: only_throw_errors
    if (key == kPendingRevocationsKey) throw 'QuotaExceededError';
    super.writeLocal(key, value);
  }
}

/// A real deadline is wall clock, which a busy machine can miss (#714). A test
/// about one passing injects a short one and runs on fake time.
const _noDeadline = Duration(hours: 1);

ProviderContainer _boot(
  _FakeProvider provider,
  FakeAuthPlatform platform, {
  Stream<void>? connectivityRestored,
  Duration authNetworkTimeout = _noDeadline,
}) {
  final container = ProviderContainer(
    overrides: [
      oidcIssuerProvider.overrideWith((ref) => provider.discover()),
      authControllerProvider.overrideWith(
        () => AuthController(
          platform: platform,
          httpClient: provider.client,
          clearLocalStore: () async => FakeLocalStoreEngine(),
          localPrefs: FakeLocalPrefs(),
          connectivityRestored: connectivityRestored,
          authNetworkTimeout: authNetworkTimeout,
        ),
      ),
    ],
  );
  addTearDown(container.dispose);
  return container;
}

Future<(ProviderContainer, FakeAuthPlatform)> _signedIn(
  _FakeProvider provider,
) async {
  final platform = FakeAuthPlatform(
    initialUri: Uri.parse('https://app.example/?code=c&state=s'),
  );
  platform.writeSession('bk.oauth_state', 's');
  platform.writeSession('bk.pkce_verifier', 'v');
  final container = _boot(provider, platform);
  expect(await container.read(authControllerProvider.future), isNotNull);
  return (container, platform);
}

/// A new page load on the same device: a fresh container over the same storage.
Future<ProviderContainer> _reload(
  _FakeProvider provider,
  FakeAuthPlatform platform,
) async {
  platform.simulateBrowserRestart(
    newUri: Uri.parse('https://app.example/login'),
  );
  final container = _boot(provider, platform);
  await container.read(authControllerProvider.future);
  await pumpEventQueue();
  return container;
}

void main() {
  group('overlapping refreshes never lose a live token (#889, NFR-SEC-1)', () {
    test('concurrent callers share one refresh', () async {
      final provider = _FakeProvider()..expiresIn = 1;
      final (container, platform) = await _signedIn(provider);
      final notifier = container.read(authControllerProvider.notifier);

      final tokens = await Future.wait([
        notifier.accessToken(),
        notifier.accessToken(),
      ]);

      expect(tokens, ['access-2', 'access-2']);
      expect(provider.redeemed, ['refresh-1']);
      expect(provider.redeemable, {platform.readLocal('bk.refresh_token')});
    });

    test('a refresh that failed offline does not block the retry', () async {
      final provider = _FakeProvider()..expiresIn = 1;
      final (container, _) = await _signedIn(provider);
      final notifier = container.read(authControllerProvider.notifier);

      provider.online = false;
      expect(await notifier.accessToken(), 'access-1', reason: 'stale token');
      provider.online = true;

      expect(await notifier.accessToken(), 'access-2');
    });

    test('a token another tab rotates during discovery is not redeemed '
        'stale', () async {
      final provider = _FakeProvider()
        ..expiresIn = 1
        ..subject = 'user-a';
      final (tabA, platform) = await _signedIn(provider);
      final notifier = tabA.read(authControllerProvider.notifier);
      provider.discoveryGate = Completer<void>();
      tabA.invalidate(oidcIssuerProvider);
      final refreshing = notifier.accessToken();
      await pumpEventQueue();

      provider.redeemable
        ..remove('refresh-1')
        ..add('from-other-tab');
      platform.writeLocal('bk.refresh_token', 'from-other-tab');
      provider.discoveryGate!.complete();

      expect(await refreshing, isNotNull);
      expect(provider.redeemed, ['from-other-tab']);
    });

    test('a tab behind another one uses the newer stored token', () async {
      final provider = _FakeProvider()
        ..expiresIn = 1
        ..subject = 'user-a';
      final (tabA, platform) = await _signedIn(provider);
      platform.currentUri = Uri.parse('https://app.example/home');
      final tabB = _boot(provider, platform);
      await tabB.read(authControllerProvider.future);

      final token = await tabA
          .read(authControllerProvider.notifier)
          .accessToken();

      expect(token, 'access-3');
      expect(provider.redeemed, ['refresh-1', 'refresh-2']);
      expect(platform.readLocal('bk.refresh_token'), 'refresh-3');
    });

    test('a rejection does not delete a token another tab stored meanwhile, '
        'and the session carries on with it', () async {
      final provider = _FakeProvider()
        ..expiresIn = 1
        ..subject = 'user-a';
      final (container, platform) = await _signedIn(provider);

      // Another tab redeems refresh-1 first and stores its successor while
      // this tab's own request is on its way.
      provider.redeemable
        ..remove('refresh-1')
        ..add('from-other-tab');
      provider.tokenGate = Completer<void>();
      final refreshing = container
          .read(authControllerProvider.notifier)
          .accessToken();
      await pumpEventQueue();
      platform.writeLocal('bk.refresh_token', 'from-other-tab');
      provider.tokenGate!.complete();

      expect(await refreshing, isNotNull);
      expect(provider.redeemed, ['refresh-1', 'from-other-tab']);
      expect(container.read(authControllerProvider).value, isNotNull);
      expect(provider.redeemable, {platform.readLocal('bk.refresh_token')});
    });

    test('a stale tab never touches another user\'s stored session', () async {
      final provider = _FakeProvider()
        ..expiresIn = 1
        ..subject = 'user-a';
      final (container, platform) = await _signedIn(provider);
      final claims = base64Url.encode(utf8.encode('{"sub":"user-b"}'));
      platform.writeLocal('bk.refresh_token', 'token-b');
      platform.writeLocal('bk.id_token', 'h.$claims.s');

      final notifier = container.read(authControllerProvider.notifier);
      expect(await notifier.accessToken(), isNull);

      expect(provider.redeemed, isEmpty);
      expect(platform.readLocal('bk.refresh_token'), 'token-b');
      await pumpEventQueue();
      expect(provider.redeemable, isEmpty, reason: 'its own token is revoked');
    });

    test('signing in again in a second tab revokes the token it replaces, and '
        'the first tab carries on', () async {
      final provider = _FakeProvider()
        ..expiresIn = 1
        ..subject = 'user-a';
      final (tabA, platform) = await _signedIn(provider);

      platform.currentUri = Uri.parse('https://app.example/?code=c&state=s');
      platform.writeSession('bk.oauth_state', 's');
      platform.writeSession('bk.pkce_verifier', 'v');
      final tabB = _boot(provider, platform);
      await tabB.read(authControllerProvider.future);
      await pumpEventQueue();
      expect(provider.redeemable, {'refresh-2'});

      final notifier = tabA.read(authControllerProvider.notifier);
      expect(await notifier.accessToken(), 'access-3');
      await pumpEventQueue();
      expect(provider.redeemable, {platform.readLocal('bk.refresh_token')});
    });

    test('a refresh that outlives the boot timeout is kept, not lost', () {
      fakeAsync((async) {
        final provider = _FakeProvider()
          ..subject = 'user-a'
          ..redeemable.add('old')
          ..tokenGate = Completer<void>();
        final platform = FakeAuthPlatform();
        platform.writeLocal('bk.refresh_token', 'old');
        platform.writeLocal('bk.id_token', _idFor('user-a'));
        final container = _boot(
          provider,
          platform,
          authNetworkTimeout: const Duration(milliseconds: 200),
        );
        container.listen(authControllerProvider, (_, _) {});
        async.elapse(const Duration(milliseconds: 200));
        expect(
          container.read(authControllerProvider).value?.accessToken,
          isEmpty,
          reason: 'boot gave up waiting',
        );

        String? joined;
        final notifier = container.read(authControllerProvider.notifier);
        unawaited(notifier.accessToken().then((t) => joined = t));
        async.flushMicrotasks();
        provider.tokenGate!.complete();
        async.elapse(Duration.zero);

        expect(joined, 'access-1');
        expect(provider.redeemed, ['old'], reason: 'joined the boot refresh');
        expect(platform.readLocal('bk.refresh_token'), 'refresh-1');
      });
    });
  });

  group('signing out revokes the refresh token (#830, NFR-SEC-1)', () {
    test('online: the token is dead at the provider, before the redirect, via '
        'a request a browser can actually deliver', () async {
      final provider = _FakeProvider();
      final (container, platform) = await _signedIn(provider);
      expect(provider.redeemable, {'refresh-1'});

      await container.read(authControllerProvider.notifier).logout();

      expect(provider.redeemable, isEmpty);
      final request = provider.revocations.single;
      expect(request.bodyFields, {
        'client_id': 'beekeepingit-pwa',
        'token': 'refresh-1',
        'token_type_hint': 'refresh_token',
      });
      expect(platform.assignedLocation, contains('end-session'));
      expect(platform.hasAnyLocal, isFalse, reason: 'nothing left to retry');
    });

    test('offline: signed out locally at once, and the token is revoked on '
        'the next online start', () async {
      final provider = _FakeProvider();
      final (container, platform) = await _signedIn(provider);

      provider.online = false;
      final notifier = container.read(authControllerProvider.notifier);
      await notifier.logout();

      expect(container.read(authControllerProvider).value, isNull);
      expect(platform.readLocal('bk.refresh_token'), isNull);
      expect(platform.readLocal('bk.id_token'), isNull);
      expect(provider.redeemable, {'refresh-1'}, reason: 'still offline');
      expect(container.read(revocationPendingProvider), isTrue);
      expect(
        platform.assignedLocation,
        isNull,
        reason:
            'redirecting to an unreachable provider would replace the app, and '
            'with it the notice and the reconnect retry, with an error page',
      );
      container.dispose();

      provider.online = true;
      final restarted = await _reload(provider, platform);

      expect(provider.redeemable, isEmpty);
      expect(platform.hasAnyLocal, isFalse);
      expect(
        restarted.read(authControllerProvider).value,
        isNull,
        reason: 'a token awaiting revocation must never restore a session',
      );
    });

    test('a refresh in flight when signing out cannot sign the user back in or '
        'leave its rotated token alive', () async {
      final provider = _FakeProvider()..expiresIn = 1;
      final (container, platform) = await _signedIn(provider);
      final notifier = container.read(authControllerProvider.notifier);

      provider.tokenGate = Completer<void>();
      final refreshing = notifier.accessToken();
      await pumpEventQueue();
      expect(provider.redeemable, {'refresh-2'}, reason: 'rotated server-side');

      await notifier.logout();
      provider.tokenGate!.complete();
      expect(await refreshing, isNull);
      await pumpEventQueue();

      expect(container.read(authControllerProvider).value, isNull);
      expect(platform.readLocal('bk.refresh_token'), isNull);
      expect(provider.redeemable, isEmpty);
    });

    test('the token another tab rotated to is revoked too', () async {
      final provider = _FakeProvider();
      final (container, platform) = await _signedIn(provider);
      provider.redeemable.add('other-tab');
      platform.writeLocal('bk.refresh_token', 'other-tab');

      await container.read(authControllerProvider.notifier).logout();

      expect(provider.redeemable, isEmpty);
    });

    for (final inFlight in [true, false]) {
      test('another open tab cannot revive the session with a refresh '
          '${inFlight ? 'already in flight' : 'started afterwards'}', () async {
        final provider = _FakeProvider()..expiresIn = 1;
        final (tabA, platform) = await _signedIn(provider);
        platform.currentUri = Uri.parse('https://app.example/home');
        // Tab B restores its own session from the shared storage.
        final tabB = _boot(provider, platform);
        await tabB.read(authControllerProvider.future);
        final notifierB = tabB.read(authControllerProvider.notifier);

        Future<String?>? refreshing;
        if (inFlight) {
          provider.tokenGate = Completer<void>();
          refreshing = notifierB.accessToken();
          await pumpEventQueue();
        } else {
          provider.online = false;
        }
        await tabA.read(authControllerProvider.notifier).logout();
        provider.online = true;
        refreshing ??= notifierB.accessToken();
        provider.tokenGate?.complete();

        expect(await refreshing, isNull);
        await pumpEventQueue();
        expect(tabB.read(authControllerProvider).value, isNull);
        expect(platform.readLocal('bk.refresh_token'), isNull);
        if (inFlight) expect(provider.redeemable, isEmpty);
      });
    }

    test('overlapping refreshes in two tabs that both succeed keep both signed '
        'in and revoke nothing', () async {
      final provider = _FakeProvider()
        ..expiresIn = 1
        ..allowsDoubleRedemption = true
        ..subject = 'user-a';
      final (tabA, platform) = await _signedIn(provider);
      // Only a browser without the lock can still overlap them (#916).
      platform.locks = null;
      platform.currentUri = Uri.parse('https://app.example/home');
      final tabB = _boot(provider, platform);
      await tabB.read(authControllerProvider.future);
      await tabA.read(authControllerProvider.notifier).accessToken();

      provider.tokenGate = Completer<void>();
      final refreshes = [
        for (final tab in [tabA, tabB])
          tab.read(authControllerProvider.notifier).accessToken(),
      ];
      await pumpEventQueue();
      provider.tokenGate!.complete();

      expect(await Future.wait(refreshes), everyElement(isNotNull));
      await pumpEventQueue();
      final stored = platform.readLocal('bk.refresh_token');
      // Revoking the spare would end the stored one too (#1008).
      expect(provider.revocations, isEmpty);
      for (final tab in [tabA, tabB]) {
        expect(tab.read(authControllerProvider).value?.refreshToken, stored);
      }
    });

    test('a refresh never adopts a session another user started in a '
        'different tab', () async {
      final provider = _FakeProvider()
        ..expiresIn = 1
        ..subject = 'user-a';
      final (container, platform) = await _signedIn(provider);
      provider.tokenGate = Completer<void>();
      final refreshing = container
          .read(authControllerProvider.notifier)
          .accessToken();
      await pumpEventQueue();

      final claims = base64Url.encode(utf8.encode('{"sub":"user-b"}'));
      platform.writeLocal('bk.refresh_token', 'token-b');
      platform.writeLocal('bk.id_token', 'h.$claims.s');
      provider.tokenGate!.complete();

      expect(await refreshing, isNull);
      await pumpEventQueue();
      expect(platform.readLocal('bk.refresh_token'), 'token-b');
      expect(provider.redeemable, isEmpty);
    });

    test('a refused storage write does not stop the revocation', () async {
      final provider = _FakeProvider();
      final platform = _FullStoragePlatform();
      platform.writeSession('bk.oauth_state', 's');
      platform.writeSession('bk.pkce_verifier', 'v');
      final container = _boot(provider, platform);
      expect(await container.read(authControllerProvider.future), isNotNull);

      await container.read(authControllerProvider.notifier).logout();

      expect(provider.redeemable, isEmpty);
      expect(platform.hasAnyLocal, isFalse);
      expect(platform.assignedLocation, contains('end-session'));
    });

    test('an unconfirmed revocation (HTTP 503) stays pending', () async {
      final provider = _FakeProvider()..revokeStatus = 503;
      final (container, platform) = await _signedIn(provider);

      await container.read(authControllerProvider.notifier).logout();

      expect(platform.readLocal(kPendingRevocationsKey), contains('refresh-1'));
      expect(container.read(revocationPendingProvider), isTrue);
      expect(
        platform.assignedLocation,
        contains('end-session'),
        reason: 'the SSO session must still be ended',
      );
    });

    test('an app opened offline revokes when the connection returns, even '
        'though its first discovery failed', () async {
      final provider = _FakeProvider()..redeemable.add('old');
      final platform = FakeAuthPlatform();
      platform.writeLocal(
        kPendingRevocationsKey,
        jsonEncode({'old': DateTime.now().millisecondsSinceEpoch}),
      );
      final restored = StreamController<void>.broadcast();
      addTearDown(restored.close);
      provider.online = false;
      final container = _boot(
        provider,
        platform,
        connectivityRestored: restored.stream,
      );
      await container.read(authControllerProvider.future);
      await pumpEventQueue();
      expect(container.read(revocationPendingProvider), isTrue);

      provider.online = true;
      restored.add(null);
      await pumpEventQueue();

      expect(provider.redeemable, isEmpty);
      expect(container.read(revocationPendingProvider), isFalse);
      expect(platform.hasAnyLocal, isFalse);
    });

    test('revoking an earlier session leaves the current one alone', () async {
      final provider = _FakeProvider()..redeemable.addAll({'old', 'current'});
      final platform = FakeAuthPlatform();
      platform.writeLocal('bk.refresh_token', 'current');
      platform.writeLocal(
        kPendingRevocationsKey,
        jsonEncode({'old': DateTime.now().millisecondsSinceEpoch}),
      );
      final container = _boot(provider, platform);

      expect(await container.read(authControllerProvider.future), isNotNull);
      await pumpEventQueue();

      expect(provider.redeemable, {'refresh-1'});
      expect(platform.readLocal('bk.refresh_token'), 'refresh-1');
      expect(platform.readLocal(kPendingRevocationsKey), isNull);
    });

    test('an expired or unreadable record is dropped, not kept', () async {
      final tooOld = DateTime.now()
          .subtract(kPendingRevocationMaxAge + const Duration(minutes: 1))
          .millisecondsSinceEpoch;
      for (final raw in [
        jsonEncode({'old': tooOld}),
        'not json',
      ]) {
        final provider = _FakeProvider()..online = false;
        final platform = FakeAuthPlatform();
        platform.writeLocal(kPendingRevocationsKey, raw);
        final container = _boot(provider, platform);
        await container.read(authControllerProvider.future);
        await pumpEventQueue();

        expect(platform.readLocal(kPendingRevocationsKey), isNull);
        expect(container.read(revocationPendingProvider), isFalse);
      }
    });
  });

  group('a tab revokes only tokens of another sign-in (#1008, NFR-SEC-1)', () {
    Future<ProviderContainer> otherTab(
      _FakeProvider provider,
      FakeAuthPlatform platform,
    ) async {
      final tab = _boot(provider, FakeAuthPlatform.tabOf(platform));
      await tab.read(authControllerProvider.future);
      await pumpEventQueue();
      return tab;
    }

    Future<void> signInAgain(
      _FakeProvider provider,
      FakeAuthPlatform platform,
    ) async {
      final tab = FakeAuthPlatform.tabOf(platform)
        ..currentUri = Uri.parse('https://app.example/?code=c&state=s');
      tab.writeSession('bk.oauth_state', 's');
      tab.writeSession('bk.pkce_verifier', 'v');
      await _boot(provider, tab).read(authControllerProvider.future);
      await pumpEventQueue();
    }

    Future<String?> renew(ProviderContainer tab) async {
      final token = await tab
          .read(authControllerProvider.notifier)
          .accessToken();
      await pumpEventQueue();
      return token;
    }

    List<String?> revoked(_FakeProvider provider) => [
      for (final request in provider.revocations) request.bodyFields['token'],
    ];

    _FakeProvider shortLived() => _FakeProvider()
      ..expiresIn = 1
      ..subject = 'user-a';

    test('not the one another tab renewed', () async {
      final provider = shortLived();
      final (tabA, platform) = await _signedIn(provider);
      final tabB = await otherTab(provider, platform);

      expect(await renew(tabA), isNotNull);
      expect(await renew(tabB), isNotNull);
      expect(await renew(tabA), isNotNull);

      expect(revoked(provider), isEmpty);
    });

    test('nor one stored before sign-ins were told apart', () async {
      final provider = shortLived()..redeemable.add('old');
      final platform = FakeAuthPlatform()
        ..writeLocal('bk.refresh_token', 'old')
        ..writeLocal('bk.id_token', _idFor('user-a'));
      final tabA = _boot(provider, platform);
      await tabA.read(authControllerProvider.future);
      await otherTab(provider, platform);

      expect(await renew(tabA), isNotNull);

      expect(revoked(provider), isEmpty);
    });

    test('but the one of an earlier sign-in, and never the new one', () async {
      final provider = shortLived();
      final (tabA, platform) = await _signedIn(provider);
      final tabB = await otherTab(provider, platform);
      await signInAgain(provider, platform);
      provider.revocations.clear();

      expect(await renew(tabA), isNotNull);
      expect(revoked(provider), ['refresh-1']);

      provider.revocations.clear();
      expect(await renew(tabB), isNotNull);
      expect(await renew(tabA), isNotNull);
      expect(revoked(provider), ['refresh-2']);
    });

    test('and the one a renewal brings after the same person has signed in '
        'again', () async {
      final provider = shortLived();
      final (tabA, platform) = await _signedIn(provider);
      final gate = provider.tokenGate = Completer<void>();
      final renewing = renew(tabA);
      await pumpEventQueue();
      provider.tokenGate = null;
      await signInAgain(provider, platform);

      gate.complete();
      expect(await renewing, isNotNull);

      // refresh-2 is what the renewal in flight brought back.
      expect(revoked(provider), contains('refresh-2'));
      expect(provider.redeemable, {platform.readLocal('bk.refresh_token')});
    });
  });

  group('two tabs refreshing at once (#916, NFR-SEC-1, FR-OF-1, D-7)', () {
    /// Two tabs signed in over one storage, both about to refresh.
    (AuthController, AuthController, FakeAuthPlatform) twoTabs(
      FakeAsync async,
      _FakeProvider provider, {
      bool lockApi = true,
    }) {
      provider
        ..subject = 'user-a'
        ..redeemable.add('old');
      final platform = FakeAuthPlatform();
      if (!lockApi) platform.locks = null;
      platform.writeLocal('bk.refresh_token', 'old');
      platform.writeLocal('bk.id_token', _idFor('user-a'));
      provider.online = false;
      final tabs = [_boot(provider, platform), _boot(provider, platform)];
      for (final tab in tabs) {
        tab.listen(authControllerProvider, (_, _) {});
      }
      async.elapse(const Duration(seconds: 1));
      provider.online = true;
      return (
        tabs[0].read(authControllerProvider.notifier),
        tabs[1].read(authControllerProvider.notifier),
        platform,
      );
    }

    /// Both call `accessToken()` while the provider's answer is on its way.
    List<String?> race(
      FakeAsync async,
      _FakeProvider provider,
      AuthController a,
      AuthController b, {
      Duration answerAfter = const Duration(seconds: 1),
    }) {
      final tokens = <String?>['pending', 'pending'];
      provider.tokenGate = Completer<void>();
      unawaited(a.accessToken().then((t) => tokens[0] = t));
      async.flushMicrotasks();
      unawaited(b.accessToken().then((t) => tokens[1] = t));
      async.elapse(answerAfter);
      provider.tokenGate!.complete();
      async.elapse(const Duration(seconds: 1));
      return tokens;
    }

    test('both stay signed in and no token is sent twice', () {
      fakeAsync((async) {
        final provider = _FakeProvider();
        final (a, b, platform) = twoTabs(async, provider);

        final tokens = race(async, provider, a, b);

        expect(tokens, ['access-1', 'access-2']);
        expect(provider.redeemed, ['old', 'refresh-1']);
        expect(platform.readLocal('bk.refresh_token'), 'refresh-2');
        expect(a.state.value, isNotNull);
        expect(b.state.value, isNotNull);
      });
    });

    test('a lock not free within 10s is a network failure: the session is kept '
        'and nothing is sent, also once the lock is free', () {
      fakeAsync((async) {
        final provider = _FakeProvider();
        final (a, b, platform) = twoTabs(async, provider);

        final tokens = race(
          async,
          provider,
          a,
          b,
          answerAfter: const Duration(seconds: 11),
        );

        // B's boot never reached the provider, so it has no token to fall
        // back on.
        expect(tokens, ['access-1', null]);
        expect(provider.redeemed, ['old']);
        expect(b.state.value, isNotNull);
        expect(platform.readLocal('bk.refresh_token'), 'refresh-1');
      });
    });

    test('a tab signed out while it waits for the lock ends signed out and '
        'sends nothing', () {
      fakeAsync((async) {
        final provider = _FakeProvider();
        final (a, b, platform) = twoTabs(async, provider);
        provider.tokenGate = Completer<void>();
        unawaited(a.accessToken());
        async.flushMicrotasks();
        String? token = 'pending';
        unawaited(b.accessToken().then((t) => token = t));
        async.flushMicrotasks();

        unawaited(a.logout());
        async.elapse(const Duration(seconds: 1));
        provider.tokenGate!.complete();
        async.elapse(const Duration(seconds: 1));

        expect(token, isNull);
        expect(b.state.value, isNull);
        expect(provider.redeemed, ['old']);
        expect(platform.readLocal('bk.refresh_token'), isNull);
        expect(provider.redeemable, isEmpty, reason: 'nothing left live');
      });
    });

    test('offline, with storage emptied by another tab, ends signed out', () {
      fakeAsync((async) {
        final provider = _FakeProvider();
        final (a, _, platform) = twoTabs(async, provider);
        platform
          ..removeLocal('bk.refresh_token')
          ..removeLocal('bk.id_token');
        provider.online = false;

        unawaited(a.accessToken());
        async.elapse(const Duration(seconds: 1));

        expect(a.state.value, isNull);
      });
    });

    test('a browser without the lock API behaves as before', () {
      fakeAsync((async) {
        final provider = _FakeProvider();
        final (a, b, _) = twoTabs(async, provider, lockApi: false);

        race(async, provider, a, b);

        expect(provider.redeemed.take(2), ['old', 'old']);
      });
    });

    test('in one tab, a second refresh while the first hangs for more than 30s '
        'is not sent, and the session is kept', () {
      fakeAsync((async) {
        final provider = _FakeProvider();
        final (a, _, platform) = twoTabs(async, provider);
        provider.tokenGate = Completer<void>();
        unawaited(a.accessToken());
        async.elapse(const Duration(seconds: 31));

        unawaited(a.accessToken());
        async.elapse(const Duration(seconds: 11));

        expect(provider.redeemed, ['old']);
        expect(a.state.value, isNotNull);
        expect(platform.readLocal('bk.refresh_token'), 'old');
      });
    });
  });

  // #982 (FR-OF-1, FR-TEN-2, NFR-SEC-1, D-38): two people, one browser. A's tab
  // must stop being A once B's tab has taken the storage and the database.
  group('another tab signs out or signs in as someone else (#982)', () {
    /// Tab A, signed in as user-a, and the browser's storage as tab B sees it.
    Future<(ProviderContainer, FakeAuthPlatform, _FakeProvider)> tabA() async {
      final provider = _FakeProvider()
        ..expiresIn = 3600
        ..subject = 'user-a';
      final (container, platform) = await _signedIn(provider);
      container.listen(authControllerProvider, (_, _) {});
      return (container, FakeAuthPlatform.tabOf(platform), provider);
    }

    Future<void> signInAs(
      _FakeProvider provider,
      FakeAuthPlatform tab,
      String subject,
    ) async {
      provider.subject = subject;
      tab.currentUri = Uri.parse('https://app.example/?code=c&state=s');
      tab.writeSession('bk.oauth_state', 's');
      tab.writeSession('bk.pkce_verifier', 'v');
      await _boot(provider, tab).read(authControllerProvider.future);
      await pumpEventQueue();
    }

    test('a sign-out there ends this tab\'s session', () async {
      final (a, tabB, provider) = await tabA();
      final b = _boot(provider, tabB);
      await b.read(authControllerProvider.future);

      await b.read(authControllerProvider.notifier).logout();
      await pumpEventQueue();

      expect(a.read(authControllerProvider).value, isNull);
    });

    test('a sign-in as someone else there ends it, and leaves their tokens '
        'alone', () async {
      final (a, tabB, provider) = await tabA();

      await signInAs(provider, tabB, 'user-b');

      expect(a.read(authControllerProvider).value, isNull);
      expect(tabB.readLocal('bk.refresh_token'), isNotNull);
    });

    test('the same user signing in again there changes nothing', () async {
      final (a, tabB, provider) = await tabA();

      await signInAs(provider, tabB, 'user-a');

      expect(a.read(authControllerProvider).value, isNotNull);
    });

    for (final (name, change) in [
      (
        'a sign-out',
        (FakeAuthPlatform tab) {
          tab
            ..removeLocal('bk.refresh_token')
            ..removeLocal('bk.id_token');
        },
      ),
      (
        'another user',
        (FakeAuthPlatform tab) {
          tab
            ..writeLocal('bk.id_token', _idFor('user-b'))
            ..writeLocal('bk.refresh_token', 'token-b');
        },
      ),
    ]) {
      test('offline and before the browser says so, sync gets no token after '
          '$name', () async {
        final (a, tabB, provider) = await tabA();
        final notifier = a.read(authControllerProvider.notifier);
        expect(await notifier.accessToken(), isNotNull);
        provider.online = false;

        change(tabB);

        expect(await notifier.accessToken(), isNull);
        expect(a.read(authControllerProvider).value, isNull);
      });
    }

    test('a session that never had a refresh token is not ended by a missing '
        'one', () async {
      final platform = FakeAuthPlatform(
        initialUri: Uri.parse('https://app.example/?code=c&state=s'),
      );
      platform.writeSession('bk.oauth_state', 's');
      platform.writeSession('bk.pkce_verifier', 'v');
      final container = ProviderContainer(
        overrides: [
          oidcIssuerProvider.overrideWith((ref) async => _issuer()),
          authControllerProvider.overrideWith(
            () => AuthController(
              platform: platform,
              authNetworkTimeout: _noDeadline,
              httpClient: MockClient(
                (request) async => http.Response(
                  jsonEncode({
                    'access_token': 'access',
                    'id_token': _idFor('user-a'),
                    'expires_in': 3600,
                    'token_type': 'Bearer',
                  }),
                  200,
                  headers: {'content-type': 'application/json'},
                  request: request,
                ),
              ),
            ),
          ),
        ],
      );
      addTearDown(container.dispose);
      await container.read(authControllerProvider.future);

      expect(
        await container.read(authControllerProvider.notifier).accessToken(),
        'access',
      );
    });

    // Other tabs compare users as soon as they hear of a write.
    test('the id token is stored before the refresh token', () async {
      final provider = _FakeProvider()..subject = 'user-a';
      final platform = _OrderedPlatform();
      platform.writeSession('bk.oauth_state', 's');
      platform.writeSession('bk.pkce_verifier', 'v');

      await _boot(provider, platform).read(authControllerProvider.future);

      expect(platform.written, ['bk.id_token', 'bk.refresh_token']);
    });
  });

  test('a token request that never returns is aborted after a minute, frees '
      'the lock and signs nobody out', () {
    fakeAsync((async) {
      final hanging = _HangingClient();
      final platform = FakeAuthPlatform();
      platform.writeLocal('bk.refresh_token', 'old');
      platform.writeLocal('bk.id_token', _idFor('user-a'));
      final container = ProviderContainer(
        overrides: [
          oidcIssuerProvider.overrideWith((ref) async => _issuer()),
          authControllerProvider.overrideWith(
            () => AuthController(platform: platform, httpClient: hanging),
          ),
        ],
      );
      addTearDown(container.dispose);
      container.listen(authControllerProvider, (_, _) {});
      async.elapse(const Duration(seconds: 59));
      expect(hanging.aborted, 0);

      async.elapse(const Duration(seconds: 2));

      expect(hanging.aborted, 1);
      expect(container.read(authControllerProvider).value, isNotNull);
      expect(platform.readLocal('bk.refresh_token'), 'old');
      var freed = false;
      unawaited(
        platform.withLock('bk.refresh', Duration.zero, () async {
          freed = true;
        }),
      );
      async.flushMicrotasks();
      expect(freed, isTrue);
    });
  });

  // A boot that gave up waiting must not carry on as a session the provider,
  // or another tab, has meanwhile ended: with no id token left, its store's
  // owner is unproven and it would be purged.
  test(
    'a boot that fails after the stored token is gone ends signed out',
    () async {
      final platform = FakeAuthPlatform();
      platform.writeLocal('bk.refresh_token', 'old');
      platform.writeLocal('bk.id_token', _idFor('user-a'));
      final container = ProviderContainer(
        overrides: [
          oidcIssuerProvider.overrideWith((ref) async => _issuer()),
          authControllerProvider.overrideWith(
            () => AuthController(
              platform: platform,
              authNetworkTimeout: _noDeadline,
              httpClient: MockClient((request) async {
                platform
                  ..removeLocal('bk.refresh_token')
                  ..removeLocal('bk.id_token');
                throw http.ClientException('dropped', request.url);
              }),
            ),
          ),
        ],
      );
      addTearDown(container.dispose);

      expect(await container.read(authControllerProvider.future), isNull);
    },
  );

  // The other tab's write has not been heard of yet: same storage, no event.
  for (final duringTheWipe in [false, true]) {
    test('signing out after another user took over '
        '${duringTheWipe ? 'during the wipe ' : ''}leaves their tokens'
        '${duringTheWipe ? '' : ', store'} and SSO session alone', () async {
      final provider = _FakeProvider()..subject = 'user-a';
      final platform = FakeAuthPlatform(
        initialUri: Uri.parse('https://app.example/?code=c&state=s'),
      );
      platform.writeSession('bk.oauth_state', 's');
      platform.writeSession('bk.pkce_verifier', 'v');
      final store = FakeLocalStoreEngine();
      final prefs = FakeLocalPrefs()..write(kProfileCacheKey, 'of-b');
      void takeOver() => platform
        ..writeLocal('bk.id_token', _idFor('user-b'))
        ..writeLocal('bk.refresh_token', 'token-b');
      final container = ProviderContainer(
        overrides: [
          oidcIssuerProvider.overrideWith((ref) => provider.discover()),
          authControllerProvider.overrideWith(
            () => AuthController(
              platform: platform,
              httpClient: provider.client,
              authNetworkTimeout: _noDeadline,
              localPrefs: prefs,
              clearLocalStore: () async {
                if (duringTheWipe) takeOver();
                return store;
              },
            ),
          ),
        ],
      );
      addTearDown(container.dispose);
      await container.read(authControllerProvider.future);
      if (!duringTheWipe) takeOver();

      await container.read(authControllerProvider.notifier).logout();
      await pumpEventQueue();

      expect(store.clearCalls, 0);
      expect(platform.readLocal('bk.refresh_token'), 'token-b');
      expect(prefs.read(kProfileCacheKey), 'of-b');
      expect(platform.assignedLocation, isNull);
      expect(container.read(authControllerProvider).value, isNull);
      expect(provider.redeemable, isEmpty, reason: 'its own token is revoked');
    });
  }
}
