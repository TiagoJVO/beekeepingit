import 'dart:async';

import 'package:beekeepingit_client/core/auth/auth_platform.dart';
import 'package:beekeepingit_client/core/storage/local_prefs.dart';
import 'package:beekeepingit_client/core/sync/local_data_purge.dart';
import 'package:beekeepingit_client/core/sync/local_store.dart';
import 'package:beekeepingit_client/core/sync/powersync_service.dart';
import 'package:beekeepingit_client/core/sync/wipe_notice.dart';
import 'package:beekeepingit_client/features/organization/organization_repository.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

/// A minimal in-memory [AuthPlatform] fake — this file only exercises
/// session-storage reads/writes (`bk.last_org_id`), never the OIDC redirect
/// surface, so it stubs the rest rather than importing
/// auth_controller_test.dart's fuller [AuthPlatform] fake.
class _FakeSessionPlatform implements AuthPlatform {
  final Map<String, String> _session = {};
  final Map<String, String> _local = {};

  @override
  String get redirectUri => 'https://app.example/';

  @override
  Uri get currentUri => Uri.parse('https://app.example/apiaries');

  @override
  void assignLocation(String url) {}

  @override
  void replaceLocation(Uri uri) {}

  @override
  String? readSession(String key) => _session[key];

  @override
  void writeSession(String key, String value) => _session[key] = value;

  @override
  void removeSession(String key) => _session.remove(key);

  @override
  String? readLocal(String key) => _local[key];

  @override
  void writeLocal(String key, String value) => _local[key] = value;

  @override
  void removeLocal(String key) => _local.remove(key);

  @override
  Stream<void> get storageChanges => const Stream.empty();

  @override
  Stream<void> get pageRestored => const Stream.empty();

  @override
  Future<T> withLock<T>(
    String name,
    Duration wait,
    Future<T> Function() body,
  ) => body();
}

/// A fake [LocalStoreEngine] so the purge's `clear()` call can be asserted
/// without a real PowerSync database (mirrors
/// auth_controller_test.dart's FakeLocalStoreEngine).
class _FakeLocalStoreEngine implements LocalStoreEngine {
  int clearCalls = 0;

  @override
  Future<void> clear() async => clearCalls++;

  @override
  Future<void> execute(String sql, [List<Object?> args = const []]) async {}

  /// Rows of the upload queue and of the refused list.
  int queued = 0;
  int refused = 0;
  bool uncountable = false;

  @override
  Future<Map<String, Object?>?> getOptional(
    String sql, [
    List<Object?> args = const [],
  ]) async {
    if (uncountable) throw Exception('closed');
    return {'n': sql.endsWith('ps_crud') ? queued : refused};
  }

  @override
  Future<List<Map<String, Object?>>> getAll(
    String sql, [
    List<Object?> args = const [],
  ]) async => const [];

  @override
  Stream<List<Map<String, Object?>>> watch(
    String sql, [
    List<Object?> args = const [],
  ]) => const Stream.empty();
}

/// Durable storage: what survives the browser being closed.
class _FakePrefs implements LocalPrefs {
  final Map<String, String> values = {};

  @override
  String? read(String key) => values[key];

  @override
  void write(String key, String value) => values[key] = value;

  @override
  void remove(String key) => values.remove(key);
}

class _FakeOrganizationController extends OrganizationController {
  _FakeOrganizationController(this._initial) : _fails = false;
  _FakeOrganizationController.failing() : _initial = null, _fails = true;

  final bool _fails;

  final Organization? _initial;

  @override
  Future<Organization?> build() async =>
      _fails ? throw StateError('server error') : _initial;

  /// Drives a re-fetch the way the real controller's `ref.invalidateSelf()`
  /// callers do, so tests can simulate "the next fetch comes back
  /// different" without a real ApiClient/HTTP call.
  void resolveTo(Organization? org) {
    state = AsyncData(org);
  }

  /// A re-fetch that failed: Riverpod keeps no organization to go by.
  void fail() {
    state = AsyncError(StateError('server error'), StackTrace.empty);
  }
}

Organization _org(String id, {bool fromCache = false}) => Organization(
  fromCache: fromCache,
  id: id,
  name: 'Apiary Co.',
  address: '',
  createdBy: 'u1',
  role: 'user',
  createdAt: DateTime.utc(2026, 1, 1),
  updatedAt: DateTime.utc(2026, 1, 1),
);

void main() {
  group('membershipLossPurgeProvider', () {
    test('purges the local store when a resolved org disappears (membership revoked)', () async {
      final platform = _FakeSessionPlatform();
      final store = _FakeLocalStoreEngine();
      final controller = _FakeOrganizationController(_org('org-1'));

      final container = ProviderContainer(
        overrides: [
          organizationProvider.overrideWith(() => controller),
          authPlatformProvider.overrideWithValue(platform),
          localStoreProvider.overrideWith((ref) async => store),
        ],
      );
      addTearDown(container.dispose);

      // Start the listener and let the initial (has-an-org) resolution settle.
      container.listen(membershipLossPurgeProvider, (_, _) {});
      await container.read(organizationProvider.future);
      await Future<void>.delayed(Duration.zero);

      expect(platform.readSession('bk.last_org_id'), 'org-1');
      expect(store.clearCalls, 0, reason: 'no loss yet — must not purge');

      // Membership revoked: the next resolution comes back with no org.
      controller.resolveTo(null);
      await Future<void>.delayed(Duration.zero);

      expect(store.clearCalls, 1);
      expect(
        platform.readSession('bk.last_org_id'),
        isNull,
        reason: 'the stale marker is cleared once the purge fires',
      );
    });

    test(
      'first-time onboarding (no org yet, no prior marker) does not purge',
      () async {
        final platform = _FakeSessionPlatform();
        final store = _FakeLocalStoreEngine();
        final controller = _FakeOrganizationController(null);

        final container = ProviderContainer(
          overrides: [
            organizationProvider.overrideWith(() => controller),
            authPlatformProvider.overrideWithValue(platform),
            localStoreProvider.overrideWith((ref) async => store),
          ],
        );
        addTearDown(container.dispose);

        container.listen(membershipLossPurgeProvider, (_, _) {});
        await container.read(organizationProvider.future);
        await Future<void>.delayed(Duration.zero);

        expect(store.clearCalls, 0);
        expect(platform.readSession('bk.last_org_id'), isNull);
      },
    );

    for (final (second, reopens) in [('org-2', 1), ('org-1', 0)]) {
      test('after a restart, org-1 then $second reopens the store $reopens '
          'time(s) and never wipes the live one (#990, #1014)', () async {
        final prefs = _FakePrefs();
        final store = _FakeLocalStoreEngine();
        var opens = 0;

        Future<void> start(String org) async {
          // A new session each time: nothing but the durable prefs survives.
          final container = ProviderContainer(
            overrides: [
              organizationProvider.overrideWith(
                () => _FakeOrganizationController(_org(org)),
              ),
              authPlatformProvider.overrideWithValue(_FakeSessionPlatform()),
              localPrefsProvider.overrideWithValue(prefs),
              localStoreProvider.overrideWith((ref) async => store),
              powerSyncProvider.overrideWith((ref) {
                opens++;
                return Completer<PowerSyncSession>().future;
              }),
            ],
          );
          addTearDown(container.dispose);
          container.listen(powerSyncProvider, (_, _) {});
          container.listen(membershipLossPurgeProvider, (_, _) {});
          await container.read(organizationProvider.future);
          await Future<void>.delayed(Duration.zero);
        }

        await start('org-1');
        await start(second);

        expect(opens, 2 + reopens);
        expect(store.clearCalls, 0);
        // The wipe at open moves the marker, once it has finished.
        expect(prefs.values[kLocalStoreOrgKey], 'org-1');
      });
    }

    group('only a fresh, successful answer purges (#990)', () {
      late _FakePrefs prefs;
      late _FakeSessionPlatform platform;
      late _FakeLocalStoreEngine store;
      late _FakeOrganizationController controller;
      late ProviderContainer container;

      Future<void> start(Organization? org) async {
        controller = _FakeOrganizationController(org);
        platform = _FakeSessionPlatform();
        container = ProviderContainer(
          overrides: [
            organizationProvider.overrideWith(() => controller),
            authPlatformProvider.overrideWithValue(platform),
            localPrefsProvider.overrideWithValue(prefs),
            localStoreProvider.overrideWith((ref) async => store),
          ],
        );
        addTearDown(container.dispose);
        container.listen(membershipLossPurgeProvider, (_, _) {});
        await container.read(organizationProvider.future);
        await Future<void>.delayed(Duration.zero);
      }

      Future<void> settle() => Future<void>.delayed(Duration.zero);

      setUp(() {
        prefs = _FakePrefs()..write(kLocalStoreOrgKey, 'org-2');
        store = _FakeLocalStoreEngine();
      });

      test('a cached answer for another organization does not', () async {
        await start(_org('org-1', fromCache: true));

        expect(store.clearCalls, 0);
        expect(prefs.values[kLocalStoreOrgKey], 'org-2');
      });

      test('an error after an organization does not', () async {
        await start(_org('org-2'));

        controller.fail();
        await settle();

        expect(store.clearCalls, 0);
      });

      test('a first load that fails does not', () async {
        controller = _FakeOrganizationController.failing();
        platform = _FakeSessionPlatform()
          ..writeSession('bk.last_org_id', 'org-2');
        final container = ProviderContainer(
          retry: (_, _) => null,
          overrides: [
            organizationProvider.overrideWith(() => controller),
            authPlatformProvider.overrideWithValue(platform),
            localPrefsProvider.overrideWithValue(prefs),
            localStoreProvider.overrideWith((ref) async => store),
          ],
        );
        addTearDown(container.dispose);
        container.listen(membershipLossPurgeProvider, (_, _) {});
        await expectLater(
          container.read(organizationProvider.future),
          throwsStateError,
        );
        await settle();

        expect(store.clearCalls, 0);
        expect(prefs.values[kLocalStoreOrgKey], 'org-2');
      });

      // #506, D-3: never lose unsent changes silently.
      Future<WipeNotice?> lose({int queued = 0, int refused = 0}) async {
        await start(_org('org-2'));
        store
          ..queued = queued
          ..refused = refused;
        controller.resolveTo(null);
        await settle();
        return container.read(wipeNoticeProvider);
      }

      test('what a wipe removes unsent is said, by name', () async {
        final notice = await lose(queued: 2, refused: 1);

        expect(notice?.count, 3);
        expect(notice?.organizationName, 'Apiary Co.');
        expect(prefs.values[kRemovedChangesKey], isNotNull);
      });

      test('a wipe with nothing unsent says nothing', () async {
        expect(await lose(), isNull);
      });

      test('an uncountable queue is wiped, and that is said', () async {
        store.uncountable = true;
        final notice = await lose(queued: 2);

        expect(store.clearCalls, 1);
        expect(notice, isNotNull);
        expect(notice?.count, isNull);
      });

      test('the notice is there until dismissed, a reload included', () async {
        await lose(queued: 2);
        final reloaded = ProviderContainer(
          overrides: [localPrefsProvider.overrideWithValue(prefs)],
        );
        addTearDown(reloaded.dispose);
        expect(reloaded.read(wipeNoticeProvider)?.count, 2);

        reloaded.read(wipeNoticeProvider.notifier).dismiss();

        expect(prefs.values[kRemovedChangesKey], isNull);
      });

      test('the next person is not shown it', () async {
        await lose(queued: 2);

        clearPerUserPrefs(prefs);

        expect(prefs.values[kRemovedChangesKey], isNull);
        expect(prefs.values[kLocalStoreOrgNameKey], isNull);
      });

      test(
        'a fresh "no organization" does, after a cached start too',
        () async {
          await start(_org('org-2', fromCache: true));

          controller.resolveTo(null);
          await settle();

          expect(store.clearCalls, 1);
          expect(prefs.values[kLocalStoreOrgKey], isNull);
        },
      );
    });
  });
}
