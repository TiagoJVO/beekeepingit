import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:beekeepingit_client/core/api/api_client.dart';
import 'package:beekeepingit_client/core/auth/auth_controller.dart';
import 'package:beekeepingit_client/core/platform/file_saver_platform.dart';
import 'package:beekeepingit_client/features/export/export_repository.dart';
import 'package:beekeepingit_client/features/export/export_screen.dart';
import 'package:beekeepingit_client/features/organization/organization_repository.dart';
import 'package:beekeepingit_client/features/sync/sync_rejected_repository.dart';
import 'package:beekeepingit_client/l10n/gen/app_localizations.dart';
import 'package:beekeepingit_client/shell/sync_status.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';

import '../../support/a11y_matchers.dart';
import 'export_fixtures.dart';

class _Auth extends AuthController {
  @override
  Future<AuthSession?> build() async => null;

  @override
  Future<String?> accessToken() async => 'token';
}

class _Organization extends OrganizationController {
  @override
  Future<Organization?> build() async => organization;
}

class _Saver implements FileSaverPlatform {
  bool cancel = false;
  final saved = <(String, Uint8List)>[];

  @override
  Future<bool> save(Uint8List bytes, String filename) async {
    saved.add((filename, bytes));
    return !cancel;
  }
}

http.Response _ok(http.Request request) => http.Response.bytes(
  utf8.encode(switch (request.url.path.split('/').reversed.elementAt(1)) {
    'apiaries' => apiariesBody,
    'activities' => activitiesBody,
    _ => journeysBody,
  }),
  200,
);

final _requests = <http.Request>[];
var _syncs = 0;

Future<_Saver> _pump(
  WidgetTester tester, {
  Future<http.Response> Function(http.Request)? answer,
  int unsent = 0,
  int refused = 0,
  Locale locale = const Locale('en', 'GB'),
  double textScale = 1,
}) async {
  _requests.clear();
  _syncs = 0;
  final saver = _Saver();
  final client = MockClient((request) {
    _requests.add(request);
    return answer?.call(request) ?? Future.value(_ok(request));
  });
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        authControllerProvider.overrideWith(_Auth.new),
        apiClientProvider.overrideWith(
          (ref) => ApiClient(ref, httpClient: client),
        ),
        organizationProvider.overrideWith(_Organization.new),
        fileSaverProvider.overrideWithValue(saver),
        exportUnsentCountProvider.overrideWith((ref) async => unsent),
        syncNeedsFixCountProvider.overrideWith((ref) => Stream.value(refused)),
        syncNowProvider.overrideWithValue(() async => _syncs++),
      ],
      child: MaterialApp(
        locale: locale,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: TextScaler.linear(textScale)),
          child: child!,
        ),
        home: const ExportScreen(),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return saver;
}

const _action = Key('export-action-button');

Future<void> _tapAction(WidgetTester tester) async {
  await tester.tap(find.byKey(_action));
  await tester.pumpAndSettle();
}

Iterable<String> _names(Uint8List zip) =>
    ZipDecoder().decodeBytes(zip).map((f) => f.name);

void main() {
  testWidgets('two taps: build, then save', (tester) async {
    final saver = await _pump(tester);
    expect(find.textContaining('who did each activity'), findsOneWidget);
    expect(find.text('Export'), findsOneWidget);

    await _tapAction(tester);
    expect(saver.saved, isEmpty);
    expect(find.text('Save file'), findsOneWidget);
    expect(find.textContaining('is ready'), findsOneWidget);
    expect(_requests.map((r) => r.url.path), [
      endsWith('/v1/activities/export'),
      endsWith('/v1/apiaries/export'),
      endsWith('/v1/journeys/export'),
    ]);
    expect(
      _requests.map((r) => r.headers['X-Expected-Organization']),
      everyElement('org-1'),
    );

    await _tapAction(tester);
    final (name, bytes) = saver.saved.single;
    expect(name, matches(r'^beekeepingit-export-\d{4}-\d\d-\d\d\.zip$'));
    expect(_names(bytes), contains('activities.csv'));
    expect(find.textContaining('Check that the file is there'), findsOneWidget);
  });

  testWidgets('choosing JSON drops the built file and builds JSON', (
    tester,
  ) async {
    final saver = await _pump(tester);
    await _tapAction(tester);
    await tester.ensureVisible(find.byKey(const Key('export-format-json')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('export-format-json')));
    await tester.pumpAndSettle();
    expect(find.text('Save file'), findsNothing);

    await _tapAction(tester);
    await _tapAction(tester);
    expect(_names(saver.saved.single.$2), contains('activities.json'));
  });

  testWidgets('a cancelled save says nothing about the file', (tester) async {
    final saver = await _pump(tester);
    saver.cancel = true;
    await _tapAction(tester);
    await _tapAction(tester);
    expect(find.textContaining('Check that the file is there'), findsNothing);
    expect(find.text('Save file'), findsOneWidget);
  });

  final failures =
      <String, (Future<http.Response> Function(http.Request), String)>{
        'one request fails': (
          (r) async => r.url.path.contains('journeys')
              ? http.Response('{"code":"internal.error"}', 500)
              : _ok(r),
          'The server had a problem',
        ),
        'no connection': (
          (r) async => throw http.ClientException('off'),
          'No connection to the server',
        ),
        'another organization': (
          (r) async => http.Response('{"code":"organization.mismatch"}', 409),
          'Your organisation changed',
        ),
        'a page in place of the data': (
          (r) async => http.Response('<html></html>', 200),
          'Could not export.',
        ),
      };
  for (final MapEntry(key: name, value: (answer, message))
      in failures.entries) {
    testWidgets('$name: no file', (tester) async {
      await _pump(tester, answer: answer);
      await _tapAction(tester);
      expect(find.textContaining(message), findsOneWidget);
      expectLiveRegion(tester, find.byKey(const Key('export-error')));
      expect(find.text('Save file'), findsNothing);
    });
  }

  testWidgets('a request that never answers gives up after a minute', (
    tester,
  ) async {
    await _pump(tester, answer: (_) => Completer<http.Response>().future);
    await tester.tap(find.byKey(_action));
    await tester.pump(const Duration(seconds: 59));
    expect(find.byKey(const Key('export-error')), findsNothing);
    await tester.pump(const Duration(seconds: 2));
    await tester.pumpAndSettle();
    expect(find.textContaining('No connection'), findsOneWidget);
  });

  testWidgets('leaving while it builds drops the result', (tester) async {
    final answer = Completer<void>();
    final saver = await _pump(
      tester,
      answer: (r) => answer.future.then((_) => _ok(r)),
    );
    await tester.tap(find.byKey(_action));
    await tester.pump();
    await tester.pumpWidget(const SizedBox());
    answer.complete();
    await tester.pumpAndSettle();
    expect(saver.saved, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('says what is not in the file yet, with the way out', (
    tester,
  ) async {
    await _pump(tester, unsent: 2, refused: 1);
    expect(find.textContaining('2 changes on this device'), findsOneWidget);
    expect(find.textContaining('1 change was rejected'), findsOneWidget);
    expect(find.byKey(const Key('export-needs-fix-button')), findsOneWidget);
    await tester.ensureVisible(find.byKey(const Key('export-sync-now-button')));
    await tester.tap(find.byKey(const Key('export-sync-now-button')));
    await tester.pumpAndSettle();
    expect(_syncs, 1);
  });

  testWidgets('says nothing about changes when all are sent', (tester) async {
    await _pump(tester);
    expect(find.byKey(const Key('export-sync-now-button')), findsNothing);
    expect(find.byKey(const Key('export-needs-fix-button')), findsNothing);
  });

  testWidgets('in Portuguese, with a Portuguese CSV', (tester) async {
    final saver = await _pump(tester, locale: const Locale('pt', 'PT'));
    expect(find.text('Exportar dados'), findsOneWidget);
    await _tapAction(tester);
    await _tapAction(tester);
    final file = ZipDecoder()
        .decodeBytes(saver.saved.single.$2)
        .findFile('apiaries.csv')!;
    expect(utf8.decode(file.content), contains('id;name;latitude'));
  });

  testWidgets('200% text on a phone: nothing overflows, all can be tapped', (
    tester,
  ) async {
    useViewport(tester);
    await _pump(tester, unsent: 2, refused: 1, textScale: 2);
    await _tapAction(tester);
    expect(tester.takeException(), isNull);
    for (final key in [
      _action,
      const Key('export-format-csv'),
      const Key('export-format-json'),
      const Key('export-sync-now-button'),
      const Key('export-back-button'),
    ]) {
      await tester.ensureVisible(find.byKey(key));
      expectMinTapTarget(tester, find.byKey(key));
    }
    expectHasSemanticsLabel(tester, const Key('export-format-csv'));
  });
}
