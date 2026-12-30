import 'dart:async';
import 'dart:convert';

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
import 'package:http/http.dart' as http;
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

  group('an answer asked for before a departure', () {
    late FakeServer server;
    late FakeLocalPrefs prefs;
    late ProviderContainer container;
    Completer<http.Response>? held;

    setUp(() {
      server = FakeServer();
      prefs = FakeLocalPrefs();
      held = null;
      final client = MockClient((request) {
        final answer = held;
        if (answer != null && request.url.path.endsWith('/organizations/me')) {
          held = null;
          return answer.future;
        }
        return server.handle(request);
      });
      container = ProviderContainer(
        overrides: [
          isAuthenticatedProvider.overrideWithValue(true),
          authControllerProvider.overrideWith(_Auth.new),
          apiClientProvider.overrideWith(
            (ref) => ApiClient(ref, httpClient: client),
          ),
          localPrefsProvider.overrideWithValue(prefs),
        ],
      );
      addTearDown(container.dispose);
    });

    http.Response old() =>
        http.Response(jsonEncode(organizationBody('org-1', 'Melargil')), 200);

    /// Asks with [ask], leaves while the answer is out, then lets it arrive.
    Future<void> leaveWhile(Future<void> Function() ask) async {
      final answer = held = Completer<http.Response>();
      final asked = ask();
      await pumpEventQueue();
      container.read(organizationProvider.notifier).adopt(null);
      answer.complete(old());
      await asked;
      await pumpEventQueue();
      expect(container.read(organizationProvider).value, isNull);
    }

    test('does not undo it from the first load', () async {
      await leaveWhile(() async {
        container.listen(organizationProvider, (_, _) {});
        await pumpEventQueue();
      });
    });

    test('nor from confirm()', () async {
      container.listen(organizationProvider, (_, _) {});
      await container.read(organizationProvider.future);
      await leaveWhile(
        () => container.read(organizationProvider.notifier).confirm(),
      );
    });

    test('nor from refresh()', () async {
      container.listen(organizationProvider, (_, _) {});
      await container.read(organizationProvider.future);
      await leaveWhile(
        () => container.read(organizationProvider.notifier).refresh(),
      );
    });

    test('nor, after a switch, puts the old one back in the cache', () async {
      server.invitations = [('inv-1', 'Serra')];
      final repository = container.read(organizationRepositoryProvider);
      final answer = held = Completer<http.Response>();
      final late = repository.fetchMine();
      await pumpEventQueue();
      await repository.accept('inv-1');
      answer.complete(old());
      await late;
      expect(prefs.read(kOrganizationCacheKey), contains('Serra'));
    });
  });

  test('OK takes the notice down though the storage refuses', () {
    final container = ProviderContainer(
      overrides: [
        isAuthenticatedProvider.overrideWithValue(true),
        localPrefsProvider.overrideWithValue(_FullPrefs()),
      ],
    );
    addTearDown(container.dispose);
    container.read(wipeNoticeProvider.notifier)
      ..report('org-1', 'A', 2)
      ..dismiss();
    expect(container.read(wipeNoticeProvider), isNull);
  });

  test(
    'a session that ended by itself keeps its notice from the next person',
    () async {
      final prefs = FakeLocalPrefs();
      final auth = _Sessions();
      final container = ProviderContainer(
        overrides: [
          authControllerProvider.overrideWith(() => auth),
          localPrefsProvider.overrideWithValue(prefs),
        ],
      );
      addTearDown(container.dispose);
      container.listen(wipeNoticeProvider, (_, _) {});
      // Else the boot's "no session" lands after the first sign-in.
      await container.read(authControllerProvider.future);
      auth.become('a');
      await pumpEventQueue();
      prefs.write(kLocalStoreSubjectKey, 'a');
      container.read(wipeNoticeProvider.notifier).report('org-1', 'A', 2);
      expect(container.read(wipeNoticeProvider)?.count, 2);

      // No sign-out: nothing per user is cleared.
      auth.become(null);
      await pumpEventQueue();
      expect(container.read(wipeNoticeProvider), isNull);
      auth.become('b');
      await pumpEventQueue();
      expect(container.read(wipeNoticeProvider), isNull);

      auth.become('a');
      await pumpEventQueue();
      expect(container.read(wipeNoticeProvider)?.count, 2);
    },
  );

  for (final (locale, title, body, unknown) in [
    (
      const Locale('en', 'GB'),
      'You no longer belong to Melargil.',
      '2 unsent changes on this device were removed.',
      'Unsent changes on this device may have been removed.',
    ),
    (
      const Locale('pt', 'PT'),
      'Já não pertence a Melargil.',
      '2 alterações por enviar neste dispositivo foram removidas.',
      'Podem ter sido removidas alterações por enviar neste dispositivo.',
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

      container
          .read(wipeNoticeProvider.notifier)
          .report('org-1', 'Melargil', null);
      await tester.pumpAndSettle();
      expect(find.text(unknown), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }
}

class _FullPrefs extends FakeLocalPrefs {
  @override
  void write(String key, String value) => throw Exception('quota');
}

String _idToken(String subject) {
  String part(Map<String, dynamic> json) =>
      base64Url.encode(utf8.encode(jsonEncode(json))).replaceAll('=', '');
  return '${part({'alg': 'none'})}.${part({'sub': subject})}.x';
}

class _Sessions extends AuthController {
  @override
  Future<AuthSession?> build() async => null;

  void become(String? subject) => state = AsyncData(
    subject == null
        ? null
        : AuthSession(
            accessToken: 'token',
            refreshToken: 'refresh',
            idToken: _idToken(subject),
            expiresAt: DateTime.utc(2100),
          ),
  );
}

class _Auth extends AuthController {
  @override
  Future<AuthSession?> build() async => null;

  @override
  Future<String?> accessToken() async => 'token';
}
