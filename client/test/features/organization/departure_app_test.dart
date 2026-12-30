import 'package:beekeepingit_client/core/api/api_client.dart';
import 'package:beekeepingit_client/core/auth/auth_controller.dart';
import 'package:beekeepingit_client/core/storage/local_prefs.dart';
import 'package:beekeepingit_client/core/sync/powersync_service.dart';
import 'package:beekeepingit_client/core/sync/wipe_notice.dart';
import 'package:beekeepingit_client/features/organization/departure.dart';
import 'package:beekeepingit_client/features/organization/organization_repository.dart';
import 'package:beekeepingit_client/l10n/gen/app_localizations.dart';
import 'package:beekeepingit_client/shell/removed_changes_notice.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';

import '../../support/a11y_matchers.dart';
import '../../support/fake_local_prefs.dart';
import 'departure_harness.dart';

/// What `app.dart` adds for #506: the resume check and the wipe's notice.
void main() {
  test(
    'a departure drops the cache, and a late answer cannot restore it',
    () async {
      final server = FakeServer();
      final prefs = FakeLocalPrefs();
      final container = ProviderContainer(
        overrides: [
          isAuthenticatedProvider.overrideWithValue(true),
          authControllerProvider.overrideWith(_Auth.new),
          apiClientProvider.overrideWith(
            (ref) => ApiClient(ref, httpClient: MockClient(server.handle)),
          ),
          localPrefsProvider.overrideWithValue(prefs),
        ],
      );
      addTearDown(container.dispose);
      final repository = container.read(organizationRepositoryProvider);

      final late = repository.fetchMine();
      repository.forgetCache();
      await late;

      expect(prefs.read(kOrganizationCacheKey), isNull);
    },
  );

  testWidgets('the app asks for the organization again on resume', (
    tester,
  ) async {
    final server = FakeServer();
    final container = ProviderContainer(
      overrides: [
        isAuthenticatedProvider.overrideWithValue(true),
        authControllerProvider.overrideWith(_Auth.new),
        apiClientProvider.overrideWith(
          (ref) => ApiClient(ref, httpClient: MockClient(server.handle)),
        ),
        localPrefsProvider.overrideWithValue(FakeLocalPrefs()),
      ],
    );
    addTearDown(container.dispose);
    container.listen(organizationResumeCheckProvider, (_, _) {});
    container.listen(organizationProvider, (_, _) {});
    await container.read(organizationProvider.future);

    server.organization = null;
    tester.binding
      ..handleAppLifecycleStateChanged(AppLifecycleState.inactive)
      ..handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();

    expect(container.read(organizationProvider).value, isNull);
  });

  test('a sign-out takes the notice with it', () async {
    final prefs = FakeLocalPrefs();
    var signedIn = true;
    final container = ProviderContainer(
      overrides: [
        isAuthenticatedProvider.overrideWith((ref) => signedIn),
        localPrefsProvider.overrideWithValue(prefs),
      ],
    );
    addTearDown(container.dispose);
    container.listen(wipeNoticeProvider, (_, _) {});
    container.read(wipeNoticeProvider.notifier).report('org-1', 'A', 2);
    expect(container.read(wipeNoticeProvider), isNotNull);

    clearPerUserPrefs(prefs);
    signedIn = false;
    container.invalidate(isAuthenticatedProvider);
    await pumpEventQueue();

    expect(container.read(wipeNoticeProvider), isNull);
  });

  test('a storage that refuses writes does not fail the wipe', () async {
    final prefs = _FullPrefs();
    final container = ProviderContainer(
      overrides: [
        isAuthenticatedProvider.overrideWithValue(true),
        localPrefsProvider.overrideWithValue(prefs),
      ],
    );
    addTearDown(container.dispose);
    final notice = container.read(wipeNoticeProvider.notifier);

    notice.report('org-1', 'A', 2);

    // Said all the same, if only until a reload.
    expect(container.read(wipeNoticeProvider)?.count, 2);
  });

  for (final (locale, title, body) in [
    (
      const Locale('en', 'GB'),
      'You no longer belong to Melargil.',
      '2 unsent changes on this device were removed.',
    ),
    (
      const Locale('pt', 'PT'),
      'Já não pertence a Melargil.',
      '2 alterações por enviar neste dispositivo foram removidas.',
    ),
  ]) {
    testWidgets('the wipe notice covers the app until OK, $locale', (
      tester,
    ) async {
      useViewport(tester, size: const Size(360, 800));
      final prefs = FakeLocalPrefs();
      final container = ProviderContainer(
        overrides: [
          isAuthenticatedProvider.overrideWithValue(true),
          localPrefsProvider.overrideWithValue(prefs),
        ],
      );
      addTearDown(container.dispose);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            locale: locale,
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context)
                  .copyWith(textScaler: const TextScaler.linear(2)),
              child: RemovedChangesNotice(child: child!),
            ),
            home: const Scaffold(body: Text('the app')),
          ),
        ),
      );
      expect(find.byKey(const Key('removed-changes-ok')), findsNothing);

      container
          .read(wipeNoticeProvider.notifier)
          .report('org-1', 'Melargil', 2);
      await tester.pumpAndSettle();

      expect(find.text(title), findsOneWidget);
      expect(find.text(body), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.ensureVisible(find.byKey(const Key('removed-changes-ok')));
      expectMinTapTarget(tester, find.byKey(const Key('removed-changes-ok')));
      await tester.tap(find.byKey(const Key('removed-changes-ok')));
      await tester.pumpAndSettle();
      expect(find.text(title), findsNothing);
      expect(prefs.read(kRemovedChangesKey), isNull);
    });
  }
}

class _FullPrefs extends FakeLocalPrefs {
  @override
  void write(String key, String value) => throw Exception('quota');
}

class _Auth extends AuthController {
  @override
  Future<AuthSession?> build() async => null;

  @override
  Future<String?> accessToken() async => 'token';
}
