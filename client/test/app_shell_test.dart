import 'dart:async';
import 'dart:ui' show Tristate;

import 'package:beekeepingit_client/app.dart';
import 'package:beekeepingit_client/core/auth/auth_controller.dart';
import 'package:beekeepingit_client/core/geo/device_location.dart';
import 'package:beekeepingit_client/core/storage/local_prefs.dart';
import 'package:beekeepingit_client/core/sync/local_store.dart';
import 'package:beekeepingit_client/features/activities/activities_repository.dart';
import 'package:beekeepingit_client/features/apiaries/apiaries_repository.dart';
import 'package:beekeepingit_client/features/journeys/journeys_repository.dart';
import 'package:beekeepingit_client/features/members/members_repository.dart';
import 'package:beekeepingit_client/features/notifications/notification_check_provider.dart';
import 'package:beekeepingit_client/features/notifications/notification_dedup_store.dart';
import 'package:beekeepingit_client/features/notifications/notification_events.dart';
import 'package:beekeepingit_client/features/notifications/notification_preferences_repository.dart';
import 'package:beekeepingit_client/features/organization/organization_repository.dart';
import 'package:beekeepingit_client/features/profile/profile_repository.dart';
import 'package:beekeepingit_client/features/settings/notification_settings_repository.dart';
import 'package:beekeepingit_client/features/sync/sync_rejected_repository.dart';
import 'package:beekeepingit_client/features/todos/todos_repository.dart';
import 'package:beekeepingit_client/shell/sync_status.dart';
import 'package:beekeepingit_client/theming/brand_dimens.dart';
import 'package:beekeepingit_client/theming/brand_tokens.dart';
import 'package:beekeepingit_client/theming/brand_widgets.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/legacy.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import 'support/a11y_matchers.dart';
import 'support/contrast.dart';
import 'widget_test.dart' show FakeDeviceLocationService;

/// A test-controlled stand-in for the real, PowerSync-backed
/// [syncStatusProvider] (#58) — a plain [StateProvider] so a test can push a
/// new [SyncStatus] value *after* the initial pump (unlike
/// `overrideWithValue`, which is fixed for the container's lifetime), to
/// exercise HIGH-4's rebuild-scoping regression below.
final _testSyncStatus = StateProvider<SyncStatus>(
  (ref) =>
      const SyncStatus(connectivity: SyncConnectivity.online, pendingCount: 0),
);

/// Fixtures mirroring widget_test.dart's/app_router_test.dart's own — kept
/// local rather than imported since those files' fixtures are file-private.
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

/// The same complete profile, in Portuguese — the app's UI locale is derived
/// from the stored profile `locale` (`localeProvider`), so this is how a test
/// drives the whole app in pt rather than hand-building a `MaterialApp` that
/// bypasses the real wiring (matches `add_activity_screen_test.dart`'s own
/// `_PortugueseProfileController`). Used by the desktop-rail group below
/// (#650): PT labels are longer than EN, and `NavigationRailLabelType.all` is
/// where a longer label costs the most room — see that group's own doc on
/// exactly what running both locales does and does not catch.
class _PortugueseProfileController extends ProfileController {
  @override
  Future<Profile> build() async => Profile(
    id: 'test-user',
    name: 'Test User',
    email: 'test@example.com',
    locale: 'pt',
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

/// An always-empty [LocalStoreEngine] fake backing [syncRejectedRepositoryProvider]
/// in these shell tests — so navigating into `/sync-needs-fix` (the needs-fix
/// banner's own Fix action, #379) resolves to a real, renderable screen
/// (its empty state) rather than hanging on a real, never-configured
/// PowerSync database the way an unoverridden provider chain would.
/// [syncNeedsFixCountProvider] is overridden independently (see
/// `_buildShellApp`'s own `needsFixCount`/`needsFixCountStream`) — the two
/// aren't wired together here since these tests only care that the badge/
/// banner react to a count and that the Fix action lands somewhere real, not
/// that the two providers agree on a specific number.
class _EmptyRejectedStore implements LocalStoreEngine {
  const _EmptyRejectedStore();

  @override
  Stream<List<Map<String, Object?>>> watch(
    String sql, [
    List<Object?> args = const [],
  ]) {
    final isCount = sql.toUpperCase().contains('COUNT(*)');
    return Stream.value(
      isCount
          ? [
              {'c': 0},
            ]
          : const [],
    );
  }

  @override
  Future<void> execute(String sql, [List<Object?> args = const []]) async {}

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
  Future<void> clear() async {}
}

/// An in-memory [LocalPrefs] fake for the notification engine's own
/// per-device state (#82) — mirrors profile_repository_test.dart's own
/// `_FakeLocalPrefs` convention. Each shell test gets its own fresh instance
/// (via [_buildShellApp]'s params below) rather than relying on the VM's
/// silently-no-op stub (`local_prefs_stub.dart`), so a test can pre-seed a
/// disabled preference deterministically.
class _FakeLocalPrefs implements LocalPrefs {
  final Map<String, String> _store = {};

  @override
  String? read(String key) => _store[key];

  @override
  void write(String key, String value) => _store[key] = value;

  @override
  void remove(String key) => _store.remove(key);
}

/// Builds the full app (shell included) as an authenticated, onboarded user —
/// the app shell (FR-UX-2, #197) only appears once onboarding is done, so
/// every shell test needs the same auth/profile/org stubbing as
/// widget_test.dart's buildApp().
///
/// [syncStatus] overrides the real PowerSync-backed [syncStatusProvider]
/// (#58) — tests isolate the shell from a real PowerSync database/network
/// the same way [apiariesStreamProvider] is already overridden above.
/// Defaults to "online, nothing pending" so tests that don't care about sync
/// state see the same fixed status #197's stub used to provide.
/// [supersededChanges] similarly overrides the notify-and-fix event stream.
/// [todos] feeds both the Todos tab AND the notification engine's app-open
/// check (#82) — defaults to none. [notificationPreferences]/
/// [notificationDedupPrefs]/[notificationSettings] override the notification
/// engine's own per-device state (#82, and the master switch, #81/#500): a
/// fresh, isolated [_FakeLocalPrefs]-backed instance per test by default, so
/// a test can pre-seed a disabled preference/master-switch state
/// deterministically without depending on the VM's silently-no-op
/// [LocalPrefs] stub.
Widget _buildShellApp({
  List<Apiary>? apiaries,
  List<Todo>? todos,
  SyncStatus? syncStatus,
  Stream<SupersededChange>? supersededChanges,
  Stream<RejectedChange>? rejectedChanges,
  int needsFixCount = 0,
  // Overrides the fixed needsFixCount value with a live stream a test can
  // push multiple values through after the initial pump (#379: the
  // needs-fix banner's own auto-clear regression guard needs a 1-then-0
  // transition, which a one-shot needsFixCount can't express).
  Stream<int>? needsFixCountStream,
  NotificationPreferencesRepository? notificationPreferences,
  LocalPrefs? notificationDedupPrefs,
  NotificationSettingsRepository? notificationSettings,
  // #650: drives the whole app in Portuguese via [_PortugueseProfileController]
  // for the desktop-rail group's EN/PT parity check.
  bool portuguese = false,
}) {
  return ProviderScope(
    overrides: [
      isAuthenticatedProvider.overrideWithValue(true),
      deviceLocationServiceProvider.overrideWithValue(
        const FakeDeviceLocationService(),
      ),
      apiariesStreamProvider.overrideWith(
        (ref) => Stream.value(apiaries ?? const []),
      ),
      // The main Activities tab (#43) now renders real content in place of
      // the old ComingSoonScreen placeholder — overridden so switching to
      // it in these shell-focused tests doesn't hang on the real
      // (never-resolving here) activitiesRepositoryProvider chain.
      activitiesStreamProvider.overrideWith(
        (ref) => Stream.value(const <Activity>[]),
      ),
      // The main Journeys tab (#45) similarly now renders real content in
      // place of the old ComingSoonScreen placeholder — same rationale as
      // the activities override above.
      journeysStreamProvider.overrideWith(
        (ref) => Stream.value(const <Journey>[]),
      ),
      // The main Todos tab (#53) similarly now renders real content in
      // place of the old ComingSoonScreen placeholder — same rationale as
      // the activities/journeys overrides above. Also feeds the
      // notification engine's app-open check (#82).
      todosStreamProvider.overrideWith(
        (ref) => Stream.value(todos ?? const <Todo>[]),
      ),
      // #82: an isolated per-test store/repository so the notification
      // engine's dedup/preference state never leaks between shell tests.
      notificationDedupStoreProvider.overrideWithValue(
        NotificationDedupStore(
          prefs: notificationDedupPrefs ?? _FakeLocalPrefs(),
        ),
      ),
      notificationPreferencesRepositoryProvider.overrideWithValue(
        notificationPreferences ??
            NotificationPreferencesRepository(prefs: _FakeLocalPrefs()),
      ),
      // #500: an isolated per-test master-switch repository, mirroring the
      // per-event preferences override above — defaults to enabled so
      // existing tests that don't care about the master switch are
      // unaffected.
      notificationSettingsRepositoryProvider.overrideWithValue(
        notificationSettings ??
            NotificationSettingsRepository(prefs: _FakeLocalPrefs()),
      ),
      // The full todo create/edit form's assignee picker (#293, now also
      // reachable from the FAB flows below since #389 retired #52's
      // quick-create sheet) watches memberNamesProvider — overridden so
      // opening it in these shell-focused tests doesn't attempt a real
      // fetch, matching todo_form_screen_test.dart's/
      // apiary_detail_screen_test.dart's own convention.
      memberNamesProvider.overrideWith((ref) async => const <String, String>{}),
      profileProvider.overrideWith(
        portuguese
            ? _PortugueseProfileController.new
            : _CompleteProfileController.new,
      ),
      organizationProvider.overrideWith(_ExistingOrganizationController.new),
      syncStatusProvider.overrideWithValue(
        syncStatus ??
            const SyncStatus(
              connectivity: SyncConnectivity.online,
              pendingCount: 0,
            ),
      ),
      supersededNotificationProvider.overrideWith(
        (ref) => supersededChanges ?? const Stream.empty(),
      ),
      // The notify-and-fix seams the shell now watches (D-12): the rejection
      // toast stream and the account-button badge count. Overridden so shell
      // tests never touch a real PowerSync database, like the two above.
      rejectedNotificationProvider.overrideWith(
        (ref) => rejectedChanges ?? const Stream.empty(),
      ),
      syncNeedsFixCountProvider.overrideWith(
        (ref) => needsFixCountStream ?? Stream.value(needsFixCount),
      ),
      // See _EmptyRejectedStore's own doc: makes /sync-needs-fix (the needs-
      // fix banner's Fix destination, #379) a renderable real screen in
      // these shell tests instead of hanging on a real PowerSync database.
      syncRejectedRepositoryProvider.overrideWith(
        (ref) async => SyncRejectedRepository(const _EmptyRejectedStore()),
      ),
    ],
    child: const BeekeepingitApp(),
  );
}

/// Pumps the shell and switches to the Apiaries tab. The app now opens on the
/// Tasks tab by default (#427, D-29), but most of these shell tests exercise
/// Apiaries-tab chrome (its "Actions" speed dial, list/map toggle, and the
/// forms pushed from it), so they start by navigating there — the landing
/// default itself is covered by its own test below and by app_router_test.dart.
Future<void> _pumpShellOnApiaries(
  WidgetTester tester, {
  List<Apiary>? apiaries,
}) async {
  await tester.pumpWidget(_buildShellApp(apiaries: apiaries));
  await tester.pumpAndSettle();
  await tester.tap(find.byKey(const Key('shell-tab-apiaries')));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets(
    'the bottom nav shows the 5 tabs in D-35 order (Home at the centre, no '
    'Assistant) with Home selected by default (#658, D-35)',
    (tester) async {
      await tester.pumpWidget(_buildShellApp());
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('shell-bottom-nav')), findsOneWidget);
      // Tab position IS branch position (AppShell.tabs drives both the
      // NavigationBar destinations and `tabs[currentIndex]`), so this pins
      // the ORDER, not just the presence, of every destination: D-35's
      // apiaries · activities · home · journeys · todos.
      final nav = tester.widget<NavigationBar>(
        find.byKey(const Key('shell-bottom-nav')),
      );
      expect(
        nav.destinations.map((destination) => destination.key).toList(),
        const [
          Key('shell-tab-apiaries'),
          Key('shell-tab-activities'),
          Key('shell-tab-home'),
          Key('shell-tab-journeys'),
          Key('shell-tab-todos'),
        ],
      );

      // D-35 removes the Assistant placeholder tab (the AI assistant itself
      // stays an M8 roadmap item — the tab goes, not the feature).
      expect(find.byKey(const Key('shell-tab-assistant')), findsNothing);

      // Home (the centre branch) is the landing selection: the router opens
      // on /home (#658, D-35, amending D-29's Tasks landing), so the nav's
      // own selection must agree with it without anyone tapping a tab.
      expect(nav.selectedIndex, 2);
    },
  );

  testWidgets(
    'tapping the Home tab shows the home screen, selects the centre tab and '
    'titles the header (#658, D-35, FR-UX-1)',
    (tester) async {
      await tester.pumpWidget(_buildShellApp());
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('shell-tab-home')));
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('home-screen')), findsOneWidget);
      final nav = tester.widget<NavigationBar>(
        find.byKey(const Key('shell-bottom-nav')),
      );
      expect(nav.selectedIndex, 2);
      // The shell (not the screen) supplies the header — the localized home
      // title, matching every other tab root.
      expect(find.text('Home'), findsWidgets);
    },
  );

  testWidgets(
    'the Home tab shows no FAB — its area is every area, so no single create '
    'action is the right one (#658, D-35, FR-UX-2)',
    (tester) async {
      await tester.pumpWidget(_buildShellApp());
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('shell-tab-home')));
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('shell-fab')), findsNothing);
      expect(find.byKey(const Key('actions-speed-dial-toggle')), findsNothing);
      expect(find.byType(FloatingActionButton), findsNothing);
    },
  );

  testWidgets(
    '/assistant no longer resolves to a shell tab (#658, D-35: the placeholder '
    'tab and its route are retired)',
    (tester) async {
      await tester.pumpWidget(_buildShellApp());
      await tester.pumpAndSettle();

      GoRouter.of(tester.element(find.byKey(const Key('shell-bottom-nav'))))
          .go('/assistant');
      await tester.pumpAndSettle();

      // No branch matches it any more, so it is simply an unknown location and
      // the app answers with the not-found screen (#638).
      //
      // This assertion used to read `shell-bottom-nav` findsNothing — the
      // shell vanished, because go_router's own fallback page is built by the
      // ROOT navigator. That was never this test's point (#658 retired a tab,
      // it said nothing about chrome); it was the framework's behaviour
      // showing through, and #638 is precisely the report that it strands the
      // user. The shell now survives, so what this pins is the part #658
      // actually owns: no tab renders the retired Assistant placeholder.
      expect(find.byKey(const Key('not-found-body')), findsOneWidget);
      expect(find.byKey(const Key('shell-bottom-nav')), findsOneWidget);

      final nav = tester.widget<NavigationBar>(
        find.byKey(const Key('shell-bottom-nav')),
      );
      expect(
        nav.destinations.length,
        5,
        reason: 'the five tabs D-35 settles on — Assistant is not among them',
      );
    },
  );

  testWidgets('switching tabs updates the active branch and header title', (
    tester,
  ) async {
    await tester.pumpWidget(_buildShellApp());
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('shell-tab-activities')));
    await tester.pumpAndSettle();

    // The Activities tab (#43) now renders real content — with the
    // overridden empty activities stream (see _buildShellApp), that's its
    // own empty state, not the old ComingSoonScreen placeholder text.
    expect(
      find.text(
        'No activities yet. Record your first activity with the button below.',
      ),
      findsOneWidget,
    );
    var nav = tester.widget<NavigationBar>(
      find.byKey(const Key('shell-bottom-nav')),
    );
    expect(nav.selectedIndex, 1);

    await tester.tap(find.byKey(const Key('shell-tab-todos')));
    await tester.pumpAndSettle();

    // The Todos tab (#53) now renders real content — with the overridden
    // empty todos stream (see _buildShellApp), that's its own empty state,
    // not the old ComingSoonScreen placeholder text.
    expect(find.text('No todos yet.'), findsOneWidget);
    nav = tester.widget<NavigationBar>(
      find.byKey(const Key('shell-bottom-nav')),
    );
    expect(nav.selectedIndex, 4);
  });

  testWidgets(
    'switching tabs resets the target tab to its root — no scope carried over '
    '(#345, FR-UX-2)',
    (tester) async {
      await _pumpShellOnApiaries(
        tester,
        apiaries: const [Apiary(id: 'a1', name: 'Serra Norte', hiveCount: 3)],
      );

      // Push into the Apiaries branch's detail/form stack. The Apiaries tab's
      // two quick actions live behind the single "Actions" speed dial now
      // (#347) — expand it, then pick "New apiary". The form is left EMPTY so
      // the unsaved-changes guard (#345) doesn't fire on the tab switch below.
      await tester.tap(find.byKey(const Key('actions-speed-dial-toggle')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('shell-fab-new-apiary')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('apiary-name-field')), findsOneWidget);

      // Switch away to another tab and back.
      await tester.tap(find.byKey(const Key('shell-tab-journeys')));
      await tester.pumpAndSettle();
      expect(
        find.text('No journeys yet. Tap “New journey” to create one.'),
        findsOneWidget,
      );

      await tester.tap(find.byKey(const Key('shell-tab-apiaries')));
      await tester.pumpAndSettle();

      // Scope reset (#345, the product owner's directed change): switching
      // tabs no longer carries over the previously-active tab's scoped state.
      // `goBranch(index, initialLocation: true)` resets the target branch to
      // its root, so returning to Apiaries lands on the LIST, not the
      // still-pushed New-apiary form it was left on.
      expect(find.byKey(const Key('apiary-name-field')), findsNothing);
      expect(find.text('Serra Norte'), findsOneWidget);
    },
  );

  testWidgets('re-tapping the active tab also resets it to root (#345)', (
    tester,
  ) async {
    await _pumpShellOnApiaries(
      tester,
      apiaries: const [Apiary(id: 'a1', name: 'Serra Norte', hiveCount: 3)],
    );

    await tester.tap(find.byKey(const Key('actions-speed-dial-toggle')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('shell-fab-new-apiary')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('apiary-name-field')), findsOneWidget);

    // Re-tap the already-active Apiaries tab.
    await tester.tap(find.byKey(const Key('shell-tab-apiaries')));
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('apiary-name-field')), findsNothing);
    expect(find.text('Serra Norte'), findsOneWidget);
  });

  group('unsaved-changes guard (#345, FR-UX-1/FR-UX-2/FR-AX-1, D-18)', () {
    testWidgets(
      'switching tabs with unsaved edits prompts confirm-discard; Keep editing '
      'stays on the form',
      (tester) async {
        await _pumpShellOnApiaries(tester);

        // Open the New-apiary form and dirty it.
        await tester.tap(find.byKey(const Key('actions-speed-dial-toggle')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('shell-fab-new-apiary')));
        await tester.pumpAndSettle();
        await tester.enterText(
          find.byKey(const Key('apiary-name-field')),
          'Serra Nova',
        );
        await tester.pump();

        // Attempt to switch tabs — the guard intercepts.
        await tester.tap(find.byKey(const Key('shell-tab-journeys')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('discard-changes-dialog')), findsOneWidget);

        // "Keep editing" dismisses and leaves us on the (still-dirty) form.
        await tester.tap(find.byKey(const Key('discard-changes-cancel')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('discard-changes-dialog')), findsNothing);
        expect(find.byKey(const Key('apiary-name-field')), findsOneWidget);
        expect(find.text('Serra Nova'), findsOneWidget);
        // Still on the Apiaries tab.
        final nav = tester.widget<NavigationBar>(
          find.byKey(const Key('shell-bottom-nav')),
        );
        expect(nav.selectedIndex, 0);
      },
    );

    testWidgets(
      'switching tabs with unsaved edits and confirming Discard leaves the form',
      (tester) async {
        await _pumpShellOnApiaries(tester);

        await tester.tap(find.byKey(const Key('actions-speed-dial-toggle')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('shell-fab-new-apiary')));
        await tester.pumpAndSettle();
        await tester.enterText(
          find.byKey(const Key('apiary-name-field')),
          'Serra Nova',
        );
        await tester.pump();

        await tester.tap(find.byKey(const Key('shell-tab-journeys')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('discard-changes-dialog')), findsOneWidget);

        await tester.tap(find.byKey(const Key('discard-changes-confirm')));
        await tester.pumpAndSettle();

        // Discarded: we're on the Journeys tab, the form is gone.
        expect(find.byKey(const Key('apiary-name-field')), findsNothing);
        final nav = tester.widget<NavigationBar>(
          find.byKey(const Key('shell-bottom-nav')),
        );
        expect(nav.selectedIndex, 3);
      },
    );

    testWidgets('a pristine (untouched) form navigates freely with no prompt', (
      tester,
    ) async {
      await _pumpShellOnApiaries(tester);

      await tester.tap(find.byKey(const Key('actions-speed-dial-toggle')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('shell-fab-new-apiary')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('apiary-name-field')), findsOneWidget);

      // No edits made — switching tabs must NOT prompt.
      await tester.tap(find.byKey(const Key('shell-tab-journeys')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('discard-changes-dialog')), findsNothing);
      expect(find.byKey(const Key('apiary-name-field')), findsNothing);
    });

    testWidgets(
      'the shell back button on a dirty form prompts confirm-discard',
      (tester) async {
        await _pumpShellOnApiaries(tester);

        await tester.tap(find.byKey(const Key('actions-speed-dial-toggle')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('shell-fab-new-apiary')));
        await tester.pumpAndSettle();
        await tester.enterText(
          find.byKey(const Key('apiary-name-field')),
          'Serra Nova',
        );
        await tester.pump();

        // The shell's own back button pops the branch navigator via maybePop,
        // which the form's PopScope guard intercepts (#345).
        await tester.tap(find.byKey(const Key('shell-back-button')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('discard-changes-dialog')), findsOneWidget);

        await tester.tap(find.byKey(const Key('discard-changes-cancel')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('apiary-name-field')), findsOneWidget);
      },
    );
  });

  testWidgets(
    'the Apiaries "Actions" speed dial expands to the new-apiary option, which '
    'navigates to the new-apiary form (#347)',
    (tester) async {
      await _pumpShellOnApiaries(tester);

      // Collapsed: a single "Actions" control, not the raw quick-add FABs.
      expect(
        find.byKey(const Key('actions-speed-dial-toggle')),
        findsOneWidget,
      );
      expect(find.text('Actions'), findsOneWidget);

      await tester.tap(find.byKey(const Key('actions-speed-dial-toggle')));
      await tester.pumpAndSettle();
      expect(find.text('Add apiary'), findsOneWidget);

      await tester.tap(find.byKey(const Key('shell-fab-new-apiary')));
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('apiary-name-field')), findsOneWidget);
      expect(find.text('New apiary'), findsOneWidget);
    },
  );

  testWidgets(
    'the Actions control hides while the apiaries map view is showing, and returns when back on the list (#35)',
    (tester) async {
      await _pumpShellOnApiaries(tester);

      expect(
        find.byKey(const Key('actions-speed-dial-toggle')),
        findsOneWidget,
      );

      await tester.tap(find.byKey(const Key('apiaries-view-map-button')));
      await tester.pumpAndSettle();

      // The whole Actions control is suppressed on the map view — the toggle
      // and every option it would reveal live in the same _ShellFab return.
      expect(find.byKey(const Key('actions-speed-dial-toggle')), findsNothing);
      expect(find.byKey(const Key('shell-fab-new-todo')), findsNothing);

      await tester.tap(find.byKey(const Key('apiaries-view-list-button')));
      await tester.pumpAndSettle();

      expect(
        find.byKey(const Key('actions-speed-dial-toggle')),
        findsOneWidget,
      );
    },
  );

  testWidgets(
    'the Activities tab shows its own "Add activity" FAB (#634, FR-AC-2)',
    (tester) async {
      await tester.pumpWidget(_buildShellApp());
      await tester.pumpAndSettle();

      // #634 reversed this tab's earlier no-FAB rule: an activity does always
      // need an apiary context, but that is a question the flow asks (the
      // apiary step in new_activity_flow_screen.dart), not a reason to hide
      // the create entry point from the tab named after activities. Home's
      // own no-FAB rule (#658, D-35) still stands and has its own test above,
      // since its reason differs (every area is its area, so no single create
      // action is the right one).
      await tester.tap(find.byKey(const Key('shell-tab-activities')));
      await tester.pumpAndSettle();

      // A single action -> a direct FAB, no collapsed "Actions" toggle.
      expect(find.byKey(const Key('shell-fab')), findsOneWidget);
      expect(find.byKey(const Key('actions-speed-dial-toggle')), findsNothing);

      // ...and it opens the Activities branch's own create flow, so the tab
      // never switches under the user.
      await tester.tap(find.byKey(const Key('shell-fab')));
      await tester.pumpAndSettle();
      expect(
        GoRouter.of(tester.element(find.byKey(const Key('shell-bottom-nav'))))
            .state
            .uri
            .toString(),
        '/activities/new',
      );
    },
  );

  testWidgets('the Journeys tab shows its own "New journey" FAB (#45)', (
    tester,
  ) async {
    await tester.pumpWidget(_buildShellApp());
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('shell-tab-journeys')));
    await tester.pumpAndSettle();

    // A single action → rendered as a direct FAB (no "Actions" speed dial),
    // and no second action exists on Journeys — only Apiaries has one (#52).
    expect(find.byKey(const Key('shell-fab')), findsOneWidget);
    expect(find.byKey(const Key('actions-speed-dial-toggle')), findsNothing);
    expect(find.byKey(const Key('shell-fab-new-todo')), findsNothing);
  });

  group('create-todo FAB (#52/#389, FR-TD-1, FR-UX-1, FR-UX-2)', () {
    testWidgets('the Todos tab shows its own "New todo" FAB', (tester) async {
      await tester.pumpWidget(_buildShellApp());
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('shell-tab-todos')));
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('shell-fab')), findsOneWidget);
      expect(find.text('New todo'), findsOneWidget);
      expect(find.byKey(const Key('actions-speed-dial-toggle')), findsNothing);
    });

    testWidgets(
      'tapping the Todos tab FAB routes to the full create form (#389), '
      'with no apiary pre-selected',
      (tester) async {
        await tester.pumpWidget(_buildShellApp());
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const Key('shell-tab-todos')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('shell-fab')));
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('todo-title-field')), findsOneWidget);
        // The header title, from the pushed `todoNew` route (canGoBack is
        // now true, so the FAB itself — which also says "New todo" — is
        // gone, per _ShellFab's own doc comment).
        expect(find.text('New todo'), findsOneWidget);
        // "No apiary" (todo-apiary-option-none) renders selected — the
        // apiary picker's own default when no `?apiaryId=` was passed.
        expect(
          find.descendant(
            of: find.byKey(const Key('todo-apiary-option-none')),
            matching: find.byIcon(Icons.radio_button_checked),
          ),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'the Apiaries tab "Actions" speed dial reveals BOTH its "Add apiary" '
      'and "New todo" options when expanded (#52, #347)',
      (tester) async {
        await _pumpShellOnApiaries(tester);

        // Collapsed: neither option is in the tree yet.
        expect(find.byKey(const Key('shell-fab-new-apiary')), findsNothing);
        expect(find.byKey(const Key('shell-fab-new-todo')), findsNothing);

        await tester.tap(find.byKey(const Key('actions-speed-dial-toggle')));
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('shell-fab-new-apiary')), findsOneWidget);
        expect(find.text('Add apiary'), findsOneWidget);
        expect(find.byKey(const Key('shell-fab-new-todo')), findsOneWidget);
        expect(find.text('New todo'), findsOneWidget);
      },
    );

    testWidgets(
      'the "Add apiary" option still navigates to the new-apiary form '
      'unchanged (regression guard)',
      (tester) async {
        await _pumpShellOnApiaries(tester);

        await tester.tap(find.byKey(const Key('actions-speed-dial-toggle')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('shell-fab-new-apiary')));
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('apiary-name-field')), findsOneWidget);
        expect(find.text('New apiary'), findsOneWidget);
      },
    );

    testWidgets(
      'tapping the Apiaries tab "New todo" option routes to the full create '
      'form (#389), with no apiary pre-selected',
      (tester) async {
        await _pumpShellOnApiaries(tester);

        await tester.tap(find.byKey(const Key('actions-speed-dial-toggle')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('shell-fab-new-todo')));
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('todo-title-field')), findsOneWidget);
        // The header title, from the pushed `todoNew` route (canGoBack is
        // now true, so the FAB itself — which also says "New todo" — is
        // gone, per _ShellFab's own doc comment).
        expect(find.text('New todo'), findsOneWidget);
        // "No apiary" (todo-apiary-option-none) renders selected — the
        // apiary picker's own default when no `?apiaryId=` was passed.
        expect(
          find.descendant(
            of: find.byKey(const Key('todo-apiary-option-none')),
            matching: find.byIcon(Icons.radio_button_checked),
          ),
          findsOneWidget,
        );
      },
    );
  });

  testWidgets(
    'the header has no back button at each tab root, but shows one after pushing into a stack',
    (tester) async {
      await _pumpShellOnApiaries(tester);

      expect(find.byKey(const Key('shell-back-button')), findsNothing);

      await tester.tap(find.byKey(const Key('actions-speed-dial-toggle')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('shell-fab-new-apiary')));
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('shell-back-button')), findsOneWidget);
      expect(find.text('New apiary'), findsOneWidget);

      await tester.tap(find.byKey(const Key('shell-back-button')));
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('shell-back-button')), findsNothing);
      expect(find.text('Apiaries'), findsWidgets);
    },
  );

  testWidgets('the header shows the sync-status pill and an account action', (
    tester,
  ) async {
    await tester.pumpWidget(_buildShellApp());
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('shell-sync-pill')), findsOneWidget);
    expect(find.text('Online'), findsOneWidget);
    expect(find.byKey(const Key('shell-account-button')), findsOneWidget);
  });

  testWidgets('tapping the sync-status pill navigates to account settings', (
    tester,
  ) async {
    await tester.pumpWidget(_buildShellApp());
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('shell-sync-pill')));
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('account-name-field')), findsOneWidget);
  });

  // No placeholder-tab test any more: Activities/Journeys/Todos have rendered
  // real content since #43/#45/#53 (see the dedicated switching-tabs test
  // above), and #658/D-35 retired the last placeholder — the Assistant tab —
  // along with its route and ComingSoonScreen. The AI assistant itself stays
  // an M8 roadmap item; only the tab that led nowhere is gone.

  testWidgets('the offline banner is hidden when sync status is online', (
    tester,
  ) async {
    await tester.pumpWidget(
      _buildShellApp(
        syncStatus: const SyncStatus(
          connectivity: SyncConnectivity.online,
          pendingCount: 0,
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('shell-offline-banner')), findsNothing);
  });

  testWidgets(
    'the offline banner shows the pending count when sync status is offline',
    (tester) async {
      await tester.pumpWidget(
        _buildShellApp(
          syncStatus: const SyncStatus(
            connectivity: SyncConnectivity.offline,
            pendingCount: 3,
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('shell-offline-banner')), findsOneWidget);
      expect(find.textContaining('3'), findsWidgets);
    },
  );

  testWidgets('the sync-status pill reflects offline with a pending count', (
    tester,
  ) async {
    await tester.pumpWidget(
      _buildShellApp(
        syncStatus: const SyncStatus(
          connectivity: SyncConnectivity.offline,
          pendingCount: 2,
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Offline · 2'), findsOneWidget);
  });

  testWidgets(
    'the sync-status pill shows "Syncing…" while an upload/download is in flight',
    (tester) async {
      await tester.pumpWidget(
        _buildShellApp(
          syncStatus: const SyncStatus(
            connectivity: SyncConnectivity.online,
            pendingCount: 1,
            syncing: true,
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Syncing…'), findsOneWidget);
    },
  );

  testWidgets('the sync-status pill shows "Waiting for better signal" when the '
      'connection-quality gate is backing off (FR-OF-3, #55)', (tester) async {
    await tester.pumpWidget(
      _buildShellApp(
        syncStatus: const SyncStatus(
          connectivity: SyncConnectivity.offline,
          pendingCount: 1,
          gateState: SyncGateState.waitingForSignal,
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Waiting for better signal'), findsOneWidget);
  });

  testWidgets(
    'the sync-status pill shows a distinct error state when the last sync '
    "attempt errored — not the same 'Offline' pill as no-signal-at-all",
    (tester) async {
      await tester.pumpWidget(
        _buildShellApp(
          syncStatus: const SyncStatus(
            connectivity: SyncConnectivity.online,
            pendingCount: 2,
            hasError: true,
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Sync error'), findsOneWidget);
      expect(find.text('Online'), findsNothing);
    },
  );

  testWidgets(
    'the offline banner shows a distinct message when offline with a sync '
    'error, not the generic offline-changes-saved-locally message',
    (tester) async {
      await tester.pumpWidget(
        _buildShellApp(
          syncStatus: const SyncStatus(
            connectivity: SyncConnectivity.offline,
            pendingCount: 2,
            hasError: true,
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('shell-offline-banner')), findsOneWidget);
      // #426: the error banner must not leak the sync technology ("PowerSync")
      // to the beekeeper — it reads as plain, non-technical copy.
      expect(
        find.text("Some changes couldn't sync yet — retrying."),
        findsOneWidget,
      );
      expect(find.textContaining('PowerSync'), findsNothing);
    },
  );

  testWidgets(
    'a superseded change surfaces a non-blocking toast notification',
    (tester) async {
      final controller = StreamController<SupersededChange>();
      addTearDown(controller.close);

      await tester.pumpWidget(
        _buildShellApp(supersededChanges: controller.stream),
      );
      await tester.pumpAndSettle();

      controller.add(
        const SupersededChange(entityType: 'apiary', entityId: 'a1'),
      );
      await tester.pump(); // deliver the ref.listen callback
      await tester.pump(); // let the SnackBar animate in

      expect(
        find.text(
          'One of your offline changes was overwritten by a newer edit.',
        ),
        findsOneWidget,
      );
    },
  );

  testWidgets(
    'a disabled sync_conflict preference suppresses the superseded toast '
    '(#82, D-24)',
    (tester) async {
      final controller = StreamController<SupersededChange>();
      addTearDown(controller.close);
      final preferences = NotificationPreferencesRepository(
        prefs: _FakeLocalPrefs(),
      )..setEnabled(notificationEventSyncConflict, false);

      await tester.pumpWidget(
        _buildShellApp(
          supersededChanges: controller.stream,
          notificationPreferences: preferences,
        ),
      );
      await tester.pumpAndSettle();

      controller.add(
        const SupersededChange(entityType: 'apiary', entityId: 'a1'),
      );
      await tester.pump();
      await tester.pump();

      expect(
        find.text(
          'One of your offline changes was overwritten by a newer edit.',
        ),
        findsNothing,
      );
    },
  );

  group('notification engine toasts (#82, D-24)', () {
    testWidgets(
      'a newly-overdue todo surfaces an in-app toast, org-wide regardless '
      'of assignee',
      (tester) async {
        const overdueTodo = Todo(
          id: 't1',
          title: 'Feed the hives',
          priority: 'medium',
          status: 'open',
          dueDate: '2020-01-01',
          assigneeId: 'someone-else',
        );

        await tester.pumpWidget(_buildShellApp(todos: [overdueTodo]));
        await tester.pumpAndSettle();

        expect(find.text('"Feed the hives" is overdue.'), findsOneWidget);
      },
    );

    testWidgets(
      'a disabled todo_due_reminder preference suppresses the todo-due toast',
      (tester) async {
        const overdueTodo = Todo(
          id: 't1',
          title: 'Feed the hives',
          priority: 'medium',
          status: 'open',
          dueDate: '2020-01-01',
        );
        final preferences = NotificationPreferencesRepository(
          prefs: _FakeLocalPrefs(),
        )..setEnabled(notificationEventTodoDueReminder, false);

        await tester.pumpWidget(
          _buildShellApp(
            todos: [overdueTodo],
            notificationPreferences: preferences,
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('"Feed the hives" is overdue.'), findsNothing);
      },
    );

    testWidgets(
      'the same overdue todo does not re-toast on a later app-open once '
      'already notified for that condition',
      (tester) async {
        const overdueTodo = Todo(
          id: 't1',
          title: 'Feed the hives',
          priority: 'medium',
          status: 'open',
          dueDate: '2020-01-01',
        );
        // The SAME dedup-backing store across both pumps — simulates the
        // durable, survives-restarts state the once-per-condition-change
        // policy depends on (#82 AC).
        final dedupPrefs = _FakeLocalPrefs();

        await tester.pumpWidget(
          _buildShellApp(
            todos: [overdueTodo],
            notificationDedupPrefs: dedupPrefs,
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('"Feed the hives" is overdue.'), findsOneWidget);

        // Tear the whole app down first (a bare placeholder widget), so the
        // next pump is a genuinely fresh `ProviderScope`/container — not an
        // in-place update of the still-live one (which would just reuse the
        // already-created `notificationCheckProvider` and never re-run its
        // check at all). This is what actually simulates "the app reopened".
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pumpAndSettle();

        // A second "app open": same underlying dedup state, unchanged todo.
        await tester.pumpWidget(
          _buildShellApp(
            todos: [overdueTodo],
            notificationDedupPrefs: dedupPrefs,
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('"Feed the hives" is overdue.'), findsNothing);
      },
    );
  });

  group('master notification switch gates delivery (#500, FR-ST-1, D-24)', () {
    testWidgets(
      'the master switch off suppresses the real-time sync-conflict toast '
      'even though the sync_conflict preference is enabled',
      (tester) async {
        final controller = StreamController<SupersededChange>();
        addTearDown(controller.close);
        final settings = NotificationSettingsRepository(
          prefs: _FakeLocalPrefs(),
        )..setNotificationsEnabled(false);

        await tester.pumpWidget(
          _buildShellApp(
            supersededChanges: controller.stream,
            notificationSettings: settings,
          ),
        );
        await tester.pumpAndSettle();

        controller.add(
          const SupersededChange(entityType: 'apiary', entityId: 'a1'),
        );
        await tester.pump();
        await tester.pump();

        expect(
          find.text(
            'One of your offline changes was overwritten by a newer edit.',
          ),
          findsNothing,
        );
      },
    );

    testWidgets(
      'the master switch off suppresses the polled todo-due toast even '
      'though its per-event preference is enabled',
      (tester) async {
        const overdueTodo = Todo(
          id: 't1',
          title: 'Feed the hives',
          priority: 'medium',
          status: 'open',
          dueDate: '2020-01-01',
        );
        final settings = NotificationSettingsRepository(
          prefs: _FakeLocalPrefs(),
        )..setNotificationsEnabled(false);

        await tester.pumpWidget(
          _buildShellApp(todos: [overdueTodo], notificationSettings: settings),
        );
        await tester.pumpAndSettle();

        expect(find.text('"Feed the hives" is overdue.'), findsNothing);
      },
    );

    testWidgets(
      'a condition that arose while the master switch was off does not '
      'flood on re-enable — the dedup state kept tracking it while muted',
      (tester) async {
        const overdueTodo = Todo(
          id: 't1',
          title: 'Feed the hives',
          priority: 'medium',
          status: 'open',
          dueDate: '2020-01-01',
        );
        final settingsPrefs = _FakeLocalPrefs();
        final dedupPrefs = _FakeLocalPrefs();
        final settings = NotificationSettingsRepository(prefs: settingsPrefs)
          ..setNotificationsEnabled(false);

        // First "app open" while muted: the overdue condition is newly true
        // but must not surface, and its dedup state must still be recorded.
        await tester.pumpWidget(
          _buildShellApp(
            todos: [overdueTodo],
            notificationSettings: settings,
            notificationDedupPrefs: dedupPrefs,
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('"Feed the hives" is overdue.'), findsNothing);

        // Re-enable, then simulate a fresh app open (a genuinely new
        // ProviderScope, per the existing dedup-persistence test's own
        // rationale above).
        NotificationSettingsRepository(prefs: settingsPrefs)
            .setNotificationsEnabled(true);
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pumpAndSettle();

        await tester.pumpWidget(
          _buildShellApp(
            todos: [overdueTodo],
            notificationSettings: NotificationSettingsRepository(
              prefs: settingsPrefs,
            ),
            notificationDedupPrefs: dedupPrefs,
          ),
        );
        await tester.pumpAndSettle();

        // The condition (this todo's overdue bucket) didn't change while
        // muted, so re-enabling must not retroactively flood it.
        expect(find.text('"Feed the hives" is overdue.'), findsNothing);
      },
    );
  });

  group('needs-fix banner (#379: replaces the one-shot rejected-change toast — '
      'see app_shell.dart\'s _listenForSyncToasts doc for why)', () {
    testWidgets('is hidden when nothing needs fixing', (tester) async {
      await tester.pumpWidget(_buildShellApp(needsFixCount: 0));
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('shell-needs-fix-banner')), findsNothing);
    });

    testWidgets(
      'shows the rejected-changes notice when something needs fixing',
      (tester) async {
        await tester.pumpWidget(_buildShellApp(needsFixCount: 2));
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('shell-needs-fix-banner')), findsOneWidget);
        expect(
          find.text('One of your changes was rejected and needs fixing.'),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'auto-clears the moment the count drops to zero — no reload needed '
      '(#379\'s stale-banner regression: the old toast never hid itself '
      'on its own)',
      (tester) async {
        final controller = StreamController<int>();
        addTearDown(controller.close);
        controller.add(1);

        await tester.pumpWidget(
          _buildShellApp(needsFixCountStream: controller.stream),
        );
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell-needs-fix-banner')), findsOneWidget);

        controller.add(0);
        await tester.pump();
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('shell-needs-fix-banner')), findsNothing);
      },
    );

    testWidgets(
      'tapping the banner\'s Fix action navigates to the needs-fix list '
      'from a non-default tab (#379: the old toast\'s Fix action captured '
      'the tab-active-at-toast-time context and went stale off it)',
      (tester) async {
        await tester.pumpWidget(_buildShellApp(needsFixCount: 1));
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const Key('shell-tab-journeys')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell-needs-fix-banner')), findsOneWidget);

        await tester.tap(find.byKey(const Key('shell-needs-fix-banner-fix')));
        await tester.pumpAndSettle();

        // Left the shell entirely, landed on the standalone needs-fix
        // screen (its own empty state here — the fake repository backing
        // it in this harness has no rows).
        expect(find.byKey(const Key('shell-bottom-nav')), findsNothing);
        expect(find.byKey(const Key('needs-fix-empty')), findsOneWidget);
      },
    );
  });

  testWidgets('the account button is badged with the needs-fix count', (
    tester,
  ) async {
    await tester.pumpWidget(_buildShellApp(needsFixCount: 3));
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('shell-needs-fix-badge')), findsOneWidget);
    expect(
      find.descendant(
        of: find.byKey(const Key('shell-needs-fix-badge')),
        matching: find.text('3'),
      ),
      findsOneWidget,
    );
  });

  testWidgets(
    'a sync-status change does not force AppShell.build() to reconstruct '
    'unrelated chrome (the bottom nav) — HIGH-4: syncStatusProvider must be '
    'watched by the smaller widget that needs it (_ShellHeader/'
    '_OfflineBanner), not threaded through AppShell.build() itself',
    (tester) async {
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            isAuthenticatedProvider.overrideWithValue(true),
            deviceLocationServiceProvider.overrideWithValue(
              const FakeDeviceLocationService(),
            ),
            apiariesStreamProvider.overrideWith(
              (ref) => Stream.value(const []),
            ),
            // Tasks is the landing tab now (#427, D-29) — stub its stream so
            // the shell renders its home hermetically here too.
            todosStreamProvider.overrideWith(
              (ref) => Stream.value(const <Todo>[]),
            ),
            profileProvider.overrideWith(_CompleteProfileController.new),
            organizationProvider.overrideWith(
              _ExistingOrganizationController.new,
            ),
            // Dynamic (unlike overrideWithValue) so the test can push a new
            // value after the initial pump.
            syncStatusProvider.overrideWith(
              (ref) => ref.watch(_testSyncStatus),
            ),
            supersededNotificationProvider.overrideWith(
              (ref) => const Stream.empty(),
            ),
            rejectedNotificationProvider.overrideWith(
              (ref) => const Stream.empty(),
            ),
            syncNeedsFixCountProvider.overrideWith((ref) => Stream.value(0)),
          ],
          child: const BeekeepingitApp(),
        ),
      );
      await tester.pumpAndSettle();

      // AppShell.build() constructs a brand-new (non-const) NavigationBar
      // every time it runs, so capturing the mounted widget instance and
      // comparing identity across a provider change tells us whether
      // AppShell.build() itself re-ran — a widget-tree-observable proxy for
      // "did the whole shell rebuild", with no test-only instrumentation
      // needed in production code.
      final navBefore = tester.widget<NavigationBar>(
        find.byKey(const Key('shell-bottom-nav')),
      );
      final container = ProviderScope.containerOf(
        tester.element(find.byType(BeekeepingitApp)),
      );

      container.read(_testSyncStatus.notifier).state = const SyncStatus(
        connectivity: SyncConnectivity.offline,
        pendingCount: 3,
        hasError: true,
      );
      await tester.pump();

      final navAfter = tester.widget<NavigationBar>(
        find.byKey(const Key('shell-bottom-nav')),
      );
      expect(
        identical(navBefore, navAfter),
        isTrue,
        reason:
            'AppShell.build() re-ran (a new NavigationBar instance was '
            'constructed) even though nothing it directly needs changed — '
            'syncStatusProvider is being watched too high up the tree',
      );

      // Sanity: the new status DID reach the widgets that are actually
      // supposed to react to it.
      expect(find.byKey(const Key('shell-offline-banner')), findsOneWidget);
      expect(find.text('Sync error'), findsOneWidget);
    },
  );

  group('desktop navigation rail (#650, FR-UX-2)', () {
    // Each destination's KEYED widget under the rail is the label
    // (KeyedSubtree), not the destination itself — [NavigationRailDestination]
    // takes no `key` param at all. Rendered under `labelType.all`, the label
    // is stable across selection (unlike `icon`, which the destination swaps
    // for `selectedIcon`), and it sits inside the destination's own ink well,
    // so `tester.tap` on it still selects the destination.
    for (final (locale, portuguese, labels) in const [
      (
        Locale('en'),
        false,
        (
          apiaries: 'Apiaries',
          activities: 'Activities',
          home: 'Home',
          journeys: 'Journeys',
          todos: 'Todos',
        ),
      ),
      // PT labels are longer than EN — run the same group in both locales.
      // This does NOT assert against silent ellipsis clipping (Flutter's
      // default `Text` under `labelType.all` softWraps rather than
      // truncating — navigation_rail.dart sets no `overflow`/`maxLines`, and
      // neither does this app's theme, so there is no ellipsis mechanism
      // active today to silently swallow part of a label). What this DOES
      // catch: `pumpAndSettle` fails loudly on a `RenderFlex` overflow
      // (yellow/black stripes) if a longer PT label ever needed more room
      // than the destination reserves, and `find.text(label)` pins the exact
      // full string once rendered, catching a build-side truncation (e.g. a
      // future explicit `overflow: ellipsis`) at the WIDGET level. Neither
      // check would catch clipping introduced purely at the RENDER/paint
      // level (a genuine `TextOverflow.ellipsis` visually shortening an
      // otherwise-intact widget) — that would need a `RenderParagraph`-level
      // assertion this test does not make.
      (
        Locale('pt'),
        true,
        (
          apiaries: 'Apiários',
          activities: 'Atividades',
          home: 'Início',
          journeys: 'Jornadas',
          todos: 'Tarefas',
        ),
      ),
    ]) {
      group('in ${locale.languageCode}', () {
        testWidgets(
          'the rail renders beside the content at 1280 wide, and the bottom '
          'nav does not',
          (tester) async {
            useViewport(tester, size: kDesktopViewport);
            await tester.pumpWidget(_buildShellApp(portuguese: portuguese));
            await tester.pumpAndSettle();

            expect(find.byKey(const Key('shell-nav-rail')), findsOneWidget);
            expect(find.byKey(const Key('shell-bottom-nav')), findsNothing);
            expect(find.byType(NavigationBar), findsNothing);
          },
        );

        testWidgets(
          'presents all five D-35 destinations in order, Home at index 2',
          (tester) async {
            useViewport(tester, size: kDesktopViewport);
            await tester.pumpWidget(_buildShellApp(portuguese: portuguese));
            await tester.pumpAndSettle();

            final rail = tester.widget<NavigationRail>(
              find.byKey(const Key('shell-nav-rail')),
            );
            expect(
              rail.destinations
                  .map((destination) => (destination.label as KeyedSubtree).key)
                  .toList(),
              const [
                Key('shell-tab-apiaries'),
                Key('shell-tab-activities'),
                Key('shell-tab-home'),
                Key('shell-tab-journeys'),
                Key('shell-tab-todos'),
              ],
            );
            expect(rail.selectedIndex, 2);
          },
        );

        testWidgets(
          'tapping shell-tab-journeys switches the branch and the header '
          'title',
          (tester) async {
            useViewport(tester, size: kDesktopViewport);
            await tester.pumpWidget(_buildShellApp(portuguese: portuguese));
            await tester.pumpAndSettle();

            await tester.tap(find.byKey(const Key('shell-tab-journeys')));
            await tester.pumpAndSettle();

            final rail = tester.widget<NavigationRail>(
              find.byKey(const Key('shell-nav-rail')),
            );
            expect(rail.selectedIndex, 3);
            expect(find.text(labels.journeys), findsWidgets);
          },
        );

        testWidgets(
          'every rail destination meets the 44x44 minimum tap target (D-18)',
          (tester) async {
            useViewport(tester, size: kDesktopViewport);
            await tester.pumpWidget(_buildShellApp(portuguese: portuguese));
            await tester.pumpAndSettle();

            for (final route in const [
              'apiaries',
              'activities',
              'home',
              'journeys',
              'todos',
            ]) {
              // NavigationRail wraps each destination's tap area in its own
              // private `_IndicatorInkWell` (an unexported InkResponse
              // subtype), so `find.byType(InkResponse)` — an exact-type
              // match — finds nothing; `is InkResponse` matches the subtype.
              expectMinTapTarget(
                tester,
                find.ancestor(
                  of: find.byKey(Key('shell-tab-$route')),
                  matching: find.byWidgetPredicate(
                    (widget) => widget is InkResponse,
                  ),
                ),
              );
            }
          },
        );

        testWidgets('each destination announces its label and selected state', (
          tester,
        ) async {
          useViewport(tester, size: kDesktopViewport);
          await tester.pumpWidget(_buildShellApp(portuguese: portuguese));
          await tester.pumpAndSettle();

          // Live-semantics assertion on the COMPILED tree — this is the
          // rail's first live-semantics coverage, matching the bottom bar's
          // own equivalent test below. It was NOT always possible: a
          // confirmed, reproducible Flutter framework defect
          // (https://github.com/flutter/flutter/issues/55758, tracked for
          // this repo as #800) drops the ENTIRE compiled `SemanticsNode`
          // subtree of a widget sharing a `Row` with a sibling `Navigator`
          // when painted before it — exactly the rail's original arrangement
          // here. `AppShell.build`'s own doc comment on this Row explains the
          // fix (`Semantics(container: true, ...)` around the content) this
          // test now depends on; do not remove that wrap.
          for (final entry in <String, (String, bool)>{
            'apiaries': (labels.apiaries, false),
            'activities': (labels.activities, false),
            'home': (labels.home, true),
            'journeys': (labels.journeys, false),
            'todos': (labels.todos, false),
          }.entries) {
            final (label, selected) = entry.value;
            final semantics = tester.getSemantics(
              find.byKey(Key('shell-tab-${entry.key}')),
            );
            expect(
              semantics.label,
              startsWith(label),
              reason:
                  'shell-tab-${entry.key} label was "${semantics.label}" '
                  '(NavigationRailDestination appends its own "Tab X of Y" '
                  'suffix, localization-dependent — only the label prefix is '
                  'pinned here)',
            );
            expect(
              semantics.getSemanticsData().flagsCollection.isSelected ==
                  Tristate.isTrue,
              selected,
              reason: 'shell-tab-${entry.key} selected flag',
            );
          }
        });
      });
    }

    testWidgets('keyboard Tab order reaches every rail destination, grouped '
        'contiguously, and the semantics workaround does not disturb it '
        '(#650)', (tester) async {
      useViewport(tester, size: kDesktopViewport);
      await tester.pumpWidget(_buildShellApp());
      await tester.pumpAndSettle();

      // This is the coordinator's stated open risk on the
      // `Semantics(container: true, ...)` workaround (AppShell.build's own
      // doc on this Row): a rail reachable by screen reader but
      // unreachable — or scrambled — by keyboard would not be an
      // improvement. It is not, empirically: `Semantics` annotations and
      // `FocusTraversalPolicy` are separate subsystems (one drives the
      // accessibility tree, the other drives `FocusNode` traversal), and
      // removing the wrap and re-running this exact test reproduces an
      // IDENTICAL region sequence to the one asserted below — the
      // workaround changes what screen readers see, nothing about what
      // Tab visits or in what order.
      final railRect = tester.getRect(find.byKey(const Key('shell-nav-rail')));
      final headerBottom = tester
          .getRect(find.byKey(const Key('shell-sync-pill')))
          .bottom;

      String classify(Rect rect) {
        if (rect.top < headerBottom) return 'header';
        if (rect.left < railRect.right) return 'rail';
        return 'content';
      }

      // Walk one full traversal cycle (generously bounded so a genuine
      // scramble/loop fails loudly instead of hanging).
      final regions = <String>[];
      Rect? firstRect;
      for (var i = 0; i < 20; i++) {
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.pump();
        final renderObject = FocusManager.instance.primaryFocus?.context
            ?.findRenderObject();
        if (renderObject is! RenderBox || !renderObject.attached) continue;
        final rect =
            renderObject.localToGlobal(Offset.zero) & renderObject.size;
        if (firstRect == null) {
          firstRect = rect;
        } else if (rect == firstRect) {
          break; // back to the start — one full cycle done.
        }
        regions.add(classify(rect));
      }

      // The core requirement: the rail must be reachable by keyboard at
      // all, not just by screen reader.
      final railCount = regions.where((region) => region == 'rail').length;
      expect(
        railCount,
        5,
        reason:
            'expected all 5 rail destinations to receive keyboard focus '
            'in one Tab cycle; got regions: $regions',
      );

      // And grouped together, not interleaved with header/content — an
      // interleaved order would mean Tab bounces in and out of the rail,
      // which is confusing to navigate even if every destination is
      // technically reachable.
      final firstRailIndex = regions.indexOf('rail');
      final lastRailIndex = regions.lastIndexOf('rail');
      expect(
        lastRailIndex - firstRailIndex + 1,
        railCount,
        reason:
            'rail destinations must be contiguous in Tab order, not '
            'interleaved with other chrome: $regions',
      );
    });

    testWidgets('the bottom nav renders at 800x600 and the rail does not — the '
        'boundary guard that keeps the rest of the suite honest below '
        '${BrandDimens.breakpointExpanded} (BrandDimens.breakpointExpanded)', (
      tester,
    ) async {
      expect(
        800,
        lessThan(BrandDimens.breakpointExpanded),
        reason:
            'this guard only proves anything if 800x600 (the default '
            'widget-test surface every other shell test implicitly uses) '
            'is genuinely below the breakpoint',
      );

      useViewport(tester, size: const Size(800, 600));
      await tester.pumpWidget(_buildShellApp());
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('shell-bottom-nav')), findsOneWidget);
      expect(find.byKey(const Key('shell-nav-rail')), findsNothing);
      expect(find.byType(NavigationRail), findsNothing);
    });

    testWidgets(
      'the bottom nav destinations announce their label and selected state '
      'at 800x600 (D-18) — this shell had no live-semantics coverage at all '
      "before #650; confirmed NOT affected by the rail's Row/Navigator "
      'defect above, since Scaffold composites bottomNavigationBar after '
      'body rather than as a Row sibling of it',
      (tester) async {
        useViewport(tester, size: const Size(800, 600));
        await tester.pumpWidget(_buildShellApp());
        await tester.pumpAndSettle();

        for (final entry in <String, (String, bool)>{
          'apiaries': ('Apiaries', false),
          'activities': ('Activities', false),
          'home': ('Home', true),
          'journeys': ('Journeys', false),
          'todos': ('Todos', false),
        }.entries) {
          final (label, selected) = entry.value;
          // getSemantics on the COMPILED tree (not the widget config) — the
          // point of this test is that it actually works here, unlike the
          // rail's equivalent above.
          final semantics = tester.getSemantics(
            find.byKey(Key('shell-tab-${entry.key}')),
          );
          expect(
            semantics.label,
            startsWith(label),
            reason:
                'shell-tab-${entry.key} label was "${semantics.label}" '
                '(NavigationDestination appends its own "Tab X of Y" suffix, '
                'localization-dependent — only the label prefix is pinned '
                'here)',
          );
          expect(
            semantics.getSemanticsData().flagsCollection.isSelected ==
                Tristate.isTrue,
            selected,
            reason: 'shell-tab-${entry.key} selected flag',
          );
        }
      },
    );
  });

  group('the header is readable (#1076, FR-AX-1, D-18)', () {
    const failed = SyncStatus(
      connectivity: SyncConnectivity.offline,
      pendingCount: 2,
      hasError: true,
    );

    for (final brightness in Brightness.values) {
      testWidgets('failed-sync and needs-fix signs in ${brightness.name}', (
        tester,
      ) async {
        tester.platformDispatcher.platformBrightnessTestValue = brightness;
        addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
        await tester.pumpWidget(
          _buildShellApp(syncStatus: failed, needsFixCount: 3),
        );
        await tester.pumpAndSettle();

        final header = tester
            .widget<Material>(
              find
                  .descendant(
                    of: find.byType(AppBar),
                    matching: find.byType(Material),
                  )
                  .first,
            )
            .color!;

        final dot = tester
            .widgetList<Container>(
              find.descendant(
                of: find.byKey(const Key('shell-sync-pill')),
                matching: find.byType(Container),
              ),
            )
            .map((container) => container.decoration)
            .whereType<BoxDecoration>()
            .single
            .color!;
        final pill = Color.alphaBlend(
          BrandTokens.paper.withValues(alpha: 0.12),
          header,
        );
        expect(
          contrastRatio(dot, pill),
          greaterThanOrEqualTo(3),
          reason: 'dot',
        );

        for (final (banner, icon) in [
          ('shell-offline-banner', Icons.error_outline),
          ('shell-needs-fix-banner', Icons.sync_problem_outlined),
        ]) {
          final drawn = tester.widget<Icon>(
            find.descendant(
              of: find.byKey(Key(banner)),
              matching: find.byIcon(icon),
            ),
          );
          final ground = tester
              .widget<Container>(find.byKey(Key(banner)))
              .color!;
          expect(
            contrastRatio(drawn.color!, ground),
            greaterThanOrEqualTo(3),
            reason: banner,
          );
        }

        final badge = find.byKey(const Key('shell-needs-fix-badge'));
        final fill = tester
            .widgetList<Container>(
              find.descendant(of: badge, matching: find.byType(Container)),
            )
            .map((container) => container.decoration)
            .whereType<ShapeDecoration>()
            .single
            .color!;
        expect(
          contrastRatio(fill, header),
          greaterThanOrEqualTo(3),
          reason: 'badge on the header',
        );
        expect(
          contrastRatio(textColor(tester, find.text('3')), fill),
          greaterThanOrEqualTo(4.5),
          reason: 'badge digits',
        );
      });
    }

    testWidgets('the badge stays inside the header at a large count and 2x '
        'text, and only the tooltip says the number', (tester) async {
      tester.platformDispatcher.textScaleFactorTestValue = 2;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      await tester.pumpWidget(_buildShellApp(needsFixCount: 120));
      await tester.pumpAndSettle();

      final bar = tester.getRect(find.byType(AppBar));
      final label = tester.getRect(find.text('9+'));
      expect(bar.expandToInclude(label), bar);
      expect(find.bySemanticsLabel(RegExp(r'9\+')), findsNothing);
      expect(
        tester
            .widget<IconButton>(find.byKey(const Key('shell-account-button')))
            .tooltip,
        contains('120'),
      );
    });

    testWidgets('the bee leads the header on a tab root, and the back arrow '
        'takes its place on a pushed screen (#1079)', (tester) async {
      await _pumpShellOnApiaries(tester);

      final bee = find.descendant(
        of: find.byType(AppBar),
        matching: find.byType(BrandMark),
      );
      expect(tester.getSize(bee), const Size(28, 28));
      expect(find.byKey(const Key('shell-back-button')), findsNothing);

      GoRouter.of(tester.element(bee)).go('/apiaries/new');
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('shell-back-button')), findsOneWidget);
      expect(bee, findsNothing);
    });

    testWidgets('the screen title is 22 px semibold', (tester) async {
      await tester.pumpWidget(_buildShellApp());
      await tester.pumpAndSettle();

      final title = tester.widget<RichText>(
        find.descendant(
          of: find.descendant(
            of: find.byType(AppBar),
            matching: find.text('Home'),
          ),
          matching: find.byType(RichText),
        ),
      );
      expect(title.text.style!.fontSize, 22);
      expect(title.text.style!.fontWeight, FontWeight.w600);
    });

    group('on a narrow phone the sync pill is an icon', () {
      setUpAll(() async {
        await (FontLoader('Playfair Display')..addFont(
              rootBundle.load(
                'fonts/PlayfairDisplay/PlayfairDisplay-SemiBold.ttf',
              ),
            ))
            .load();
      });

      const states = <String, (SyncStatus, IconData, String)>{
        'waiting': (
          SyncStatus(
            connectivity: SyncConnectivity.offline,
            pendingCount: 1,
            gateState: SyncGateState.waitingForSignal,
          ),
          Icons.hourglass_empty,
          'aguardar',
        ),
        'error': (failed, Icons.error_outline, 'Erro'),
        'syncing': (
          SyncStatus(
            connectivity: SyncConnectivity.online,
            pendingCount: 1,
            syncing: true,
          ),
          Icons.sync,
          'sincronizar',
        ),
        'online': (
          SyncStatus(connectivity: SyncConnectivity.online, pendingCount: 0),
          Icons.cloud_done_outlined,
          'Online',
        ),
        'offline': (
          SyncStatus(connectivity: SyncConnectivity.offline, pendingCount: 0),
          Icons.cloud_off_outlined,
          'Offline',
        ),
      };

      for (final width in [320.0, 360.0]) {
        for (final scale in [1.0, 2.0]) {
          for (final MapEntry(key: name, value: (status, icon, word))
              in states.entries) {
            testWidgets('$name at ${width.round()}px, text ${scale}x', (
              tester,
            ) async {
              // Tall, so that the header is what is judged: the list under it
              // overflows a short screen at 2x text.
              tester.view.physicalSize = Size(width, 1400);
              tester.view.devicePixelRatio = 1;
              tester.platformDispatcher.textScaleFactorTestValue = scale;
              addTearDown(tester.view.reset);
              addTearDown(
                tester.platformDispatcher.clearTextScaleFactorTestValue,
              );
              await tester.pumpWidget(
                _buildShellApp(syncStatus: status, portuguese: true),
              );
              await tester.pumpAndSettle();
              await tester.tap(find.byKey(const Key('shell-tab-activities')));
              await tester.pumpAndSettle();

              expect(tester.takeException(), isNull);
              final pill = find.byKey(const Key('shell-sync-pill'));
              expect(
                find.descendant(of: pill, matching: find.byIcon(icon)),
                findsOneWidget,
              );
              expect(
                find.descendant(of: pill, matching: find.byType(Text)),
                findsNothing,
              );
              expect(tester.getSize(pill).width, greaterThanOrEqualTo(48));
              expect(tester.getSize(pill).height, greaterThanOrEqualTo(48));
              expect(
                tester
                    .widget<Tooltip>(
                      find.descendant(of: pill, matching: find.byType(Tooltip)),
                    )
                    .message,
                contains(word),
              );
              expect(find.bySemanticsLabel(RegExp(word)), findsWidgets);
              if (scale == 1) {
                final title = tester.renderObject<RenderParagraph>(
                  find.descendant(
                    of: find.descendant(
                      of: find.byType(AppBar),
                      matching: find.text('Atividades'),
                    ),
                    matching: find.byType(RichText),
                  ),
                );
                // As painted: a title that does not fit is drawn smaller.
                final painted =
                    title.localToGlobal(Offset(title.size.width, 0)).dx -
                    title.localToGlobal(Offset.zero).dx;
                expect(
                  painted,
                  greaterThanOrEqualTo(
                    title.getMaxIntrinsicWidth(double.infinity) - 0.5,
                  ),
                  reason: 'the title is cut or shrunk',
                );
              }
            });
          }
        }
      }
    });
  });
}
