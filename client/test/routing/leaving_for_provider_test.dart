import 'dart:async';
import 'dart:convert';

import 'package:beekeepingit_client/app.dart';
import 'package:beekeepingit_client/core/auth/auth_controller.dart';
import 'package:beekeepingit_client/core/sync/local_store.dart';
import 'package:beekeepingit_client/features/organization/organization_repository.dart';
import 'package:beekeepingit_client/features/profile/profile_repository.dart';
import 'package:beekeepingit_client/routing/app_router.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openid_client/openid_client.dart';

import '../core/auth/auth_controller_test.dart'
    show FakeAuthPlatform, FakeLocalStoreEngine, fakeIssuer;

/// A wipe that lasts until the test says so.
class _SlowStore extends FakeLocalStoreEngine {
  final cleared = Completer<void>();

  @override
  Future<void> clear() => cleared.future;
}

class _NoProfile extends ProfileController {
  @override
  Future<Profile> build() => Future.error(Exception('not under test'));
}

class _NoOrganization extends OrganizationController {
  @override
  Future<Organization?> build() async => null;
}

/// Signed in by a real code exchange, so the real sign-out runs.
FakeAuthPlatform _signedInPlatform() =>
    FakeAuthPlatform(
        initialUri: Uri.parse('https://app.example/?code=c&state=s'),
      )
      ..writeSession('bk.oauth_state', 's')
      ..writeSession('bk.pkce_verifier', 'v');

http.Response _tokens(http.Request req) => http.Response(
  jsonEncode({
    'access_token': 'a',
    'refresh_token': 'r',
    'id_token': 'i',
    'expires_in': 300,
    'token_type': 'Bearer',
  }),
  200,
  headers: {'content-type': 'application/json'},
  request: req,
);

/// Pumps the whole app and records every location the router shows.
Future<(ProviderContainer, GoRouter, List<String>)> _pumpApp(
  WidgetTester tester,
  FakeAuthPlatform platform, {
  LocalStoreEngine? store,
  Future<Issuer> Function()? discover,
  Future<http.Response> Function(http.Request)? answer,
}) async {
  final client = MockClient(answer ?? (req) async => _tokens(req));
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        oidcIssuerProvider.overrideWith(
          (ref) => discover?.call() ?? Future.value(fakeIssuer()),
        ),
        authControllerProvider.overrideWith(
          () => AuthController(
            platform: platform,
            httpClient: client,
            clearLocalStore: () async => store ?? FakeLocalStoreEngine(),
          ),
        ),
        profileProvider.overrideWith(_NoProfile.new),
        organizationProvider.overrideWith(_NoOrganization.new),
      ],
      retry: (_, _) => null,
      child: const BeekeepingitApp(),
    ),
  );
  await tester.pump();
  await tester.pump();
  final container = ProviderScope.containerOf(
    tester.element(find.byType(BeekeepingitApp)),
  );
  final router = container.read(routerProvider);
  final shown = <String>[];
  router.routerDelegate.addListener(
    () => shown.add(router.routerDelegate.currentConfiguration.uri.path),
  );
  return (container, router, shown);
}

Future<void> _settle(WidgetTester tester) async {
  // Not pumpAndSettle: a progress indicator never settles.
  for (var i = 0; i < 30; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

void main() {
  testWidgets('shows "Signing out", never the sign-in page, until the browser '
      'is back (#1106)', (tester) async {
    final platform = _signedInPlatform();
    final (container, router, shown) = await _pumpApp(tester, platform);

    await container.read(authControllerProvider.notifier).logout();
    await _settle(tester);

    expect(platform.assignedLocation, contains('end-session'));
    expect(find.text('Signing out'), findsOneWidget);
    router.go('/apiaries');
    await _settle(tester);
    expect(find.text('Signing out'), findsOneWidget);
    expect(shown, isNot(contains('/login')));
    expect(find.byKey(const Key('login-button')), findsNothing);

    platform.restoredPages.add(null);
    await _settle(tester);

    expect(find.byKey(const Key('login-button')), findsOneWidget);
    expect(find.text('Signing out'), findsNothing);
  });

  testWidgets('is already there while the stored data is being cleared', (
    tester,
  ) async {
    final platform = _signedInPlatform();
    final store = _SlowStore();
    final (container, _, shown) = await _pumpApp(
      tester,
      platform,
      store: store,
    );

    final signedOut = container.read(authControllerProvider.notifier).logout();
    await _settle(tester);

    expect(find.text('Signing out'), findsOneWidget);
    expect(platform.assignedLocation, isNull);

    store.cleared.complete();
    await signedOut;
    await _settle(tester);
    expect(platform.assignedLocation, contains('end-session'));
    expect(shown, isNot(contains('/login')));
    // The bound's timer.
    await tester.pump(const Duration(seconds: 20));
    await _settle(tester);
    expect(find.byKey(const Key('login-button')), findsOneWidget);
  });

  testWidgets('gives way to the sign-in page when the provider cannot be '
      'found', (tester) async {
    final platform = _signedInPlatform();
    var offline = false;
    final (container, _, _) = await _pumpApp(
      tester,
      platform,
      discover: () async => offline ? throw Exception('offline') : fakeIssuer(),
    );
    offline = true;
    container.invalidate(oidcIssuerProvider);

    await container.read(authControllerProvider.notifier).logout();
    await _settle(tester);

    expect(platform.assignedLocation, isNull);
    expect(find.byKey(const Key('login-button')), findsOneWidget);
    expect(find.text('Signing out'), findsNothing);
  });

  // The callback of this tab's own sign-in, while its code is exchanged.
  group('while a returning code is exchanged', () {
    Future<void> pumpReturning(
      WidgetTester tester,
      Future<http.Response> Function(http.Request) answer,
    ) => _pumpApp(tester, _signedInPlatform(), answer: answer);

    testWidgets('shows "Signing you in", never the sign-in page', (
      tester,
    ) async {
      final answer = Completer<http.Response>();
      late http.Request exchange;
      await pumpReturning(tester, (req) {
        exchange = req;
        return answer.future;
      });
      expect(find.byKey(const Key('login-button')), findsNothing);
      await _settle(tester);

      expect(find.text('Signing you in'), findsOneWidget);
      expect(find.byKey(const Key('login-button')), findsNothing);

      answer.complete(_tokens(exchange));
      await _settle(tester);

      expect(find.text('Signing you in'), findsNothing);
      expect(find.byKey(const Key('login-button')), findsNothing);
    });

    testWidgets('gives way to the sign-in page with its error when the '
        'exchange fails', (tester) async {
      await pumpReturning(
        tester,
        (req) async => http.Response(
          '{"error":"invalid_grant"}',
          400,
          headers: {'content-type': 'application/json'},
          request: req,
        ),
      );
      await _settle(tester);

      expect(find.byKey(const Key('login-button')), findsOneWidget);
      expect(find.byKey(const Key('login-error-message')), findsOneWidget);
    });

    testWidgets('does not wait for ever for an answer', (tester) async {
      await pumpReturning(tester, (req) => Completer<http.Response>().future);
      await tester.pump(const Duration(seconds: 20));
      await _settle(tester);

      expect(find.byKey(const Key('login-button')), findsOneWidget);
      expect(find.byKey(const Key('login-error-message')), findsOneWidget);
    });

    testWidgets('is not shown by a start without a code', (tester) async {
      await _pumpApp(tester, FakeAuthPlatform());
      expect(find.text('Signing you in'), findsNothing);
      await _settle(tester);

      expect(find.text('Signing you in'), findsNothing);
      expect(find.byKey(const Key('login-button')), findsOneWidget);
    });
  });
}
