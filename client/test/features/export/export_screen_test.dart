import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:beekeepingit_client/core/api/api_client.dart';
import 'package:beekeepingit_client/core/auth/auth_controller.dart';
import 'package:beekeepingit_client/core/platform/file_saver_platform.dart';
import 'package:beekeepingit_client/core/storage/local_prefs.dart';
import 'package:beekeepingit_client/core/sync/powersync_service.dart';
import 'package:beekeepingit_client/core/widgets/field_action_button.dart';
import 'package:beekeepingit_client/features/export/export_repository.dart';
import 'package:beekeepingit_client/features/export/export_screen.dart';
import 'package:beekeepingit_client/features/organization/organization_repository.dart';
import 'package:beekeepingit_client/features/sync/sync_rejected_repository.dart';
import 'package:beekeepingit_client/l10n/gen/app_localizations.dart';
import 'package:beekeepingit_client/shell/sync_status.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart';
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

  void move() => state = AsyncData(_organizationJson(id: 'org-2'));
}

class _Prefs implements LocalPrefs {
  final values = <String, String>{};

  @override
  String? read(String key) => values[key];
  @override
  void write(String key, String value) => values[key] = value;
  @override
  void remove(String key) => values.remove(key);
}

Map<String, dynamic> _body({String id = 'org-1', String number = 'PT-1'}) => {
  'id': id,
  'name': organization.name,
  'registration_number': number,
  'role': 'user',
  'created_at': '2026-01-01T00:00:00Z',
  'updated_at': '2026-01-01T00:00:00Z',
};

Organization _organizationJson({required String id}) =>
    Organization.fromJson(_body(id: id));

http.Response _organizationAnswer({
  String id = 'org-1',
  String number = 'PT-1',
}) => http.Response(jsonEncode(_body(id: id, number: number)), 200);

class _Saver implements FileSaverPlatform {
  bool cancel = false;
  final saved = <(String, Uint8List)>[];

  @override
  Future<bool> save(Uint8List bytes, String filename) async {
    saved.add((filename, bytes));
    return !cancel;
  }
}

bool _isOrganization(http.Request request) =>
    request.url.path.endsWith('/organizations/me');

http.Response _ok(http.Request request) => _isOrganization(request)
    ? _organizationAnswer()
    : http.Response.bytes(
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
  LocalPrefs? prefs,
  List<Override>? counts,
  bool settle = true,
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
        localPrefsProvider.overrideWithValue(prefs ?? _Prefs()),
        ...counts ??
            [
              exportUnsentCountProvider.overrideWith((ref) async => unsent),
              syncNeedsFixCountProvider.overrideWith(
                (ref) => Stream.value(refused),
              ),
            ],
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
  // A spinner never settles.
  settle ? await tester.pumpAndSettle() : await tester.pump();
  return saver;
}

VoidCallback? _onExport(WidgetTester tester) =>
    tester.widget<PrimaryActionButton>(find.byKey(_action)).onPressed
        as VoidCallback?;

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
      endsWith('/v1/organizations/me'),
      endsWith('/v1/activities/export'),
      endsWith('/v1/apiaries/export'),
      endsWith('/v1/journeys/export'),
    ]);
    expect(
      _requests.skip(1).map((r) => r.headers['X-Expected-Organization']),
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
          (r) async =>
              _isOrganization(r) ? _ok(r) : http.Response('<html></html>', 200),
          'Could not export.',
        ),
        'the server names another organization': (
          (r) async =>
              _isOrganization(r) ? _organizationAnswer(id: 'org-2') : _ok(r),
          'Your organisation changed',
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

  testWidgets('the file has the registration number the server has now', (
    tester,
  ) async {
    final saver = await _pump(
      tester,
      answer: (r) async =>
          _isOrganization(r) ? _organizationAnswer(number: 'PT-NEW') : _ok(r),
    );
    await _tapAction(tester);
    await _tapAction(tester);
    final file = ZipDecoder()
        .decodeBytes(saver.saved.single.$2)
        .findFile('organization.csv')!;
    expect(utf8.decode(file.content), contains('PT-NEW'));
  });

  testWidgets('an organization from the offline cache is not exported', (
    tester,
  ) async {
    final prefs = _Prefs()..write(kOrganizationCacheKey, jsonEncode(_body()));
    await _pump(
      tester,
      prefs: prefs,
      answer: (r) async =>
          _isOrganization(r) ? throw http.ClientException('off') : _ok(r),
    );
    await _tapAction(tester);
    expect(find.textContaining('No connection'), findsOneWidget);
    expect(find.text('Save file'), findsNothing);
  });

  testWidgets('an organization that is never answered gives up', (
    tester,
  ) async {
    await _pump(
      tester,
      answer: (r) => _isOrganization(r)
          ? Completer<http.Response>().future
          : Future.value(_ok(r)),
    );
    await tester.tap(find.byKey(_action));
    await tester.pump(const Duration(seconds: 61));
    await tester.pumpAndSettle();
    expect(find.textContaining('No connection'), findsOneWidget);
  });

  _Organization controller(WidgetTester tester) =>
      ProviderScope.containerOf(tester.element(find.byType(ExportScreen)))
              .read(organizationProvider.notifier)
          as _Organization;

  testWidgets('moved while it builds: no file', (tester) async {
    final answer = Completer<void>();
    await _pump(
      tester,
      answer: (r) => r.url.path.contains('journeys')
          ? answer.future.then((_) => _ok(r))
          : Future.value(_ok(r)),
    );
    await tester.tap(find.byKey(_action));
    await tester.pump();
    controller(tester).move();
    answer.complete();
    await tester.pumpAndSettle();
    expect(find.textContaining('Your organisation changed'), findsOneWidget);
    // Back in the first one, there is still no file.
    expect(find.text('Save file'), findsNothing);
  });

  testWidgets('moved after it was built: the file is not offered', (
    tester,
  ) async {
    await _pump(tester);
    await _tapAction(tester);
    expect(find.text('Save file'), findsOneWidget);
    controller(tester).move();
    await tester.pumpAndSettle();
    expect(find.text('Save file'), findsNothing);
    expect(find.text('Export'), findsOneWidget);
  });

  testWidgets('no Sync now while the file is being built', (tester) async {
    final answer = Completer<void>();
    await _pump(
      tester,
      unsent: 1,
      answer: (r) => answer.future.then((_) => _ok(r)),
    );
    await tester.tap(find.byKey(_action));
    await tester.pump();
    final syncNow = find.byKey(const Key('export-sync-now-button'));
    await tester.ensureVisible(syncNow);
    await tester.tap(syncNow);
    await tester.pump();
    expect(_syncs, 0);
    answer.complete();
    await tester.pumpAndSettle();
  });

  // The warning about unsent changes would then say less than the file lacks.
  testWidgets('changes sent after the file was built drop it', (tester) async {
    var unsent = 2;
    late Ref counted;
    final saver = await _pump(
      tester,
      counts: [
        exportUnsentCountProvider.overrideWith((ref) async {
          counted = ref;
          return unsent;
        }),
        syncNeedsFixCountProvider.overrideWith((ref) => Stream.value(0)),
      ],
    );
    await _tapAction(tester);
    expect(find.text('Save file'), findsOneWidget);

    unsent = 0;
    counted.invalidateSelf();
    await tester.pumpAndSettle();

    expect(find.text('Save file'), findsNothing);
    expect(find.text('Export'), findsOneWidget);
    expect(saver.saved, isEmpty);
  });

  testWidgets('a count that takes too long is not "nothing waiting"', (
    tester,
  ) async {
    var reads = 0;
    await _pump(
      tester,
      counts: [
        exportUnsentCountProvider.overrideWith(
          (ref) async => reads++ == 0 ? 0 : await Completer<int>().future,
        ),
        syncNeedsFixCountProvider.overrideWith((ref) => Stream.value(0)),
      ],
    );
    await tester.tap(find.byKey(_action));
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(seconds: 1));
    }
    await tester.pumpAndSettle();

    expect(find.textContaining('Could not check for changes'), findsOneWidget);
  });

  testWidgets('a change sent while it builds: read again', (tester) async {
    var unsent = 1;
    await _pump(
      tester,
      counts: [
        exportUnsentCountProvider.overrideWith((ref) async => unsent),
        syncNeedsFixCountProvider.overrideWith((ref) => Stream.value(0)),
      ],
      answer: (r) async {
        if (r.url.path.endsWith('/journeys/export')) unsent = 0;
        return _ok(r);
      },
    );
    await _tapAction(tester);
    final reads = _requests.where((r) => r.url.path.endsWith('/export'));
    expect(reads, hasLength(6));
    expect(find.textContaining('is ready'), findsOneWidget);
  });

  const unchecked = 'Could not check for changes';

  testWidgets('no Export until the changes on the device are counted', (
    tester,
  ) async {
    await _pump(
      tester,
      counts: [
        exportUnsentCountProvider.overrideWith(
          (ref) => Completer<int>().future,
        ),
        syncNeedsFixCountProvider.overrideWith((ref) => Stream.value(0)),
      ],
    );
    expect(_onExport(tester), isNull);
    expect(find.textContaining(unchecked), findsNothing);
  });

  final broken = <String, List<Override>>{
    'unsent': [
      exportUnsentCountProvider.overrideWith(
        (ref) async => throw Exception('no queue'),
      ),
      syncNeedsFixCountProvider.overrideWith((ref) => Stream.value(0)),
    ],
    'rejected': [
      exportUnsentCountProvider.overrideWith((ref) async => 0),
      syncNeedsFixCountProvider.overrideWith(
        (ref) => Stream.error(Exception('no table')),
      ),
    ],
    'local store': [
      powerSyncProvider.overrideWith((ref) async => throw Exception('closed')),
    ],
  };
  for (final MapEntry(key: name, value: counts) in broken.entries) {
    testWidgets('$name cannot be read: says so, and still exports', (
      tester,
    ) async {
      await _pump(tester, counts: counts);
      expect(find.textContaining(unchecked), findsOneWidget);
      expect(_onExport(tester), isNotNull);
      // Riverpod's retries run out.
      await tester.pump(const Duration(minutes: 2));
      await tester.pumpAndSettle();
    });
  }

  testWidgets('says deleted apiaries and journeys are in the file', (
    tester,
  ) async {
    await _pump(tester);
    expect(
      find.textContaining('Deleted apiaries and journeys are included'),
      findsOneWidget,
    );
  });

  // What can be seen: the body ends above the pinned bar.
  Rect seen(WidgetTester tester) =>
      tester.getRect(find.byType(SingleChildScrollView));

  void expectSeen(WidgetTester tester, Finder finder) {
    final rect = tester.getRect(finder);
    expect(rect.top, greaterThanOrEqualTo(seen(tester).top));
    expect(rect.bottom, lessThanOrEqualTo(seen(tester).bottom));
  }

  for (final still in [false, true]) {
    testWidgets('200%: what happened is scrolled into view, still: $still', (
      tester,
    ) async {
      useViewport(tester);
      tester.platformDispatcher.accessibilityFeaturesTestValue =
          FakeAccessibilityFeatures(disableAnimations: still);
      addTearDown(
        tester.platformDispatcher.clearAccessibilityFeaturesTestValue,
      );
      var offline = true;
      await _pump(
        tester,
        unsent: 2,
        refused: 1,
        textScale: 2,
        answer: (r) async =>
            offline ? throw http.ClientException('off') : _ok(r),
      );
      await _tapAction(tester);
      expectSeen(tester, find.byKey(const Key('export-error')));
      offline = false;
      await _tapAction(tester);
      expectSeen(tester, find.textContaining('is ready'));
      await _tapAction(tester);
      expectSeen(tester, find.textContaining('Check that the file is there'));
    });
  }

  final warnings = <String, (int, int, List<Override>?, String)>{
    'not sent': (2, 0, null, 'not sent yet'),
    'rejected': (0, 1, null, 'was rejected'),
    'unchecked': (
      0,
      0,
      [
        exportUnsentCountProvider.overrideWith((ref) async => throw Error()),
        syncNeedsFixCountProvider.overrideWith((ref) => Stream.value(0)),
      ],
      'Could not check for changes',
    ),
  };
  for (final MapEntry(key: name, value: (unsent, refused, counts, text))
      in warnings.entries) {
    testWidgets('200%: the warning "$name" is seen without scrolling', (
      tester,
    ) async {
      useViewport(tester);
      await _pump(
        tester,
        unsent: unsent,
        refused: refused,
        counts: counts,
        textScale: 2,
      );
      final top = tester.getRect(find.textContaining(text)).top;
      expect(top, greaterThanOrEqualTo(seen(tester).top));
      // At least its first lines.
      expect(top, lessThan(seen(tester).bottom - 80));
    });
  }

  testWidgets('a store that never answers: says so after ten seconds', (
    tester,
  ) async {
    final count = Completer<int>();
    await _pump(
      tester,
      counts: [
        exportUnsentCountProvider.overrideWith((ref) => count.future),
        syncNeedsFixCountProvider.overrideWith((ref) => Stream.value(0)),
      ],
    );
    await tester.pump(const Duration(seconds: 9));
    expect(_onExport(tester), isNull);
    expect(find.textContaining(unchecked), findsNothing);
    await tester.pump(const Duration(seconds: 2));
    expect(find.textContaining(unchecked), findsOneWidget);
    expect(_onExport(tester), isNotNull);

    count.complete(2);
    await tester.pumpAndSettle();
    expect(find.textContaining(unchecked), findsNothing);
    expect(find.textContaining('2 changes on this device'), findsOneWidget);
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
