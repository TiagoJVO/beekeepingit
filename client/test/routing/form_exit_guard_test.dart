import 'dart:async';

import 'package:beekeepingit_client/app.dart';
import 'package:beekeepingit_client/core/auth/auth_controller.dart';
import 'package:beekeepingit_client/core/geo/device_location.dart';
import 'package:beekeepingit_client/core/sync/local_store.dart';
import 'package:beekeepingit_client/core/widgets/unsaved_changes.dart';
import 'package:beekeepingit_client/features/activities/activities_repository.dart';
import 'package:beekeepingit_client/features/apiaries/apiaries_repository.dart';
import 'package:beekeepingit_client/features/journeys/journeys_repository.dart';
import 'package:beekeepingit_client/features/members/members_repository.dart';
import 'package:beekeepingit_client/features/organization/organization_repository.dart';
import 'package:beekeepingit_client/features/profile/profile_repository.dart';
import 'package:beekeepingit_client/features/stock_declarations/stock_declarations_repository.dart';
import 'package:beekeepingit_client/features/sync/sync_rejected_repository.dart';
import 'package:beekeepingit_client/features/todos/todos_repository.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../widget_test.dart' show FakeDeviceLocationService;

/// #968 (FR-UX-1, FR-UX-2, FR-OF-1): unsaved edits in any form are not dropped
/// however it is left. Run against the live `routerProvider`.
class _Store implements LocalStoreEngine {
  _Store({this.records = false});

  /// Whether a read by id finds a record, different for each id.
  final bool records;

  /// Stands for the record changing by sync.
  int revision = 0;

  /// Holds every write until completed.
  Completer<void>? gate;

  /// Holds the activities store from opening until completed.
  Completer<void>? openGate;

  /// Holds every read by id until completed.
  Completer<void>? readGate;

  /// The journey every record read by id is attached to.
  String? journeyId;

  int writes = 0;

  @override
  Stream<List<Map<String, Object?>>> watch(
    String sql, [
    List<Object?> args = const [],
  ]) => Stream.value(const []);
  @override
  Future<Map<String, Object?>?> getOptional(
    String sql, [
    List<Object?> args = const [],
  ]) async {
    await readGate?.future;
    if (!records) return null;
    final id = '${args.first}';
    final suffix = revision == 0 ? '' : ' v$revision';
    return {
      'id': id,
      'organization_id': 'org-1',
      'name': 'Record $id$suffix',
      'title': 'Record $id$suffix',
      'priority': 'medium',
      'status': 'open',
      'main_activity_type': 'harvest',
      'type': 'harvest',
      'apiary_id': 'a1',
      'occurred_at': '2026-01-01',
      'attributes':
          '{"honey_supers": '
          '${(id.endsWith('1') ? 11 : 22) + revision * 100}}',
      'location_lon': -8.6,
      'location_lat': 41.1,
      'hive_count': 0,
      'journey_id': journeyId,
    };
  }

  /// Only the journey form's apiaries are read this way.
  @override
  Future<List<Map<String, Object?>>> getAll(
    String sql, [
    List<Object?> args = const [],
  ]) async => [
    if (records) {'id': 'p1', 'apiary_id': 'a1'},
  ];
  @override
  Future<void> execute(String sql, [List<Object?> args = const []]) async {
    writes++;
    await gate?.future;
  }

  @override
  Future<void> clear() async {}
}

final _date = DateTime.utc(2026, 1, 1);

Profile _profile(String name) => Profile(
  id: 'u1',
  name: name,
  email: 'ana@example.com',
  locale: 'en',
  profileComplete: true,
  createdAt: _date,
  updatedAt: _date,
);

class _Profile extends ProfileController {
  bool failSave = false;

  /// Holds a save until completed.
  Completer<void>? gate;

  @override
  Future<Profile> build() async => _profile('Ana');

  @override
  Future<void> submit({String? name, String? email, String? locale}) async {
    await gate?.future;
    if (failSave) throw Exception('offline');
    state = AsyncData(_profile(name!));
  }
}

class _Organization extends OrganizationController {
  @override
  Future<Organization?> build() async => Organization(
    id: 'org-1',
    name: 'Apiário',
    address: '',
    createdBy: 'u1',
    role: 'admin',
    createdAt: _date,
    updatedAt: _date,
  );

  void loseMembership() => state = const AsyncData(null);

  /// A refresh that fails with no signal keeps the last answer.
  void failRefresh() => state =
      const AsyncError<Organization?>('offline', StackTrace.empty)
      // ignore: invalid_use_of_internal_member
      .copyWithPrevious(state);
}

class _SignedIn extends Notifier<bool> {
  @override
  bool build() => true;

  void set(bool value) => state = value;
}

final _signedIn = NotifierProvider<_SignedIn, bool>(_SignedIn.new);

class _Form {
  const _Form(
    this.name,
    this.location, {
    required this.field,
    required this.value,
    this.solo = false,
    this.save,
  });

  final String name;
  final String location;
  final Key field;
  final String value;

  /// One apiary, so `/activities/new` shows the form itself.
  final bool solo;
  final Key? save;

  bool get inShell => location != '/account';
}

const _apiaryName = Key('apiary-name-field');
const _honeySupers = Key('activity-honey-supers-field');
const _journeyName = Key('journey-name-field');
const _todoTitle = Key('todo-title-field');
const _accountName = Key('account-name-field');
const _apiarySave = Key('apiary-save-button');
const _activitySave = Key('activity-save-button');
const _todoSave = Key('todo-save-button');
const _accountSave = Key('account-save-button');

const _newApiary = _Form(
  'new apiary',
  '/apiaries/new',
  field: _apiaryName,
  value: 'Serra Nova',
  save: _apiarySave,
);
const _account = _Form(
  'account',
  '/account',
  field: _accountName,
  value: 'Rui',
  save: _accountSave,
);

const _forms = [
  _newApiary,
  _Form(
    'edit apiary',
    '/apiaries/a1/edit',
    field: _apiaryName,
    value: 'Serra Nova',
  ),
  _Form(
    'new activity',
    '/apiaries/a1/activities/new',
    field: _honeySupers,
    value: '3',
    save: _activitySave,
  ),
  _Form(
    'edit activity',
    '/apiaries/a1/activities/x1/edit',
    field: _honeySupers,
    value: '3',
  ),
  _Form(
    'new activity, only apiary',
    '/activities/new',
    field: _honeySupers,
    value: '3',
    solo: true,
    save: _activitySave,
  ),
  _Form(
    'new activity, picked apiary',
    '/activities/new/a1',
    field: _honeySupers,
    value: '3',
    save: _activitySave,
  ),
  _Form('new journey', '/journeys/new', field: _journeyName, value: 'Spring'),
  _Form(
    'edit journey',
    '/journeys/j1/edit',
    field: _journeyName,
    value: 'Spring',
  ),
  _Form(
    'new todo',
    '/todos/new',
    field: _todoTitle,
    value: 'Feed',
    save: _todoSave,
  ),
  _Form('edit todo', '/todos/t1/edit', field: _todoTitle, value: 'Feed'),
  _account,
];

const _dialog = Key('discard-changes-dialog');
const _keep = Key('discard-changes-cancel');
const _discard = Key('discard-changes-confirm');

GoRouter _router(WidgetTester tester) =>
    GoRouter.of(tester.element(find.byType(Navigator).first));

String _location(WidgetTester tester) =>
    _router(tester).routerDelegate.currentConfiguration.uri.toString();

ProviderContainer _container(WidgetTester tester) =>
    ProviderScope.containerOf(tester.element(find.byType(BeekeepingitApp)));

Future<({_Organization organization, _Profile profile})> _open(
  WidgetTester tester,
  _Form form, {
  _Store? store,
  DeviceLocationService location = const FakeDeviceLocationService(
    DeviceLocationAvailable(lon: -8.6, lat: 41.1),
  ),
}) async {
  // An edit form only renders when its record is found (#1077).
  final controllers = await _start(
    tester,
    form.location,
    store: store ?? _Store(records: form.location.endsWith('/edit')),
    solo: form.solo,
    location: location,
  );
  expect(find.byKey(form.field), findsOneWidget);
  return controllers;
}

Future<({_Organization organization, _Profile profile})> _start(
  WidgetTester tester,
  String route, {
  _Store? store,
  bool solo = false,
  List<Override> overrides = const [],
  DeviceLocationService location = const FakeDeviceLocationService(
    DeviceLocationAvailable(lon: -8.6, lat: 41.1),
  ),
}) async {
  tester.view.physicalSize = const Size(800, 2000);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);

  final local = store ?? _Store();
  final organization = _Organization();
  final profile = _Profile();
  final apiaries = [
    const Apiary(id: 'a1', name: 'Serra Norte', hiveCount: 3),
    if (!solo) const Apiary(id: 'a2', name: 'Vale Sul', hiveCount: 5),
  ];
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        isAuthenticatedProvider.overrideWith((ref) => ref.watch(_signedIn)),
        deviceLocationServiceProvider.overrideWithValue(location),
        profileProvider.overrideWith(() => profile),
        organizationProvider.overrideWith(() => organization),
        apiariesStreamProvider.overrideWith((ref) => Stream.value(apiaries)),
        apiaryByIdProvider.overrideWith(
          (ref, id) =>
              Stream.value(apiaries.where((a) => a.id == id).firstOrNull),
        ),
        todosStreamProvider.overrideWith((ref) => Stream.value(const <Todo>[])),
        journeysStreamProvider.overrideWith(
          (ref) => Stream.value(const <Journey>[]),
        ),
        activitiesStreamProvider.overrideWith(
          (ref) => Stream.value(const <Activity>[]),
        ),
        activitiesByApiaryProvider.overrideWith(
          (ref, id) => Stream.value(const <Activity>[]),
        ),
        apiariesRepositoryProvider.overrideWith(
          (ref) async => ApiariesRepository(local),
        ),
        activitiesRepositoryProvider.overrideWith((ref) async {
          await local.openGate?.future;
          return ActivitiesRepository(local);
        }),
        journeysRepositoryProvider.overrideWith(
          (ref) async => JourneysRepository(local),
        ),
        todosRepositoryProvider.overrideWith(
          (ref) async => TodosRepository(local),
        ),
        memberNamesProvider.overrideWith(
          (ref) async => const <String, String>{},
        ),
        ...overrides,
      ],
      child: const BeekeepingitApp(),
    ),
  );
  await tester.pumpAndSettle();
  _router(tester).go(route);
  await tester.pumpAndSettle();
  return (organization: organization, profile: profile);
}

Future<void> _edit(WidgetTester tester, _Form form) async {
  await tester.enterText(find.byKey(form.field), form.value);
  await tester.pumpAndSettle();
}

Future<void> _browserBack(WidgetTester tester) =>
    tester.binding.defaultBinaryMessenger.handlePlatformMessage(
      SystemChannels.navigation.name,
      SystemChannels.navigation.codec.encodeMethodCall(
        const MethodCall('pushRouteInformation', <String, Object?>{
          'location': '/home',
          'state': null,
        }),
      ),
      (_) {},
    );

Future<void> _switchToHome(WidgetTester tester) async {
  await tester.tap(find.byKey(const Key('shell-tab-home')));
  await tester.pumpAndSettle();
}

Future<void> _frames(WidgetTester tester) async {
  for (var i = 0; i < 5; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

/// An edit form, for records `1` and `2` of one kind.
class _Record {
  const _Record(this.kind, this.location, this.field, this.shown, this.changed);

  /// Record `1` once it has changed.
  final String changed;

  final String kind;
  final String Function(String n) location;
  final Key field;
  final String Function(String n) shown;

  _Form form(String n) =>
      _Form(kind, location(n), field: field, value: n == '1' ? '7' : '8');
}

final _records = [
  _Record(
    'apiary',
    (n) => '/apiaries/a$n/edit',
    _apiaryName,
    (n) => 'Record a$n',
    'Record a1 v1',
  ),
  _Record(
    'activity',
    (n) => '/apiaries/a1/activities/x$n/edit',
    _honeySupers,
    (n) => '$n$n',
    '111',
  ),
  _Record(
    'journey',
    (n) => '/journeys/j$n/edit',
    _journeyName,
    (n) => 'Record j$n',
    'Record j1 v1',
  ),
  _Record(
    'todo',
    (n) => '/todos/t$n/edit',
    _todoTitle,
    (n) => 'Record t$n',
    'Record t1 v1',
  ),
];

/// A position that arrives when the test says so.
class _SlowLocation implements DeviceLocationService {
  final answer = Completer<DeviceLocation>();

  @override
  Future<DeviceLocation> current() => answer.future;
}

typedef _Exit = Future<void> Function(WidgetTester tester);

Map<String, _Exit> _exits(_Form form) => {
  'the back button': (tester) => tester.tap(
    find.byKey(Key(form.inShell ? 'shell-back-button' : 'account-back-button')),
  ),
  'the OS back gesture': (tester) => tester.binding.handlePopRoute(),
  'browser back': _browserBack,
  'direct navigation': (tester) async => _router(tester).go('/journeys'),
  if (form.inShell) ...{
    'a tab': (tester) => tester.tap(find.byKey(const Key('shell-tab-home'))),
    'the header account link': (tester) =>
        tester.tap(find.byKey(const Key('shell-account-button'))),
    'the header sync link': (tester) =>
        tester.tap(find.byKey(const Key('shell-sync-pill'))),
  },
};

void main() {
  for (final form in _forms) {
    group(form.name, () {
      for (final MapEntry(key: exit, value: leave) in _exits(form).entries) {
        testWidgets('$exit: asks once, Keep then Discard', (tester) async {
          await _open(tester, form);
          await _edit(tester, form);

          await leave(tester);
          await tester.pumpAndSettle();
          expect(find.byKey(_dialog), findsOneWidget);

          await tester.tap(find.byKey(_keep));
          await tester.pumpAndSettle();
          expect(find.byKey(_dialog), findsNothing);
          expect(_location(tester), form.location);
          expect(find.text(form.value), findsOneWidget);

          await leave(tester);
          await tester.pumpAndSettle();
          expect(find.byKey(_dialog), findsOneWidget);

          await tester.tap(find.byKey(_discard));
          await tester.pumpAndSettle();
          expect(find.byKey(_dialog), findsNothing);
          expect(find.byKey(form.field), findsNothing);
        });

        testWidgets('$exit: an untouched form leaves without asking', (
          tester,
        ) async {
          await _open(tester, form);

          await leave(tester);
          await tester.pumpAndSettle();
          expect(find.byKey(_dialog), findsNothing);
          // The system Back on Account leaves the app itself.
          final leavesApp = !form.inShell && exit == 'the OS back gesture';
          expect(find.byKey(form.field), findsNWidgets(leavesApp ? 1 : 0));
        });
      }

      testWidgets('signing out is not blocked', (tester) async {
        await _open(tester, form);
        await _edit(tester, form);

        _container(tester).read(_signedIn.notifier).set(false);
        await tester.pumpAndSettle();

        expect(find.byKey(_dialog), findsNothing);
        expect(_location(tester), '/login');
        expect(tester.takeException(), isNull);
      });

      testWidgets('losing the session with the prompt open is not blocked, and '
          'the next form still asks', (tester) async {
        await _open(tester, form);
        await _edit(tester, form);
        await _browserBack(tester);
        await tester.pumpAndSettle();

        _container(tester).read(_signedIn.notifier).set(false);
        await tester.pumpAndSettle();
        expect(find.byKey(_dialog), findsNothing);
        expect(_location(tester), '/login');

        _container(tester).read(_signedIn.notifier).set(true);
        await tester.pumpAndSettle();
        _router(tester).go(_newApiary.location);
        await tester.pumpAndSettle();
        await tester.enterText(find.byKey(_apiaryName), 'Outra');
        await tester.pumpAndSettle();
        await _browserBack(tester);
        await tester.pumpAndSettle();
        expect(find.byKey(_dialog), findsOneWidget);
        expect(tester.takeException(), isNull);
      });

      testWidgets('losing the organization is not blocked', (tester) async {
        final controllers = await _open(tester, form);
        await _edit(tester, form);

        controllers.organization.loseMembership();
        await tester.pumpAndSettle();

        expect(find.byKey(_dialog), findsNothing);
        expect(_location(tester), '/organization/new');
        expect(tester.takeException(), isNull);
      });

      if (form.inShell) {
        testWidgets('reopened after Discard, it is fresh and guarded', (
          tester,
        ) async {
          await _open(tester, form);
          await _edit(tester, form);
          await _switchToHome(tester);
          await tester.tap(find.byKey(_discard));
          await tester.pumpAndSettle();

          _router(tester).go(form.location);
          await tester.pumpAndSettle();
          expect(find.text(form.value), findsNothing);

          await _edit(tester, form);
          await tester.tap(find.byKey(const Key('shell-back-button')));
          await tester.pumpAndSettle();
          expect(find.byKey(_dialog), findsOneWidget);
        });
      }

      if (form.save != null) {
        testWidgets('a saved form never asks', (tester) async {
          await _open(tester, form);
          await _edit(tester, form);

          if (form == _newApiary) {
            // A new apiary cannot be saved without a location.
            await tester.tap(find.byKey(const Key('apiary-toggle-map-button')));
            await tester.pumpAndSettle();
            await tester.tap(
              find.byKey(const Key('apiary-use-current-location-button')),
            );
            await tester.pumpAndSettle();
          }
          await tester.tap(find.byKey(form.save!));
          await tester.pumpAndSettle();
          expect(find.byKey(_dialog), findsNothing);
          if (form.inShell) {
            expect(find.byKey(form.field), findsNothing);
          } else {
            await _browserBack(tester);
            await tester.pumpAndSettle();
            expect(find.byKey(_dialog), findsNothing);
            expect(_location(tester), '/home');
          }
        });
      }
    });
  }

  testWidgets('browser back over an open prompt closes it and stays', (
    tester,
  ) async {
    await _open(tester, _newApiary);
    await _edit(tester, _newApiary);

    await tester.tap(find.byKey(const Key('shell-back-button')));
    await tester.pumpAndSettle();
    await _browserBack(tester);
    await tester.pumpAndSettle();

    expect(find.byKey(_dialog), findsNothing);
    expect(_location(tester), _newApiary.location);
    expect(find.text(_newApiary.value), findsOneWidget);

    await _browserBack(tester);
    await tester.pumpAndSettle();
    expect(find.byKey(_dialog), findsOneWidget);
  });

  testWidgets('a refresh while the prompt is open leaves it open', (
    tester,
  ) async {
    final controllers = await _open(tester, _newApiary);
    await _edit(tester, _newApiary);
    await _browserBack(tester);
    await tester.pumpAndSettle();

    controllers.organization.failRefresh();
    await tester.pumpAndSettle();

    expect(find.byKey(_dialog), findsOneWidget);
    await tester.tap(find.byKey(_keep));
    await tester.pumpAndSettle();
    expect(find.text(_newApiary.value), findsOneWidget);
  });

  testWidgets('a failed refresh with no signal keeps the form guarded', (
    tester,
  ) async {
    final controllers = await _open(tester, _newApiary);
    await _edit(tester, _newApiary);

    controllers.organization.failRefresh();
    await tester.pumpAndSettle();
    await _browserBack(tester);
    await tester.pumpAndSettle();

    expect(find.byKey(_dialog), findsOneWidget);
  });

  testWidgets('account: a failed save leaves the edit guarded', (tester) async {
    final controllers = await _open(tester, _account);
    controllers.profile.failSave = true;
    await _edit(tester, _account);
    await tester.tap(find.byKey(_accountSave));
    await tester.pumpAndSettle();

    await _browserBack(tester);
    await tester.pumpAndSettle();

    expect(find.byKey(_dialog), findsOneWidget);
  });

  testWidgets('account: changing only the language is guarded', (tester) async {
    await _open(tester, _account);
    await tester.tap(find.byKey(const Key('account-locale-field')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Português').last);
    await tester.pumpAndSettle();

    await _browserBack(tester);
    await tester.pumpAndSettle();

    expect(find.byKey(_dialog), findsOneWidget);
  });

  testWidgets('account: choosing the language already chosen is no change', (
    tester,
  ) async {
    await _open(tester, _account);
    await tester.tap(find.byKey(const Key('account-locale-field')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('English').last);
    await tester.pumpAndSettle();

    await _browserBack(tester);
    await tester.pumpAndSettle();

    expect(find.byKey(_dialog), findsNothing);
    expect(_location(tester), '/home');
  });

  testWidgets('account: an edit survives a visit to the licences', (
    tester,
  ) async {
    await _open(tester, _account);
    await _edit(tester, _account);

    final open = find.byKey(const Key('account-licences-button'));
    await tester.ensureVisible(open);
    await tester.tap(open);
    // The licence list never settles under test.
    await _frames(tester);
    expect(_location(tester), '/account/licences');
    expect(find.byKey(_dialog), findsNothing);

    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();

    expect(_location(tester), '/account');
    expect(find.text(_account.value), findsOneWidget);
    await _browserBack(tester);
    await tester.pumpAndSettle();
    expect(find.byKey(_dialog), findsOneWidget);
  });

  testWidgets('a rotation and a refresh keep the typed text', (tester) async {
    final controllers = await _open(tester, _newApiary);
    await _edit(tester, _newApiary);

    for (final size in const [Size(2000, 800), Size(800, 2000)]) {
      tester.view.physicalSize = size;
      await tester.pumpAndSettle();
    }
    controllers.organization.failRefresh();
    await tester.pumpAndSettle();

    expect(find.text(_newApiary.value), findsOneWidget);
  });

  testWidgets('a counter draft stays with its apiary', (tester) async {
    await _open(tester, _newApiary);
    _router(tester).go('/apiaries/a1');
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('apiary-detail-hive-count')));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const Key('apiary-counter-edit-field')),
      '42',
    );
    await _switchToHome(tester);

    // Seen from Home first, so that its row is already loaded.
    _router(tester).go('/home/apiaries/a2');
    await tester.pumpAndSettle();
    _router(tester).go('/apiaries/a2/edit');
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('shell-back-button')));
    await tester.pumpAndSettle();

    expect(_location(tester), '/apiaries/a2');
    expect(find.byKey(const Key('apiary-counter-edit-field')), findsNothing);
  });

  testWidgets('a position that arrives after leaving changes nothing', (
    tester,
  ) async {
    final location = _SlowLocation();
    await _open(tester, _newApiary, location: location);
    await tester.tap(find.byKey(const Key('apiary-toggle-map-button')));
    await tester.pumpAndSettle();
    final button = find.byKey(const Key('apiary-use-current-location-button'));
    await tester.ensureVisible(button);
    await tester.tap(button);
    await tester.pump();
    await _switchToHome(tester);

    location.answer.complete(
      const DeviceLocationAvailable(lon: -8.6, lat: 41.1),
    );
    await tester.pumpAndSettle();

    expect(_container(tester).read(unsavedChangesProvider), isFalse);
  });

  testWidgets('a change of query keeps what was typed', (tester) async {
    const todo = _Form(
      'new todo',
      '/todos/new?apiaryId=a1',
      field: _todoTitle,
      value: 'Feed',
    );
    await _open(tester, todo);
    await _edit(tester, todo);

    _router(tester).go('/todos/new?apiaryId=a2');
    await tester.pumpAndSettle();

    expect(find.byKey(_dialog), findsNothing);
    expect(find.text('Feed'), findsOneWidget);
  });

  for (final record in _records) {
    group(record.kind, () {
      // The tab keeps the form alive and the next one has the same route.
      for (final typed in [true, false]) {
        testWidgets('another record never shows this one '
            '(${typed ? 'discarded' : 'untouched'})', (tester) async {
          await _open(tester, record.form('1'), store: _Store(records: true));
          expect(find.text(record.shown('1')), findsOneWidget);
          if (typed) await _edit(tester, record.form('1'));
          await _switchToHome(tester);
          if (typed) {
            await tester.tap(find.byKey(_discard));
            await tester.pumpAndSettle();
          }

          _router(tester).go(record.form('2').location);
          await tester.pumpAndSettle();

          expect(find.text(record.shown('2')), findsOneWidget);
        });
      }

      testWidgets('reopened after it changed, it shows the new values', (
        tester,
      ) async {
        final store = _Store(records: true);
        await _open(tester, record.form('1'), store: store);
        await _switchToHome(tester);
        store.revision = 1;

        _router(tester).go(record.form('1').location);
        await tester.pumpAndSettle();

        expect(find.text(record.changed), findsOneWidget);
      });

      for (final action in ['save', 'delete']) {
        Future<_Store> start(WidgetTester tester) async {
          final store = _Store(records: true);
          await _open(tester, record.form('1'), store: store);
          await _edit(tester, record.form('1'));
          store.gate = Completer<void>();
          await tester.tap(find.byKey(Key('${record.kind}-$action-button')));
          if (action == 'delete') {
            await tester.pumpAndSettle();
            await tester.tap(
              find.byKey(Key('${record.kind}-delete-confirm-delete')),
            );
          }
          // The spinner never settles.
          await _frames(tester);
          return store;
        }

        testWidgets('a $action holds the form until it ends', (tester) async {
          final store = await start(tester);
          final location = record.form('1').location;

          for (final leave in <_Exit>[
            (tester) => tester.tap(find.byKey(const Key('shell-tab-home'))),
            (tester) => tester.tap(find.byKey(const Key('shell-back-button'))),
            _browserBack,
          ]) {
            await leave(tester);
            await _frames(tester);
            expect(find.byKey(_dialog), findsNothing);
            expect(_location(tester), location);
          }

          store.gate!.complete();
          await tester.pumpAndSettle();
          expect(find.byKey(record.field), findsNothing);
          await _switchToHome(tester);
          expect(find.byKey(_dialog), findsNothing);
          expect(_location(tester), '/home');
        });

        testWidgets('a failed $action is shown and keeps the edit', (
          tester,
        ) async {
          final store = await start(tester);
          await tester.tap(find.byKey(const Key('shell-tab-home')));
          await _frames(tester);

          store.gate!.completeError(Exception('full'));
          await tester.pumpAndSettle();
          expect(find.textContaining('Could not $action the'), findsOneWidget);
          expect(find.textContaining('full'), findsNothing);
          expect(find.text(record.form('1').value), findsOneWidget);
          expect(tester.takeException(), isNull);

          await _browserBack(tester);
          await tester.pumpAndSettle();
          expect(find.byKey(_dialog), findsOneWidget);
        });
      }
    });
  }

  _unendingWriteTests();
  _leftWhileSavingTests();
  _overlayTests();
  _otherScreenTests();
}

/// Past [kExitHoldLimit].
Future<void> _outlastHold(WidgetTester tester) async {
  await tester.pump(const Duration(seconds: 6));
}

/// Starts a save or delete of record `1` that does not end.
Future<_Store> _startWrite(
  WidgetTester tester,
  _Record record,
  String action,
) async {
  final store = _Store(records: true);
  await _open(tester, record.form('1'), store: store);
  await _edit(tester, record.form('1'));
  store.gate = Completer<void>();
  await tester.tap(find.byKey(Key('${record.kind}-$action-button')));
  if (action == 'delete') {
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(Key('${record.kind}-delete-confirm-delete')));
  }
  await _frames(tester);
  return store;
}

/// #1004: a write that never ends does not keep the form for ever.
void _unendingWriteTests() {
  final exits = <String, Key>{
    'a tab': const Key('shell-tab-home'),
    'Back': const Key('shell-back-button'),
  };
  for (final record in _records) {
    for (final action in ['save', 'delete']) {
      for (final MapEntry(key: exit, value: button) in exits.entries) {
        for (final fails in [false, true]) {
          final outcome = fails ? 'fails' : 'succeeds';
          testWidgets('${record.kind}: left by $exit while a $action hangs, '
              'then it $outcome: nothing moves', (tester) async {
            final store = await _startWrite(tester, record, action);
            await _outlastHold(tester);

            await tester.tap(find.byKey(button));
            await _frames(tester);
            await tester.tap(find.byKey(_discard));
            await tester.pumpAndSettle();
            expect(find.byKey(record.field), findsNothing);

            final other = record.kind == 'todo' ? _newApiary : _forms[8];
            _router(tester).go(other.location);
            await tester.pumpAndSettle();
            await _edit(tester, other);

            if (fails) {
              store.gate!.completeError(Exception('full'));
            } else {
              store.gate!.complete();
            }
            await tester.pumpAndSettle();

            expect(tester.takeException(), isNull);
            expect(_location(tester), other.location);
            expect(find.text(other.value), findsOneWidget);
            expect(
              find.textContaining(
                fails
                    ? 'Could not $action the ${record.kind}'
                    : '${record.kind[0].toUpperCase()}'
                          '${record.kind.substring(1)} ${action}d.',
              ),
              findsOneWidget,
            );
            await _browserBack(tester);
            await tester.pumpAndSettle();
            expect(find.byKey(_dialog), findsOneWidget);
          });
        }
      }
    }

    testWidgets('${record.kind}: a save that ends under the discard prompt '
        'closes it and moves on', (tester) async {
      final store = await _startWrite(tester, record, 'save');
      await _outlastHold(tester);
      await tester.tap(find.byKey(const Key('shell-tab-home')));
      await _frames(tester);
      expect(find.byKey(_dialog), findsOneWidget);

      store.gate!.complete();
      await tester.pumpAndSettle();

      expect(find.byKey(_dialog), findsNothing);
      expect(find.byKey(record.field), findsNothing);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('a discarded activity is not saved when a slow read ends', (
    tester,
  ) async {
    final store = _Store(records: true)..journeyId = 'j1';
    await _open(tester, _records[1].form('1'), store: store);
    await _edit(tester, _records[1].form('1'));
    store.readGate = Completer<void>();
    await tester.tap(find.byKey(_activitySave));
    await tester.pump();
    await tester.tap(find.byKey(const Key('shell-tab-home')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(_discard));
    await tester.pumpAndSettle();

    store.readGate!.complete();
    await tester.pumpAndSettle();

    expect(store.writes, 0);
    expect(_location(tester), '/home');
  });
}

/// The rest of the news of a form that was left while it saved (#1004).
void _leftWhileSavingTests() {
  testWidgets('activity: left by Back before the store opens, it is still '
      'saved', (tester) async {
    final store = _Store()..openGate = Completer<void>();
    await _open(tester, _forms[2], store: store);
    await _edit(tester, _forms[2]);
    await tester.tap(find.byKey(_activitySave));
    await _frames(tester);
    await _outlastHold(tester);
    await tester.tap(find.byKey(const Key('shell-back-button')));
    await _frames(tester);
    await tester.tap(find.byKey(_discard));
    await tester.pumpAndSettle();
    expect(find.byKey(_honeySupers), findsNothing);

    store.openGate!.complete();
    await tester.pumpAndSettle();

    expect(store.writes, greaterThan(0));
    expect(find.text('Activity saved.'), findsOneWidget);
  });

  testWidgets('account: a save that fails after leaving is announced', (
    tester,
  ) async {
    final profile = (await _open(tester, _account)).profile
      ..failSave = true
      ..gate = Completer<void>();
    await _edit(tester, _account);
    await tester.tap(find.byKey(_accountSave));
    await _frames(tester);
    await _browserBack(tester);
    await tester.pumpAndSettle();
    expect(_location(tester), '/home');

    profile.gate!.complete();
    await tester.pumpAndSettle();

    expect(find.textContaining('Could not save'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}

/// #1004: browser Back closes what is open over a form, and stays on it.
void _overlayTests() {
  testWidgets('a journey whose sheet is closed while it saves is announced', (
    tester,
  ) async {
    final store = _Store();
    await _open(tester, _forms[2], store: store);
    await tester.tap(find.byKey(const Key('activity-journey-change-button')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('journey-picker-create-new-option')));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const Key('journey-quick-create-name-field')),
      'Spring',
    );
    store.gate = Completer<void>();
    await tester.tap(find.byKey(const Key('journey-quick-create-save-button')));
    await _frames(tester);

    await _browserBack(tester);
    // Still closing: a pop now would take the form below with it.
    await tester.pump();
    store.gate!.complete();
    await tester.pumpAndSettle();

    expect(find.byType(BottomSheet), findsNothing);
    expect(find.byKey(_honeySupers), findsOneWidget);
    expect(find.text('Journey saved.'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  Future<void> backCloses(
    WidgetTester tester,
    _Form form,
    Finder overlay,
  ) async {
    expect(overlay, findsOneWidget);
    await _browserBack(tester);
    await tester.pumpAndSettle();
    expect(overlay, findsNothing);
    expect(_location(tester), form.location);
    expect(find.byKey(form.field), findsOneWidget);
    expect(tester.takeException(), isNull);
  }

  for (final record in _records) {
    testWidgets('${record.kind}: browser back closes the delete dialog', (
      tester,
    ) async {
      final form = record.form('1');
      final controllers = await _open(tester, form);
      await tester.tap(find.byKey(Key('${record.kind}-delete-button')));
      await tester.pumpAndSettle();

      await backCloses(
        tester,
        form,
        find.byKey(Key('${record.kind}-delete-confirm-delete')),
      );

      // A later refresh of the router neither leaves nor asks.
      controllers.organization.failRefresh();
      await tester.pumpAndSettle();
      expect(_location(tester), form.location);
      expect(find.byKey(_dialog), findsNothing);
    });
  }

  for (final (record, field) in [
    (_records[1], const Key('activity-occurred-at-field')),
    (_records[3], const Key('todo-due-date-field')),
  ]) {
    testWidgets('${record.kind}: browser back closes the date picker', (
      tester,
    ) async {
      final form = record.form('1');
      await _open(tester, form);
      await tester.tap(find.byKey(field));
      await tester.pumpAndSettle();

      await backCloses(tester, form, find.byType(DatePickerDialog));
    });

    // The activity form hides its fields while it saves.
    if (record.kind != 'todo') continue;

    testWidgets('${record.kind}: a save that ends with the date picker open '
        'leaves', (tester) async {
      final store = await _startWrite(tester, record, 'save');
      await tester.tap(find.byKey(field));
      await _frames(tester);
      expect(find.byType(DatePickerDialog), findsOneWidget);

      store.gate!.complete();
      await tester.pumpAndSettle();

      expect(find.byType(DatePickerDialog), findsNothing);
      expect(find.byKey(record.field), findsNothing);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('browser back closes the journey picker sheet', (tester) async {
    final form = _records[1].form('1');
    await _open(tester, form);
    await tester.tap(find.byKey(const Key('activity-journey-change-button')));
    await tester.pumpAndSettle();

    await backCloses(tester, form, find.byType(BottomSheet));
  });

  testWidgets('browser back closes the full-screen map picker', (tester) async {
    await _open(tester, _newApiary);
    await tester.tap(find.byKey(const Key('apiary-toggle-map-button')));
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(const Key('apiary-location-picker-maximize-button')),
    );
    await tester.pumpAndSettle();

    await backCloses(
      tester,
      _newApiary,
      find.byKey(const Key('apiary-fullscreen-picker')),
    );
  });
}

/// The screens without a form that open a dialog (#1004).
void _otherScreenTests() {
  Future<void> backCloses(
    WidgetTester tester,
    String route,
    Finder dialog,
  ) async {
    expect(dialog, findsOneWidget);
    await _browserBack(tester);
    await tester.pumpAndSettle();
    expect(dialog, findsNothing);
    expect(_location(tester), route);
    expect(tester.takeException(), isNull);

    await _browserBack(tester);
    await tester.pumpAndSettle();
    expect(_location(tester), '/home');
  }

  testWidgets('stock declarations: browser back closes the dialog', (
    tester,
  ) async {
    await _start(
      tester,
      '/stock-declarations',
      overrides: [
        stockDeclarationsStreamProvider.overrideWith(
          (ref) => Stream.value(const <StockDeclaration>[]),
        ),
      ],
    );
    await tester.tap(find.byKey(const Key('stock-declarations-record-none')));
    await tester.pumpAndSettle();

    await backCloses(
      tester,
      '/stock-declarations',
      find.byKey(const Key('stock-declaration-record-confirm')),
    );
  });

  testWidgets('needs-fix list: browser back closes the dialog', (tester) async {
    await _start(
      tester,
      '/sync-needs-fix',
      overrides: [
        syncRejectedOpsProvider.overrideWith(
          (ref) => Stream.value([
            const RejectedOp(
              id: 'r1',
              entityType: 'apiary_counter',
              fixApiaryId: 'a1',
              op: 'patch',
              errorCode: 'validation.failed',
              fieldIssues: [],
            ),
          ]),
        ),
      ],
    );
    await tester.tap(find.byKey(const Key('needs-fix-dismiss-r1')));
    await tester.pumpAndSettle();

    await backCloses(
      tester,
      '/sync-needs-fix',
      find.byKey(const Key('needs-fix-dismiss-confirm')),
    );
  });

  const activity = Activity(
    id: 'x1',
    apiaryId: 'a1',
    type: 'harvest',
    occurredAt: '2026-01-01',
    attributes: {'honey_supers': 1},
  );
  for (final route in const [
    '/apiaries/a1/activities/x1',
    '/home/apiaries/a1/activities/x1',
    '/journeys/j1/activities/x1?apiaryId=a1',
    '/home/journeys/j1/activities/x1?apiaryId=a1',
  ]) {
    Future<StreamController<Activity?>> openDeleteDialog(
      WidgetTester tester,
    ) async {
      final rows = StreamController<Activity?>();
      addTearDown(() => unawaited(rows.close()));
      rows.add(activity);
      await _start(
        tester,
        route,
        overrides: [
          activityByIdProvider.overrideWith((ref, id) => rows.stream),
        ],
      );
      await tester.ensureVisible(
        find.byKey(const Key('activity-detail-delete-button')),
      );
      await tester.tap(find.byKey(const Key('activity-detail-delete-button')));
      await tester.pumpAndSettle();
      return rows;
    }

    final dialog = find.byKey(const Key('activity-delete-confirm-delete'));

    testWidgets('$route: a delete that ends later leaves the next activity as '
        'it is', (tester) async {
      final store = _Store()..gate = Completer<void>();
      await _start(
        tester,
        route,
        store: store,
        overrides: [
          activityByIdProvider.overrideWith(
            (ref, id) => Stream.value(activity),
          ),
        ],
      );
      final delete = find.byKey(const Key('activity-detail-delete-button'));
      await tester.ensureVisible(delete);
      await tester.tap(delete);
      await tester.pumpAndSettle();
      await tester.tap(dialog);
      await _frames(tester);

      final next = route.replaceFirst('x1', 'x2');
      _router(tester).go(next);
      await _frames(tester);
      store.gate!.complete();
      await tester.pumpAndSettle();

      expect(_location(tester), next);
      final edit = tester.widget<FloatingActionButton>(
        find.byKey(const Key('activity-detail-edit-button')),
      );
      expect(edit.onPressed, isNotNull);
      expect(tester.takeException(), isNull);
    });

    testWidgets('$route: browser back closes the dialog', (tester) async {
      await openDeleteDialog(tester);

      await _browserBack(tester);
      await tester.pumpAndSettle();

      expect(dialog, findsNothing);
      expect(_location(tester), route);
      expect(tester.takeException(), isNull);
    });

    testWidgets('$route: a record removed under the dialog still moves on', (
      tester,
    ) async {
      final rows = await openDeleteDialog(tester);

      rows.add(null);
      await tester.pumpAndSettle();

      expect(dialog, findsNothing);
      expect(_location(tester), isNot(route));
      expect(tester.takeException(), isNull);
    });
  }
}
