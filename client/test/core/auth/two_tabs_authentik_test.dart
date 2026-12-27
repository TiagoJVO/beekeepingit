import 'package:beekeepingit_client/core/auth/auth_controller.dart';
import 'package:beekeepingit_client/core/auth/token_revocation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openid_client/openid_client.dart';

import 'auth_controller_test.dart'
    show FakeAuthPlatform, FakeLocalPrefs, FakeLocalStoreEngine;

/// A real authentik, started and seeded by infra/ci/authentik-two-tabs-test.sh.
const _issuer = String.fromEnvironment('AUTHENTIK_ISSUER');

ProviderContainer _open(FakeAuthPlatform tab) {
  final container = ProviderContainer(
    overrides: [
      oidcIssuerProvider.overrideWith(
        (ref) => Issuer.discover(Uri.parse(_issuer)),
      ),
      authControllerProvider.overrideWith(
        () => AuthController(
          platform: tab,
          clearLocalStore: () async => FakeLocalStoreEngine(),
          localPrefs: FakeLocalPrefs(),
          authNetworkTimeout: const Duration(seconds: 30),
          connectivityRestored: const Stream.empty(),
        ),
      ),
    ],
  );
  addTearDown(container.dispose);
  return container;
}

/// Waits until authentik has answered every revocation the tabs asked for.
Future<void> _revocationsDone(FakeAuthPlatform tab) async {
  await Future<void>.delayed(const Duration(milliseconds: 500));
  for (var i = 0; tab.readLocal(kPendingRevocationsKey) != null; i++) {
    expect(i, lessThan(100), reason: 'a revocation was never confirmed');
    await Future<void>.delayed(const Duration(milliseconds: 100));
  }
}

Future<ProviderContainer> _signIn(FakeAuthPlatform tab, String code) async {
  tab.currentUri = Uri.parse('https://app.example/?code=$code&state=s');
  tab.writeSession('bk.oauth_state', 's');
  tab.writeSession(
    'bk.pkce_verifier',
    'two-tabs-verifier-two-tabs-verifier-two-tabs',
  );
  final container = _open(tab);
  expect(await container.read(authControllerProvider.future), isNotNull);
  await _revocationsDone(tab);
  return container;
}

Future<void> _renews(ProviderContainer container, FakeAuthPlatform tab) async {
  final before = tab.readLocal('bk.refresh_token');
  final token = await container
      .read(authControllerProvider.notifier)
      .accessToken();
  await _revocationsDone(tab);
  expect(token, isNotNull);
  expect(tab.readLocal('bk.refresh_token'), isNot(before));
}

void main() {
  test(
    'two tabs of one sign-in go on renewing, and a new sign-in replaces it '
    '(#1008)',
    () async {
      final a = FakeAuthPlatform();
      final tabA = await _signIn(a, 'two-tabs-code-1');
      final b = FakeAuthPlatform.tabOf(a);
      final tabB = _open(b);
      expect(await tabB.read(authControllerProvider.future), isNotNull);

      await _renews(tabA, a); // notices tab B's renewal
      await _renews(tabB, b);
      await _renews(tabA, a);

      await _signIn(FakeAuthPlatform.tabOf(a), 'two-tabs-code-2');
      await _renews(tabA, a); // revokes the first sign-in's token
      await _renews(tabB, b);
    },
    skip: _issuer.isEmpty ? 'needs authentik-two-tabs-test.sh' : false,
    timeout: const Timeout(Duration(minutes: 1)),
  );
}
