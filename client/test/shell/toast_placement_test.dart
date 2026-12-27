/// Where a confirmation toast is allowed to land (#631, FR-UX-2).
///
/// The toast is the app's only "your save worked" signal, and it is shown from
/// 56 `ScaffoldMessenger.showSnackBar` call sites that none of them position —
/// the enclosing `Scaffold` does. So this pins the placement contract once, on
/// the real app shell, at the layer that actually decides it, rather than 56
/// times at the call sites (where the 57th would reintroduce the bug).
///
/// The two acceptance criteria pull against each other, which is the whole
/// difficulty: a toast can only clear the bottom navigation by moving up, and
/// every pixel it moves up is content it covers instead. Both directions are
/// asserted here.
library;

import 'dart:async';

import 'package:beekeepingit_client/app.dart';
import 'package:beekeepingit_client/core/auth/auth_controller.dart';
import 'package:beekeepingit_client/core/geo/device_location.dart';
import 'package:beekeepingit_client/core/storage/local_prefs.dart';
import 'package:beekeepingit_client/core/sync/local_store.dart';
import 'package:beekeepingit_client/core/widgets/app_toast.dart';
import 'package:beekeepingit_client/features/activities/activities_repository.dart';
import 'package:beekeepingit_client/features/apiaries/apiaries_repository.dart';
import 'package:beekeepingit_client/features/journeys/journeys_repository.dart';
import 'package:beekeepingit_client/features/members/members_repository.dart';
import 'package:beekeepingit_client/features/notifications/notification_check_provider.dart';
import 'package:beekeepingit_client/features/notifications/notification_dedup_store.dart';
import 'package:beekeepingit_client/features/notifications/notification_preferences_repository.dart';
import 'package:beekeepingit_client/features/organization/organization_repository.dart';
import 'package:beekeepingit_client/features/profile/profile_repository.dart';
import 'package:beekeepingit_client/features/settings/notification_settings_repository.dart';
import 'package:beekeepingit_client/features/sync/sync_rejected_repository.dart';
import 'package:beekeepingit_client/features/todos/todos_repository.dart';
import 'package:beekeepingit_client/shell/app_shell.dart';
import 'package:beekeepingit_client/shell/sync_status.dart';
import 'package:beekeepingit_client/theming/brand_dimens.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../widget_test.dart' show FakeDeviceLocationService;

/// Fixtures mirroring app_shell_test.dart's — kept local rather than imported
/// because that file's are private to it, the convention this suite already
/// follows.
class _CompleteProfileController extends ProfileController {
  @override
  Future<Profile> build() async => Profile(
    id: 'test-user',
    name: 'Test User',
    email: 'test@example.com',
    locale: 'en',
    profileComplete: true,
    createdAt: DateTime.utc(2026, 1, 1),
    updatedAt: DateTime.utc(2026, 1, 1),
  );
}

class _ExistingOrganizationController extends OrganizationController {
  @override
  Future<Organization?> build() async => Organization(
    id: 'test-org',
    name: 'Test Apiary Co.',
    address: '',
    createdBy: 'test-user',
    role: 'admin',
    createdAt: DateTime.utc(2026, 1, 1),
    updatedAt: DateTime.utc(2026, 1, 1),
  );
}

class _FakeLocalPrefs implements LocalPrefs {
  final Map<String, String> _store = {};

  @override
  String? read(String key) => _store[key];

  @override
  void write(String key, String value) => _store[key] = value;

  @override
  void remove(String key) => _store.remove(key);
}

class _NoopLocalStore implements LocalStoreEngine {
  @override
  Stream<List<Map<String, Object?>>> watch(
    String sql, [
    List<Object?> args = const [],
  ]) => const Stream.empty();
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

/// One open todo whose completion is pushed back to the detail screen, the
/// way a live local query would.
class _FakeTodos extends TodosRepository {
  _FakeTodos() : super(_NoopLocalStore());

  Todo current = const Todo(
    id: 't1',
    title: 'Check the queen',
    priority: 'medium',
    status: 'open',
    organizationId: 'test-org',
  );
  final _changes = StreamController<Todo?>.broadcast();
  int toggles = 0;

  Stream<Todo?> get live async* {
    yield current;
    yield* _changes.stream;
  }

  @override
  Future<void> complete(String id) async {
    toggles++;
    current = Todo(
      id: current.id,
      title: current.title,
      priority: current.priority,
      status: 'done',
      completedAt: '2026-07-18T00:00:00Z',
      organizationId: current.organizationId,
    );
    _changes.add(current);
  }

  @override
  Future<void> reopen(String id) async => toggles++;
}

const _apiary = Apiary(id: 'a1', name: 'Serra Norte', hiveCount: 3);

Widget _buildApp({_FakeTodos? todos, bool filledLists = false}) {
  final activities = [
    if (filledLists)
      for (var i = 0; i < 12; i++)
        Activity(
          id: 'act$i',
          apiaryId: 'a1',
          type: 'harvest',
          occurredAt: '2026-06-01',
          attributes: const {},
        ),
  ];
  final journeys = [
    if (filledLists)
      for (var i = 0; i < 12; i++)
        Journey(
          id: 'j$i',
          name: 'Journey $i',
          mainActivityType: 'harvest',
          status: 'open',
        ),
  ];
  final todoList = [
    if (filledLists)
      for (var i = 0; i < 12; i++)
        Todo(
          id: 'todo$i',
          title: 'Todo $i',
          priority: 'medium',
          status: 'open',
          organizationId: 'test-org',
        ),
  ];
  return ProviderScope(
    overrides: [
      if (todos != null) ...[
        todoByIdProvider.overrideWith((ref, id) => todos.live),
        todosRepositoryProvider.overrideWith((ref) async => todos),
      ],
      isAuthenticatedProvider.overrideWithValue(true),
      deviceLocationServiceProvider.overrideWithValue(
        const FakeDeviceLocationService(),
      ),
      apiariesStreamProvider.overrideWith(
        (ref) => Stream.value(const [_apiary]),
      ),
      apiaryByIdProvider.overrideWith(
        (ref, apiaryId) =>
            Stream.value(apiaryId == _apiary.id ? _apiary : null),
      ),
      apiaryCountersProvider.overrideWith(
        (ref, apiaryId) => Stream.value(const <ApiaryCounter>[]),
      ),
      activitiesStreamProvider.overrideWith((ref) => Stream.value(activities)),
      activitiesByApiaryProvider.overrideWith(
        (ref, apiaryId) => Stream.value(const <Activity>[]),
      ),
      journeysStreamProvider.overrideWith((ref) => Stream.value(journeys)),
      todosStreamProvider.overrideWith((ref) => Stream.value(todoList)),
      memberNamesProvider.overrideWith((ref) async => const <String, String>{}),
      notificationDedupStoreProvider.overrideWithValue(
        NotificationDedupStore(prefs: _FakeLocalPrefs()),
      ),
      notificationPreferencesRepositoryProvider.overrideWithValue(
        NotificationPreferencesRepository(prefs: _FakeLocalPrefs()),
      ),
      notificationSettingsRepositoryProvider.overrideWithValue(
        NotificationSettingsRepository(prefs: _FakeLocalPrefs()),
      ),
      profileProvider.overrideWith(_CompleteProfileController.new),
      organizationProvider.overrideWith(_ExistingOrganizationController.new),
      syncStatusProvider.overrideWithValue(
        const SyncStatus(
          connectivity: SyncConnectivity.online,
          pendingCount: 0,
        ),
      ),
      supersededNotificationProvider.overrideWith(
        (ref) => const Stream.empty(),
      ),
      rejectedNotificationProvider.overrideWith((ref) => const Stream.empty()),
      syncNeedsFixCountProvider.overrideWith((ref) => Stream.value(0)),
    ],
    child: const BeekeepingitApp(),
  );
}

void main() {
  /// A field phone with an iOS-style home-indicator inset, so the navigation
  /// bar measures its real height (80 + safe area) rather than a test-only 80:
  /// the toast's clearance has to hold against whatever the bar actually is.
  void useFieldPhone(WidgetTester tester, {double textScale = 1}) {
    tester.view.physicalSize = const Size(375, 812);
    tester.view.devicePixelRatio = 1;
    tester.view.padding = const FakeViewPadding(bottom: 34);
    tester.view.viewPadding = const FakeViewPadding(bottom: 34);
    tester.platformDispatcher.textScaleFactorTestValue = textScale;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
  }

  /// The toast's *visible* bar.
  ///
  /// For a `floating` SnackBar this indirection matters — the safe-area and
  /// margin padding that positions it sits outside the [Material], so the
  /// SnackBar's own rect would measure that padding and hide the gap under
  /// test. This app uses `fixed`, where the `SafeArea` goes *inside* the
  /// [Material] and the Scaffold passes `removeBottomPadding` whenever there
  /// is a bottom navigation bar, so the two rects are measurably identical
  /// (shell 636..684, account 730..812).
  ///
  /// Kept anyway, deliberately: it costs nothing, and it keeps these
  /// assertions measuring the bar the user actually sees if the behaviour
  /// ever changes. It is a guard, not a correction — do not cite it as
  /// evidence that the plain SnackBar rect would be wrong today.
  Rect toastRect(WidgetTester tester) => tester.getRect(
    find
        .descendant(of: find.byType(SnackBar), matching: find.byType(Material))
        .first,
  );

  /// Raises a toast the way all 56 call sites do — hand it to the messenger
  /// from whatever screen is up, and let the `Scaffold` place it.
  Future<void> showToast(WidgetTester tester) async {
    ScaffoldMessenger.of(tester.element(find.byType(Scaffold).first))
        .showSnackBar(const SnackBar(content: Text('Apiary saved')));
    await tester.pumpAndSettle();
  }

  Future<void> openApiaryDetail(WidgetTester tester) async {
    await tester.tap(find.byKey(const Key('shell-tab-apiaries')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('apiary-a1')));
    await tester.pumpAndSettle();
  }

  for (final textScale in [1.0, 2.0]) {
    testWidgets(
      'a toast clears the bottom navigation instead of resting on it, at '
      '${textScale}x text (#631, FR-UX-2)',
      (tester) async {
        useFieldPhone(tester, textScale: textScale);
        await tester.pumpWidget(_buildApp());
        await tester.pumpAndSettle();

        await showToast(tester);

        final navigation = tester.getRect(
          find.byKey(const Key('shell-bottom-nav')),
        );
        final toast = toastRect(tester);

        expect(
          toast.overlaps(navigation),
          isFalse,
          reason: 'the navigation bar must not be drawn over the toast',
        );
        // Not merely "does not overlap": flush on the bar's top edge is the
        // reported symptom — a plum-950 toast abutting the plum-800 navigation
        // reads as one block whose lower half is the navigation.
        expect(
          navigation.top - toast.bottom,
          greaterThanOrEqualTo(BrandDimens.gapToastNav),
          reason: 'the toast must sit clear of the navigation bar',
        );
      },
    );

    testWidgets(
      'a toast does not cover the change history it is confirming a save to, '
      'at ${textScale}x text (#631, FR-UX-2)',
      (tester) async {
        useFieldPhone(tester, textScale: textScale);
        await tester.pumpWidget(_buildApp());
        await tester.pumpAndSettle();
        await openApiaryDetail(tester);

        // Scroll to the end: the resting state where the content a save
        // confirmation reports on — the apiary's change history, the last card
        // on the screen — sits closest to the toast.
        await tester.drag(
          find.byKey(const Key('apiary-detail-header')),
          const Offset(0, -3000),
        );
        await tester.pumpAndSettle();

        await showToast(tester);

        expect(
          toastRect(
            tester,
          ).overlaps(tester.getRect(find.byKey(const Key('history-section')))),
          isFalse,
          reason:
              'the toast must stay inside the bottom band the screen '
              'reserves, not clip the card it is reporting on',
        );
      },
    );
  }

  testWidgets(
    'a toast is not lifted up into the content to clear the navigation '
    '(#631, FR-UX-2)',
    (tester) async {
      useFieldPhone(tester);
      await tester.pumpWidget(_buildApp());
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('shell-tab-apiaries')));
      await tester.pumpAndSettle();

      await showToast(tester);

      final navigation = tester.getRect(
        find.byKey(const Key('shell-bottom-nav')),
      );
      // The Apiaries tab root carries the shell FAB, which is what makes this
      // worth asserting: `SnackBarBehavior.floating` — the one-line theme fix
      // this looks like it wants — makes Flutter anchor the toast above the
      // *FAB*, measured 194px up into the list a save has just returned to.
      // Clearing the navigation by covering the content is the other half of
      // the bug, not a fix for it.
      expect(
        navigation.top - toastRect(tester).top,
        lessThanOrEqualTo(BrandDimens.scrollBottomInset),
        reason: 'the toast must stay within the bottom band screens reserve',
      );
    },
  );

  testWidgets(
    'a screen with no bottom navigation gets no phantom offset (#631, '
    'FR-UX-2)',
    (tester) async {
      useFieldPhone(tester);
      await tester.pumpWidget(_buildApp());
      await tester.pumpAndSettle();

      // Account settings is outside the shell — no bottom navigation, so
      // nothing for a toast to clear.
      await tester.tap(find.byKey(const Key('shell-account-button')));
      await tester.pumpAndSettle();
      expect(find.byType(NavigationBar), findsNothing);

      await showToast(tester);

      // A fixed SnackBar owns the safe-area inset itself, so its bar reaches
      // the window bottom here. Any clearance at all would be a
      // navigation-sized offset applied where there is no navigation, leaving
      // the toast hovering over a gap.
      expect(
        toastRect(tester).bottom,
        closeTo(tester.view.physicalSize.height, 1),
        reason: 'the clearance must come from the screen\'s own bottom chrome',
      );
    },
  );

  testWidgets(
    'a toast still lands fully on screen at a desktop-width viewport, where '
    'the rail replaces the bottom nav entirely (#650, FR-UX-2)',
    (tester) async {
      // At >= BrandDimens.breakpointExpanded the shell has no
      // `bottomNavigationBar` at all (`AppShell.build`'s own doc), so there is
      // no gutter/bar for a fixed SnackBar to clear — it anchors straight at
      // the window bottom, spanning the rail (see
      // docs/design/melargil-flutter-style.md's Toasts section). This only
      // asserts the accepted trade holds: the toast still renders entirely
      // inside the viewport, not clipped or pushed off it. The existing
      // 375x812 assertions above are untouched by this case.
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      await tester.pumpWidget(_buildApp());
      await tester.pumpAndSettle();

      await showToast(tester);

      final toast = toastRect(tester);
      final viewport =
          Offset.zero &
          (tester.view.physicalSize / tester.view.devicePixelRatio);
      expect(
        viewport.contains(toast.topLeft) &&
            viewport.contains(toast.bottomRight - const Offset(1, 1)),
        isTrue,
        reason:
            'the toast must land fully inside the 1280x800 viewport '
            '(rendered at $toast, viewport $viewport)',
      );
    },
  );

  Future<void> open(WidgetTester tester, String location) async {
    GoRouter.of(tester.element(find.byType(AppShell))).go(location);
    await tester.pumpAndSettle();
  }

  Future<void> raiseAppToast(WidgetTester tester) async {
    showAppToast(
      ScaffoldMessenger.of(tester.element(find.byType(AppShell))),
      'Apiary saved',
    );
    await tester.pumpAndSettle();
  }

  void expectToastClears(WidgetTester tester, String key) {
    final button = tester.getRect(find.byKey(Key(key)));
    expect(
      toastRect(tester).overlaps(button),
      isFalse,
      reason: 'the toast covers $key (${toastRect(tester)} on $button)',
    );
  }

  for (final textScale in [1.0, 2.0]) {
    testWidgets(
      'a toast does not cover the pinned buttons of a todo, at ${textScale}x '
      'text (#782, FR-UX-1)',
      (tester) async {
        useFieldPhone(tester, textScale: textScale);
        await tester.pumpWidget(_buildApp(todos: _FakeTodos()));
        await tester.pumpAndSettle();
        await open(tester, '/todos/t1');

        await raiseAppToast(tester);

        expectToastClears(tester, 'todo-detail-complete-toggle-button');
        expectToastClears(tester, 'todo-detail-edit-button');

        // The space is given back once the toast has gone.
        final lifted = tester.getRect(
          find.byKey(const Key('todo-detail-edit-button')),
        );
        await tester.pump(const Duration(seconds: 5));
        await tester.pumpAndSettle();
        expect(find.byType(SnackBar), findsNothing);
        expect(
          tester.getRect(find.byKey(const Key('todo-detail-edit-button'))).top,
          greaterThan(lifted.top),
        );
      },
    );
  }

  testWidgets(
    'a toast does not cover the pinned Save of a form with the keyboard open '
    '(#782)',
    (tester) async {
      useFieldPhone(tester);
      tester.view.viewInsets = const FakeViewPadding(bottom: 300);
      await tester.pumpWidget(_buildApp(todos: _FakeTodos()));
      await tester.pumpAndSettle();
      await open(tester, '/todos/new');

      await raiseAppToast(tester);

      expectToastClears(tester, 'todo-save-button');
    },
  );

  testWidgets(
    'a second tap on the same point does not open Edit while the buttons are '
    'moving (#782)',
    (tester) async {
      useFieldPhone(tester);
      final todos = _FakeTodos();
      await tester.pumpWidget(_buildApp(todos: todos));
      await tester.pumpAndSettle();
      await open(tester, '/todos/t1');
      final point =
          tester
              .getRect(
                find.byKey(const Key('todo-detail-complete-toggle-button')),
              )
              .bottomCenter -
          const Offset(0, 4);

      await tester.tapAt(point);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 16));
      await tester.pump(const Duration(milliseconds: 16));
      await tester.pump(const Duration(milliseconds: 150));
      await tester.tapAt(point);
      await tester.pumpAndSettle();

      expect(todos.toggles, 1);
      expect(find.byKey(const Key('todo-title-field')), findsNothing);
    },
  );

  for (final (tab, list, button) in const [
    (
      'apiaries',
      'apiaries-list-refresh-indicator',
      'actions-speed-dial-toggle',
    ),
    ('activities', 'activity-list', 'shell-fab'),
    ('journeys', 'journeys-list', 'shell-fab'),
    ('todos', 'todo-list', 'shell-fab'),
  ]) {
    testWidgets('the $tab list does not scroll under the floating button '
        '(#777)', (tester) async {
      useFieldPhone(tester);
      await tester.pumpWidget(_buildApp(filledLists: true));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(Key('shell-tab-$tab')));
      await tester.pumpAndSettle();

      expect(
        tester
            .getRect(find.byKey(Key(list)))
            .overlaps(tester.getRect(find.byKey(Key(button)))),
        isFalse,
      );
    });
  }

  testWidgets('a phone in landscape keeps the whole body for a detail screen '
      '(#777)', (tester) async {
    tester.view.physicalSize = const Size(812, 375);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(_buildApp());
    await tester.pumpAndSettle();
    await open(tester, '/apiaries/a1');

    final scroll = tester.getRect(
      find
          .ancestor(
            of: find.byKey(const Key('apiary-detail-header')),
            matching: find.byType(Scrollable),
          )
          .first,
    );
    final navigation = tester.getRect(
      find.byKey(const Key('shell-bottom-nav')),
    );
    expect(scroll.bottom, navigation.top - BrandDimens.gapToastNav);
  });
}
