import 'package:beekeepingit_client/app.dart';
import 'package:beekeepingit_client/core/auth/auth_controller.dart';
import 'package:beekeepingit_client/core/geo/device_location.dart';
import 'package:beekeepingit_client/core/sync/local_store.dart';
import 'package:beekeepingit_client/features/activities/activities_repository.dart';
import 'package:beekeepingit_client/features/apiaries/apiaries_repository.dart';
import 'package:beekeepingit_client/features/journeys/journeys_repository.dart';
import 'package:beekeepingit_client/features/members/members_repository.dart';
import 'package:beekeepingit_client/features/organization/organization_repository.dart';
import 'package:beekeepingit_client/features/profile/profile_repository.dart';
import 'package:beekeepingit_client/features/todos/todos_repository.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../widget_test.dart' show FakeDeviceLocationService;

/// #968 (FR-UX-1, FR-UX-2, FR-OF-1): unsaved edits in any form are not dropped
/// however it is left. Run against the live `routerProvider`.
class _Store implements LocalStoreEngine {
  @override
  Stream<List<Map<String, Object?>>> watch(
    String sql, [
    List<Object?> args = const [],
  ]) => Stream.value(const []);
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
  Future<void> execute(String sql, [List<Object?> args = const []]) async {}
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

  @override
  Future<Profile> build() async => _profile('Ana');

  @override
  Future<void> submit({String? name, String? email, String? locale}) async {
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
  _Form form,
) async {
  tester.view.physicalSize = const Size(800, 2000);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);

  final organization = _Organization();
  final profile = _Profile();
  final apiaries = [
    const Apiary(id: 'a1', name: 'Serra Norte', hiveCount: 3),
    if (!form.solo) const Apiary(id: 'a2', name: 'Vale Sul', hiveCount: 5),
  ];
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        isAuthenticatedProvider.overrideWith((ref) => ref.watch(_signedIn)),
        deviceLocationServiceProvider.overrideWithValue(
          const FakeDeviceLocationService(
            DeviceLocationAvailable(lon: -8.6, lat: 41.1),
          ),
        ),
        profileProvider.overrideWith(() => profile),
        organizationProvider.overrideWith(() => organization),
        apiariesStreamProvider.overrideWith((ref) => Stream.value(apiaries)),
        apiaryByIdProvider.overrideWith((ref, id) => Stream.value(null)),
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
          (ref) async => ApiariesRepository(_Store()),
        ),
        activitiesRepositoryProvider.overrideWith(
          (ref) async => ActivitiesRepository(_Store()),
        ),
        journeysRepositoryProvider.overrideWith(
          (ref) async => JourneysRepository(_Store()),
        ),
        todosRepositoryProvider.overrideWith(
          (ref) async => TodosRepository(_Store()),
        ),
        memberNamesProvider.overrideWith(
          (ref) async => const <String, String>{},
        ),
      ],
      child: const BeekeepingitApp(),
    ),
  );
  await tester.pumpAndSettle();
  _router(tester).go(form.location);
  await tester.pumpAndSettle();
  expect(find.byKey(form.field), findsOneWidget);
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

  testWidgets('browser back over an open prompt does not stack a second one', (
    tester,
  ) async {
    await _open(tester, _newApiary);
    await _edit(tester, _newApiary);

    await tester.tap(find.byKey(const Key('shell-back-button')));
    await tester.pumpAndSettle();
    await _browserBack(tester);
    await tester.pumpAndSettle();

    expect(find.byKey(_dialog), findsOneWidget);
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

  testWidgets('a discarded form is guarded again when edited', (tester) async {
    await _open(tester, _newApiary);
    await _edit(tester, _newApiary);
    await tester.tap(find.byKey(const Key('shell-tab-home')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(_discard));
    await tester.pumpAndSettle();

    _router(tester).go(_newApiary.location);
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(_apiaryName), 'Outra');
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
}
