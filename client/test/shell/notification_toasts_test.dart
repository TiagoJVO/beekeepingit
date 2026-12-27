/// A batch of engine notifications survives the confirmations raised while it
/// plays (#821, D-24, FR-UX-1), and never outlives the session it belongs to
/// (NFR-SEC-1).
library;

import 'dart:async';

import 'package:beekeepingit_client/app.dart';
import 'package:beekeepingit_client/core/auth/auth_controller.dart';
import 'package:beekeepingit_client/core/geo/device_location.dart';
import 'package:beekeepingit_client/core/storage/local_prefs.dart';
import 'package:beekeepingit_client/core/widgets/app_toast.dart';
import 'package:beekeepingit_client/features/apiaries/apiaries_repository.dart';
import 'package:beekeepingit_client/features/notifications/notification_check_provider.dart';
import 'package:beekeepingit_client/features/notifications/notification_dedup_store.dart';
import 'package:beekeepingit_client/features/notifications/notification_feed_provider.dart';
import 'package:beekeepingit_client/features/notifications/notification_models.dart';
import 'package:beekeepingit_client/features/notifications/notification_preferences_repository.dart';
import 'package:beekeepingit_client/features/organization/organization_repository.dart';
import 'package:beekeepingit_client/features/profile/profile_repository.dart';
import 'package:beekeepingit_client/features/settings/notification_settings_repository.dart';
import 'package:beekeepingit_client/features/sync/sync_rejected_repository.dart';
import 'package:beekeepingit_client/features/todos/todos_repository.dart';
import 'package:beekeepingit_client/shell/app_shell.dart';
import 'package:beekeepingit_client/shell/sync_status.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import '../widget_test.dart' show FakeDeviceLocationService;

class _Profile extends ProfileController {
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

class _Organization extends OrganizationController {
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

const _batch = [
  TodoDueAppNotification(
    todoId: 'Alpha',
    title: 'Alpha',
    bucket: TodoDueBucket.overdue,
  ),
  TodoDueAppNotification(
    todoId: 'Bravo',
    title: 'Bravo',
    bucket: TodoDueBucket.overdue,
  ),
  TodoDueAppNotification(
    todoId: 'Charlie',
    title: 'Charlie',
    bucket: TodoDueBucket.overdue,
  ),
];
const _confirmation = 'Apiary saved';

/// A signed-in controller whose session the test can end.
class _Auth extends AuthController {
  _Auth(this.anothers);

  /// Whether the stored session is now somebody else's.
  final bool Function() anothers;

  @override
  Future<AuthSession?> build() async => AuthSession(
    accessToken: 'access',
    refreshToken: 'refresh',
    idToken: 'id',
    expiresAt: DateTime.utc(2100),
  );

  void end() => state = const AsyncData(null);

  @override
  bool isStoredForAnother(String? subject) => anothers();
}

class _MemoryPrefs implements LocalPrefs {
  final values = <String, String>{};

  @override
  String? read(String key) => values[key];

  @override
  void write(String key, String value) {
    if (failWrites) throw StateError('storage refused the write');
    values[key] = value;
  }

  bool failWrites = false;

  @override
  void remove(String key) => values.remove(key);
}

void main() {
  late StreamController<SupersededChange> conflicts;
  late _MemoryPrefs prefs;
  late bool anothers;

  setUp(() {
    conflicts = StreamController<SupersededChange>.broadcast();
    prefs = _MemoryPrefs();
    anothers = false;
  });
  tearDown(() => conflicts.close());

  Widget app() => ProviderScope(
    overrides: [
      authControllerProvider.overrideWith(() => _Auth(() => anothers)),
      deviceLocationServiceProvider.overrideWithValue(
        const FakeDeviceLocationService(),
      ),
      apiariesStreamProvider.overrideWith(
        (ref) => Stream.value(const <Apiary>[]),
      ),
      todosStreamProvider.overrideWith((ref) => Stream.value(const <Todo>[])),
      // The engine's own check is not under test; the feed is published to
      // directly.
      notificationCheckProvider.overrideWithValue(null),
      notificationDedupStoreProvider.overrideWithValue(
        NotificationDedupStore(prefs: prefs),
      ),
      notificationPreferencesRepositoryProvider.overrideWithValue(
        NotificationPreferencesRepository(),
      ),
      notificationSettingsRepositoryProvider.overrideWithValue(
        NotificationSettingsRepository(),
      ),
      profileProvider.overrideWith(_Profile.new),
      organizationProvider.overrideWith(_Organization.new),
      syncStatusProvider.overrideWithValue(
        const SyncStatus(
          connectivity: SyncConnectivity.online,
          pendingCount: 0,
        ),
      ),
      supersededNotificationProvider.overrideWith((ref) => conflicts.stream),
      rejectedNotificationProvider.overrideWith((ref) => const Stream.empty()),
      syncNeedsFixCountProvider.overrideWith((ref) => Stream.value(0)),
    ],
    child: const BeekeepingitApp(),
  );

  ProviderContainer containerOf(WidgetTester tester) =>
      ProviderScope.containerOf(tester.element(find.byType(BeekeepingitApp)));

  void endSession(WidgetTester tester) =>
      (containerOf(tester).read(authControllerProvider.notifier) as _Auth)
          .end();

  /// Publishes the batch and leaves the first notice on screen.
  Future<void> publish(WidgetTester tester) async {
    await tester.pumpWidget(app());
    await tester.pumpAndSettle();
    containerOf(tester).read(notificationFeedProvider.notifier).publish(_batch);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
  }

  /// Every toast text in the order it first appears, one entry per appearance,
  /// until the queue has played out.
  Future<List<String>> playOut(WidgetTester tester) async {
    final shown = <String>[];
    String? last;
    for (var step = 0; step < 300; step++) {
      await tester.pump(const Duration(milliseconds: 100));
      final texts = find.descendant(
        of: find.byType(SnackBar),
        matching: find.byType(Text),
      );
      final current = texts.evaluate().isEmpty
          ? null
          : tester.widget<Text>(texts.first).data;
      if (current != null && current != last) shown.add(current);
      last = current;
    }
    return shown;
  }

  int count(List<String> shown, String part) =>
      shown.where((text) => text.contains(part)).length;

  /// A confirmation raised [after] the first notice was published.
  Future<List<String>> interrupt(WidgetTester tester, Duration after) async {
    await publish(tester);
    await tester.pump(after - const Duration(milliseconds: 100));
    showAppToast(
      ScaffoldMessenger.of(tester.element(find.byType(AppShell))),
      _confirmation,
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.text(_confirmation), findsOneWidget);
    return playOut(tester);
  }

  // Just after the entrance animation, and well into its time on screen:
  // neither notice has been read out, so it is still owed.
  for (final after in const [
    Duration(milliseconds: 300),
    Duration(seconds: 2),
  ]) {
    testWidgets('a confirmation appears at once and the notices follow, the '
        'interrupted one too (after ${after.inMilliseconds} ms)', (
      tester,
    ) async {
      final shown = await interrupt(tester, after);

      expect(shown.first, _confirmation);
      expect(count(shown, 'Alpha'), 1, reason: '$shown');
      expect(count(shown, 'Bravo'), 1, reason: '$shown');
      expect(count(shown, 'Charlie'), 1, reason: '$shown');
    });
  }

  testWidgets('a notice that ran its time is not repeated', (tester) async {
    await publish(tester);
    final shown = await playOut(tester);

    showAppToast(
      ScaffoldMessenger.of(tester.element(find.byType(AppShell))),
      _confirmation,
    );
    expect(await playOut(tester), [_confirmation], reason: '$shown');
  });

  testWidgets('a swiped-away notice is not repeated', (tester) async {
    await publish(tester);
    await tester.pump(const Duration(seconds: 1));

    await tester.drag(find.byType(SnackBar), const Offset(0, 100));
    await tester.pump(const Duration(seconds: 1));
    showAppToast(
      ScaffoldMessenger.of(tester.element(find.byType(AppShell))),
      _confirmation,
    );

    final shown = await playOut(tester);
    expect(count(shown, 'Alpha'), 0, reason: '$shown');
    expect(count(shown, 'Bravo'), 1, reason: '$shown');
  });

  testWidgets('a sync-conflict toast does not discard the batch', (
    tester,
  ) async {
    await publish(tester);
    await tester.pump(const Duration(seconds: 1));

    conflicts.add(const SupersededChange(entityType: 'apiary', entityId: 'a1'));
    await tester.pump();

    final shown = await playOut(tester);
    expect(count(shown, 'Bravo'), 1, reason: '$shown');
    expect(count(shown, 'Charlie'), 1, reason: '$shown');
  });

  testWidgets('two confirmations in a row do not repeat a notice', (
    tester,
  ) async {
    await publish(tester);
    await tester.pump(const Duration(seconds: 1));
    final messenger = ScaffoldMessenger.of(
      tester.element(find.byType(AppShell)),
    );

    showAppToast(messenger, 'first');
    showAppToast(messenger, _confirmation);

    final shown = await playOut(tester);
    expect(count(shown, 'Bravo'), 1, reason: '$shown');
    expect(count(shown, 'Charlie'), 1, reason: '$shown');
  });

  testWidgets('sign-out leaves no notice behind', (tester) async {
    await publish(tester);
    await tester.pump(const Duration(seconds: 1));

    endSession(tester);
    await tester.pumpAndSettle();
    expect(find.byType(SnackBar), findsNothing);

    // The next person's first confirmation must not bring them back.
    showAppToast(
      ScaffoldMessenger.of(tester.element(find.byType(Scaffold).first)),
      _confirmation,
    );
    final shown = await playOut(tester);
    for (final title in ['Alpha', 'Bravo', 'Charlie']) {
      expect(count(shown, title), 0, reason: '$shown');
    }
  });

  /// What the engine records once it has delivered [_batch], plus one older
  /// notice the user has long since seen.
  void recordDelivered() => NotificationDedupStore(prefs: prefs).write(
    const NotificationDedupState(
      todoDueBuckets: {
        'Alpha': 'overdue',
        'Bravo': 'overdue',
        'Charlie': 'overdue',
        'Old': 'overdue',
      },
      notifiedSyncFailureIds: {'op1'},
    ),
  );

  Set<String> recorded() =>
      NotificationDedupStore(prefs: prefs).read().todoDueBuckets.keys.toSet();

  /// The first notice has run its time and the second is on screen.
  Future<void> playFirstNotice(WidgetTester tester) async {
    await publish(tester);
    recordDelivered();
    for (var step = 0; step < 60; step++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(find.textContaining('Bravo'), findsOneWidget);
  }

  testWidgets('a session that ends on its own forgets only the notices not '
      'yet seen', (tester) async {
    await playFirstNotice(tester);

    endSession(tester);
    await tester.pumpAndSettle();

    expect(recorded(), {'Alpha', 'Old'});
    expect(NotificationDedupStore(prefs: prefs).read().notifiedSyncFailureIds, {
      'op1',
    });
  });

  testWidgets('a tab whose session another person replaced leaves their '
      'record alone', (tester) async {
    await playFirstNotice(tester);
    anothers = true;

    endSession(tester);
    await tester.pumpAndSettle();

    expect(recorded(), {'Alpha', 'Bravo', 'Charlie', 'Old'});
    expect(find.byType(SnackBar), findsNothing);
  });

  testWidgets('a record that sign-out has removed is not written back', (
    tester,
  ) async {
    await playFirstNotice(tester);
    prefs.remove(kNotificationDedupStateKey);

    endSession(tester);
    await tester.pumpAndSettle();

    expect(prefs.read(kNotificationDedupStateKey), isNull);
  });

  testWidgets('the toast comes down even when the record cannot be written', (
    tester,
  ) async {
    await playFirstNotice(tester);
    prefs.failWrites = true;

    endSession(tester);
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNotNull);
    expect(find.byType(SnackBar), findsNothing);
  });

  testWidgets('a session that ends before any shell showed the feed forgets '
      'all of it', (tester) async {
    await tester.pumpWidget(app());
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('shell-account-button')));
    await tester.pumpAndSettle();
    containerOf(tester).read(notificationFeedProvider.notifier).publish(_batch);
    recordDelivered();

    endSession(tester);
    await tester.pumpAndSettle();

    expect(recorded(), {'Old'});
  });

  testWidgets('sign-out empties a feed that no shell has shown', (
    tester,
  ) async {
    await tester.pumpWidget(app());
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('shell-account-button')));
    await tester.pumpAndSettle();
    final container = containerOf(tester);
    container.read(notificationFeedProvider.notifier).publish(_batch);
    await tester.pump();
    expect(container.read(notificationFeedProvider), isNotEmpty);

    endSession(tester);
    await tester.pumpAndSettle();

    expect(container.read(notificationFeedProvider), isEmpty);
  });
}
