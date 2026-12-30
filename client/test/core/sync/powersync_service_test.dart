import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:beekeepingit_client/core/api/api_client.dart';
import 'package:beekeepingit_client/core/auth/auth_controller.dart';
import 'package:beekeepingit_client/core/storage/local_prefs.dart';
import 'package:beekeepingit_client/core/sync/connectivity_probe.dart';
import 'package:beekeepingit_client/core/sync/data_version_lock.dart';
import 'package:beekeepingit_client/core/sync/local_data_purge.dart';
import 'package:beekeepingit_client/core/sync/local_store_owner.dart';
import 'package:beekeepingit_client/core/sync/powersync_schema.dart';
import 'package:beekeepingit_client/core/sync/powersync_service.dart';
import 'package:beekeepingit_client/core/sync/sync_gate.dart';
import 'package:beekeepingit_client/core/sync/wipe_notice.dart';
import 'package:beekeepingit_client/features/organization/organization_repository.dart';
import 'package:beekeepingit_client/features/profile/profile_repository.dart';
import 'package:beekeepingit_client/features/todos/todos_repository.dart';
import 'package:fake_async/fake_async.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:powersync/powersync.dart';

import '../auth/auth_controller_test.dart' show FakeAuthPlatform, fakeIssuer;
import 'fake_data_locks.dart';

/// A scripted [ConnectivityProbe] — always resolves immediately with a fixed
/// result and counts invocations, so tests can tell whether [SyncGate]'s
/// probe loop is actually running without a real network call. Mirrors
/// `sync_gate_test.dart`'s own fakes (a fake, not a mock, per the project's
/// Dart testing conventions).
class _FakeProbe implements ConnectivityProbe {
  _FakeProbe({this.result = true});

  final bool result;
  int checkCalls = 0;
  int disposeCalls = 0;

  @override
  Future<bool> check() async {
    checkCalls++;
    return result;
  }

  @override
  void dispose() => disposeCalls++;
}

/// A minimal [AuthController] stand-in returning a fixed token — mirrors
/// `test/features/organization/organization_repository_test.dart`'s own fake,
/// so the #675 composition test can exercise a *real* `Ref` (and a real
/// disposal) without any OIDC discovery or network.
class _FakeAuthController extends AuthController {
  @override
  Future<AuthSession?> build() async => null;

  @override
  Future<String?> accessToken() async => 'tok';
}

/// An [AuthController] stand-in that resolves to [session] only after the
/// caller has had a chance to observe "not resolved yet" — the shape
/// [storeOwnerProvider] exists to survive (`AuthController.build()` can spend
/// seconds on an offline refresh while a local database opens in
/// milliseconds).
class _SlowAuthController extends AuthController {
  _SlowAuthController(this.session);

  final AuthSession? session;

  @override
  Future<AuthSession?> build() async {
    await Future<void>.delayed(const Duration(milliseconds: 20));
    return session;
  }

  @override
  Future<String?> accessToken() async => session?.accessToken;
}

/// A syntactically valid, unsigned JWT carrying [subject] as its `sub` —
/// enough for the unverified claim read `oidcSubject` performs.
String _idTokenFor(String subject) {
  String segment(String s) =>
      base64Url.encode(utf8.encode(s)).replaceAll('=', '');
  return '${segment('{"alg":"none"}')}.'
      '${segment(jsonEncode({'sub': subject}))}.sig';
}

AuthSession _sessionWith(String idToken) => AuthSession(
  accessToken: 'tok',
  refreshToken: 'refresh',
  idToken: idToken,
  expiresAt: DateTime.now().add(const Duration(hours: 1)),
);

/// A signed-in [AuthController] whose session a test can change.
class _SwitchableAuthController extends AuthController {
  _SwitchableAuthController(this.initial, {this.token});

  final AuthSession? initial;

  /// The access token handed to an upload, when set.
  final String? token;

  @override
  Future<String?> accessToken() async => token;

  @override
  Future<AuthSession?> build() async => initial;

  void become(AuthSession? session) => state = AsyncData(session);
}

/// The browser's `localStorage`, for the store-owner marker.
class _Prefs implements LocalPrefs {
  final values = <String, String>{};

  @override
  String? read(String key) => values[key];

  @override
  void write(String key, String value) => values[key] = value;

  @override
  void remove(String key) => values.remove(key);
}

Organization _organization(String id) => Organization(
  id: id,
  name: id,
  address: '',
  createdBy: 'u1',
  role: 'user',
  createdAt: DateTime.utc(2026),
  updatedAt: DateTime.utc(2026),
);

class _Organization extends OrganizationController {
  _Organization(this._initial);

  final Organization _initial;
  Organization? _latest;

  /// How many times the server was asked.
  int builds = 0;

  @override
  Future<Organization?> build() async {
    builds++;
    return _latest ?? _initial;
  }

  void resolveTo(Organization org) => state = AsyncData(_latest = org);
}

/// Real databases over one file in a temp folder, opened through
/// [debugOpenPowerSyncDatabase] as the app opens its one on-device store.
class _Device {
  _Device(this.dir);

  final Directory dir;
  final prefs = _Prefs();
  final opened = <PowerSyncDatabase>[];
  int opens = 0;

  /// When set, an open waits for it.
  Completer<void>? gate;

  /// Hands the database out closed, so that a wipe of it throws.
  bool broken = false;

  Future<PowerSyncDatabase> open() async {
    opens++;
    await gate?.future;
    final db = PowerSyncDatabase(
      schema: appSchema,
      path: '${dir.path}${Platform.pathSeparator}store.db',
    );
    await db.initialize();
    opened.add(db);
    if (broken) await db.close();
    return db;
  }

  ProviderContainer container(
    AuthController Function() auth, [
    DataVersionGate? gate,
  ]) {
    final container = ProviderContainer(
      overrides: [
        if (gate != null) dataVersionGateProvider.overrideWithValue(gate),
        authControllerProvider.overrideWith(auth),
        localPrefsProvider.overrideWithValue(prefs),
        hasOrganizationProvider.overrideWithValue(false),
      ],
    );
    addTearDown(container.dispose);
    return container;
  }
}

Future<void> _until(bool Function() done) async {
  for (var i = 0; i < 3000 && !done(); i++) {
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
  expect(done(), isTrue, reason: 'timed out waiting');
}

/// Long enough for anything that was going to open to have asked to.
Future<void> _quiet() =>
    Future<void>.delayed(const Duration(milliseconds: 200));

Future<void> _write(PowerSyncDatabase db, String id) => db.execute(
  'INSERT INTO $todosTable (id, title) VALUES (?, ?)',
  [id, 'written offline'],
);

/// A record the app's own checks accept, so an upload sends it.
Future<void> _writeValid(PowerSyncDatabase db, String id) => db.execute(
  'INSERT INTO $todosTable (id, title, priority, status, updated_at) '
  'VALUES (?, ?, ?, ?, ?)',
  [id, 'written offline', 'low', 'open', '2026-07-14T09:00:00.000Z'],
);

Future<(int rows, int queued)> _count(PowerSyncDatabase db) async {
  final rows = await db.get('SELECT count(*) AS n FROM $todosTable');
  final queued = await db.get('SELECT count(*) AS n FROM ps_crud');
  return (rows['n'] as int, queued['n'] as int);
}

AuthSession _sessionOf(String subject) => _sessionWith(_idTokenFor(subject));

void main() {
  // The teardown guard is process-wide; a teardown waiting on an open that
  // never completes would hold up every later test.
  tearDown(() => debugTakeStoreTeardowns().ignore());

  group('the store follows the session (#694, #842, FR-OF-1, FR-TEN-1, '
      'NFR-SEC-1, D-38)', () {
    late _Device device;

    setUp(() async {
      TestWidgetsFlutterBinding.ensureInitialized();
      final dir = await Directory.systemTemp.createTemp('beekeepingit-store');
      device = _Device(dir);
      final previous = debugOpenPowerSyncDatabase;
      debugOpenPowerSyncDatabase = device.open;
      addTearDown(() async {
        debugOpenPowerSyncDatabase = previous;
        // The containers are disposed by now; let their closes finish.
        await debugTakeStoreTeardowns();
        for (final db in device.opened) {
          if (!db.closed) await db.close();
        }
        try {
          dir.deleteSync(recursive: true);
        } on FileSystemException {
          // Windows can hold the file a moment longer.
        }
      });
    });

    /// A container with the store open for whoever [auth] says.
    Future<(ProviderContainer, PowerSyncDatabase)> openFor(
      AuthController Function() auth,
    ) async {
      final container = device.container(auth);
      container.listen(powerSyncProvider, (_, _) {});
      final session = await container.read(powerSyncProvider.future);
      return (container, session.db);
    }

    /// The real [AuthController], signed in as [subject] over fake storage.
    Future<(ProviderContainer, FakeAuthPlatform)> signedInAs(
      String subject,
    ) async {
      final platform = FakeAuthPlatform(
        initialUri: Uri.parse('https://app.example/?code=c&state=s'),
      );
      platform.writeSession('bk.oauth_state', 's');
      platform.writeSession('bk.pkce_verifier', 'v');
      final client = MockClient(
        (request) async => http.Response(
          jsonEncode({
            'access_token': 'access',
            'refresh_token': 'refresh',
            'id_token': _idTokenFor(subject),
            'expires_in': 3600,
            'token_type': 'Bearer',
          }),
          200,
          headers: {'content-type': 'application/json'},
          request: request,
        ),
      );
      final container = ProviderContainer(
        overrides: [
          oidcIssuerProvider.overrideWith((ref) async => fakeIssuer()),
          authControllerProvider.overrideWith(
            () => AuthController(
              platform: platform,
              httpClient: client,
              localPrefs: device.prefs,
              authNetworkTimeout: const Duration(seconds: 30),
            ),
          ),
          localPrefsProvider.overrideWithValue(device.prefs),
          hasOrganizationProvider.overrideWithValue(false),
        ],
      );
      addTearDown(container.dispose);
      await container.read(authControllerProvider.future);
      return (container, platform);
    }

    test('disposed during the open: it is closed once open, and the next open '
        'waits for that', () async {
      device.gate = Completer<void>();
      final first = device.container(
        () => _SwitchableAuthController(_sessionOf('a')),
      );
      first.listen(powerSyncProvider, (_, _) {});
      await _until(() => device.opens == 1);
      first.dispose();

      final second = device.container(
        () => _SwitchableAuthController(_sessionOf('a')),
      );
      second.listen(powerSyncProvider, (_, _) {});
      await _quiet();
      expect(device.opens, 1);

      device.gate!.complete();
      await _until(() => device.opens == 2);
      expect(device.opened.first.closed, isTrue);
    });

    test(
      'disposed while waiting for the previous teardown: it opens nothing',
      () async {
        device.gate = Completer<void>();
        final first = device.container(
          () => _SwitchableAuthController(_sessionOf('a')),
        );
        first.listen(powerSyncProvider, (_, _) {});
        await _until(() => device.opens == 1);
        first.dispose();
        final second = device.container(
          () => _SwitchableAuthController(_sessionOf('a')),
        );
        second.listen(powerSyncProvider, (_, _) {});
        await _quiet();
        second.dispose();

        device.gate!.complete();
        await _until(
          () => device.opened.length == 1 && device.opened[0].closed,
        );
        await _quiet();
        expect(device.opens, 1);
      },
    );

    test('disposed during the ownership check: the purge finishes, then it is '
        'closed', () async {
      device.gate = Completer<void>();
      final container = device.container(
        () => _SwitchableAuthController(_sessionOf('a')),
      );
      container.listen(powerSyncProvider, (_, _) {});
      await _until(() => device.opens == 1);
      device.gate!.complete();
      await _until(() => device.opened.isNotEmpty);
      container.dispose();

      await _until(() => device.opened.single.closed);
      expect(device.prefs.values[kLocalStoreSubjectKey], 'a');
    });

    test('signed out, nothing is opened, and disposing that leaves the next '
        'sign-in free to open', () async {
      final signedOut = device.container(() => _SwitchableAuthController(null));
      signedOut.listen(powerSyncProvider, (_, _) {});
      await _quiet();
      expect(device.opens, 0);
      signedOut.dispose();

      await openFor(() => _SwitchableAuthController(_sessionOf('a')));
      expect(device.opens, 1);
    });

    test('a session that ended since the store\'s owner was last read opens '
        'nothing', () async {
      final container = device.container(
        () => _SwitchableAuthController(_sessionOf('a')),
      );
      await container.read(storeOwnerProvider.future);
      (container.read(
        authControllerProvider.notifier,
      ) as _SwitchableAuthController).become(null);
      container.listen(powerSyncProvider, (_, _) {});
      await _quiet();

      expect(device.opens, 0);
    });

    test('an ended session closes the store without clearing it, and the same '
        'user finds the queued rows again', () async {
      final (container, db) = await openFor(
        () => _SwitchableAuthController(_sessionOf('a')),
      );
      await _write(db, 't1');
      final auth = container.read(
        authControllerProvider.notifier,
      ) as _SwitchableAuthController;

      auth.become(null);
      await _until(() => db.closed);
      await _quiet();
      expect(device.opens, 1, reason: 'nothing reopens while signed out');

      auth.become(_sessionOf('a'));
      await _until(() => device.opens == 2);
      final again = await container.read(powerSyncProvider.future);
      expect(await _count(again.db), (1, 1));
    });

    test('a purge queued while another version has the data never runs '
        '(#1067)', () async {
      final origin = FakeOrigin();
      final old = FakeTab(origin);
      await old.hold('bk-data-old');
      final tab = FakeTab(origin);
      final gate = DataVersionGate(
        tab,
        version: 'new',
        retryEvery: const Duration(milliseconds: 5),
      );
      addTearDown(gate.dispose);
      final container = device.container(
        () => _SwitchableAuthController(_sessionOf('a')),
        gate,
      );
      var purged = false;
      container.listen(localStoreProvider, (_, _) {});
      // As the logout and membership purges queue it.
      unawaited(
        container.read(localStoreProvider.future).then((store) async {
          await store.clear();
          purged = true;
        }),
      );
      await _quiet();
      expect(device.opens, 0);

      old.close();
      await _until(() => tab.reloads == 1);
      await _quiet();
      expect(device.opens, 0);
      expect(purged, isFalse);
    });

    test('another user signing in gets an emptied store', () async {
      final (container, db) = await openFor(
        () => _SwitchableAuthController(_sessionOf('a')),
      );
      await _write(db, 't1');
      final auth = container.read(
        authControllerProvider.notifier,
      ) as _SwitchableAuthController;
      auth.become(null);
      await _until(() => db.closed);

      auth.become(_sessionOf('b'));
      await _until(() => device.opens == 2);
      final again = await container.read(powerSyncProvider.future);
      expect(await _count(again.db), (0, 0));
    });

    test('a renewed token does not reopen the store', () async {
      final (container, db) = await openFor(
        () => _SwitchableAuthController(_sessionOf('a')),
      );
      (container.read(
        authControllerProvider.notifier,
      ) as _SwitchableAuthController).become(_sessionOf('a2'));
      await _quiet();

      expect(device.opens, 1);
      expect(db.closed, isFalse);
    });

    test(
      'logout with an open store wipes it, closes it and ends signed out',
      () async {
        final (container, _) = await signedInAs('a');
        container.listen(powerSyncProvider, (_, _) {});
        final db = (await container.read(powerSyncProvider.future)).db;
        await _write(db, 't1');

        await container.read(authControllerProvider.notifier).logout();

        expect(container.read(authControllerProvider).value, isNull);
        await _until(() => db.closed);
        await _quiet();
        expect(device.opens, 1);
        final reopened = await device.open();
        expect(await _count(reopened), (0, 0));
      },
    );

    for (final (name, change) in [
      (
        'signs out',
        (FakeAuthPlatform tab) {
          tab
            ..removeLocal('bk.refresh_token')
            ..removeLocal('bk.id_token');
        },
      ),
      (
        'signs in as someone else',
        (FakeAuthPlatform tab) {
          tab
            ..writeLocal('bk.id_token', _idTokenFor('b'))
            ..writeLocal('bk.refresh_token', 'token-b');
        },
      ),
    ]) {
      test('when another tab $name, this one closes the store, keeps the queue '
          'and uploads nothing (#982)', () async {
        final (container, platform) = await signedInAs('a');
        container.listen(powerSyncProvider, (_, _) {});
        final session = await container.read(powerSyncProvider.future);
        await _write(session.db, 't1');

        change(FakeAuthPlatform.tabOf(platform));

        expect(await session.connector.getAccessToken(), isNull);
        await _until(() => session.db.closed);
        await _quiet();
        expect(device.opens, 1);
        expect(await _count(await device.open()), (1, 1));
      });
    }

    /// User b's store on this device: one unsynced row, marked as theirs.
    Future<void> leaveStoreOfB() async {
      final db = await device.open();
      await _write(db, 'of-b');
      await db.close();
      device.prefs.values[kLocalStoreSubjectKey] = 'b';
    }

    Future<void> expectStoreOfBUntouched() async {
      expect(device.prefs.values[kLocalStoreSubjectKey], 'b');
      expect(await _count(await device.open()), (1, 1));
    }

    test('a session that ended while its store was opening leaves the next '
        'user\'s store alone', () async {
      await leaveStoreOfB();
      device.gate = Completer<void>();
      final container = device.container(
        () => _SwitchableAuthController(_sessionOf('a')),
      );
      container.listen(powerSyncProvider, (_, _) {});
      await _until(() => device.opens == 2);
      (container.read(
        authControllerProvider.notifier,
      ) as _SwitchableAuthController).become(null);
      await _quiet();

      device.gate!.complete();
      await _until(() => device.opened.length == 2 && device.opened[1].closed);
      device.gate = null;

      await expectStoreOfBUntouched();
    });

    test('a store that opens after another user\'s id token was stored is '
        'neither purged nor handed out', () async {
      await leaveStoreOfB();
      final (container, platform) = await signedInAs('a');
      device.gate = Completer<void>();
      var handedOut = false;
      container.listen(powerSyncProvider, (_, next) {
        handedOut = handedOut || next.hasValue;
      });
      await _until(() => device.opens == 2);
      // Its own write: no storage event, as in a tab that has not heard yet.
      platform.writeLocal('bk.id_token', _idTokenFor('b'));

      device.gate!.complete();
      await _until(() => device.opened.length == 2);
      await _quiet();
      device.gate = null;

      expect(handedOut, isFalse);
      await expectStoreOfBUntouched();
    });
  });

  test('a user replaced while the purge runs gets no marker', () async {
    final prefs = _Prefs();
    var current = true;

    await ensureLocalStoreBelongsTo(
      owner: const KnownOwner('a'),
      prefs: prefs,
      purge: () async => current = false,
      stillCurrent: () => current,
    );

    expect(prefs.values, isEmpty);
  });

  group(
    'debugOpenPowerSyncDatabase (#286 — "Multiple instances" test noise)',
    () {
      test('the suite-wide test config installs the stub, so no test opens a '
          'real on-device database', () {
        // Set by test/flutter_test_config.dart, which `flutter test` runs for
        // every file under test/. If this ever goes null, widget tests start
        // leaking un-closable PowerSyncDatabase handles again and PowerSync
        // floods the run with "Multiple instances for the same database".
        expect(debugOpenPowerSyncDatabase, isNotNull);
      });

      test('powerSyncProvider opens through the seam rather than constructing '
          'a PowerSyncDatabase directly', () async {
        final previous = debugOpenPowerSyncDatabase;
        addTearDown(() => debugOpenPowerSyncDatabase = previous);
        var opens = 0;
        debugOpenPowerSyncDatabase = () {
          opens++;
          // Never completes — mirroring what a *widget* test observes, and
          // what test/flutter_test_config.dart installs suite-wide. A plain
          // `test()` like this one is the opposite case: here the real open
          // would actually succeed and leave a `beekeepingit.db` behind,
          // which is exactly why what's asserted is that the provider goes
          // through the seam at all.
          return Completer<PowerSyncDatabase>().future;
        };

        final container = ProviderContainer(
          overrides: [
            authControllerProvider.overrideWith(
              () => _SwitchableAuthController(_sessionOf('a')),
            ),
          ],
        );
        addTearDown(container.dispose);
        container.listen(powerSyncProvider, (_, _) {});
        await pumpEventQueue();

        expect(opens, 1);
      });
    },
  );

  // [TeardownGuard] is a *schedule* — "this wait does not resolve until that
  // teardown has", "that one is fire-and-forget" — so every test in this group
  // runs inside `fakeAsync` and advances time with `async.elapse`, exactly as
  // `sync_gate_test.dart` does after #697/PR #704 (#705). A real
  // `Future.delayed` window standing in for "by now the teardown must have
  // finished" is only a lower bound on wall clock, and a `.timeout(...)`
  // standing in for "this resolved immediately" is a real-clock deadline a
  // starved isolate can miss while the code is perfectly correct. Under fake
  // time the deadlines are exact, so the assertions below get stronger rather
  // than weaker: they pin *when* each wait resolves, not merely that it
  // eventually does.
  group('the store follows the organization (#1014, FR-TEN-1, FR-TEN-2, '
      'NFR-SEC-1)', () {
    late _Device device;
    late _Organization organization;
    // What the wipe does before it runs; null lets it run.
    Future<void> Function()? beforeWipe;

    setUp(() async {
      TestWidgetsFlutterBinding.ensureInitialized();
      final dir = await Directory.systemTemp.createTemp('beekeepingit-org');
      device = _Device(dir);
      organization = _Organization(_organization('org-a'));
      beforeWipe = null;
      final previous = debugOpenPowerSyncDatabase;
      debugOpenPowerSyncDatabase = device.open;
      addTearDown(() async {
        debugOpenPowerSyncDatabase = previous;
        await debugTakeStoreTeardowns();
        for (final db in device.opened) {
          if (!db.closed) await db.close();
        }
        try {
          dir.deleteSync(recursive: true);
        } on FileSystemException {
          // Windows can hold the file a moment longer.
        }
      });
    });

    /// What the server last said the person's organization is.
    void cache(String id) =>
        device.prefs.values[kOrganizationCacheKey] = jsonEncode({'id': id});

    String? marker() => device.prefs.values[kLocalStoreOrgKey];

    ProviderContainer signedIn({String? token}) {
      final asks = organization;
      final container = ProviderContainer(
        overrides: [
          authControllerProvider.overrideWith(
            () => _SwitchableAuthController(_sessionOf('a'), token: token),
          ),
          localPrefsProvider.overrideWithValue(device.prefs),
          hasOrganizationProvider.overrideWithValue(false),
          organizationProvider.overrideWith(() => asks),
          authPlatformProvider.overrideWithValue(
            FakeAuthPlatform(initialUri: Uri.parse('https://app.example/')),
          ),
          storeWipeProvider.overrideWithValue((db) async {
            await beforeWipe?.call();
            await db.disconnectAndClear();
          }),
        ],
      );
      addTearDown(container.dispose);
      return container;
    }

    /// A device whose store org-a filled, with one record not yet uploaded.
    Future<void> filledByOrgA() async {
      final db = await device.open();
      await _write(db, 't1');
      await db.close();
      device.prefs.values[kLocalStoreSubjectKey] = 'a';
      device.prefs.values[kLocalStoreOrgKey] = 'org-a';
      cache('org-a');
    }

    Future<PowerSyncDatabase> open(ProviderContainer container) async {
      container.listen(powerSyncProvider, (_, _) {});
      return (await container.read(powerSyncProvider.future)).db;
    }

    test('a move the server answered is finished at the next open, a cached '
        'start included', () async {
      await filledByOrgA();
      cache('org-b');

      final db = await open(signedIn());

      expect(await _count(db), (0, 0));
      expect(marker(), 'org-b');
      expect(device.prefs.values[kOrganizationCacheKey], isNotNull);
    });

    // #506, D-3: never lose unsent changes silently.
    test('what a wipe at open removes unsent is said, with the name of the '
        'organization it was of', () async {
      await filledByOrgA();
      device.prefs.values[kLocalStoreOrgNameKey] = 'Apiary A';
      cache('org-b');
      final container = signedIn();

      await open(container);

      final notice = container.read(wipeNoticeProvider);
      expect(notice?.count, 1);
      expect(notice?.organizationName, 'Apiary A');
    });

    test('after that wipe the store is remembered by the new name', () async {
      await filledByOrgA();
      device.prefs.values[kLocalStoreOrgNameKey] = 'Apiary A';
      device.prefs.values[kOrganizationCacheKey] = jsonEncode({
        'id': 'org-b',
        'name': 'Apiary B',
      });

      await open(signedIn());

      expect(device.prefs.values[kLocalStoreOrgNameKey], 'Apiary B');
    });

    // The first sign-in's purge forgets the name written before it.
    test('a store emptied for a new sign-in still learns the name', () async {
      await filledByOrgA();
      device.prefs.values[kLocalStoreSubjectKey] = 'someone else';
      final container = signedIn();
      await container.read(organizationProvider.future);

      await open(container);

      expect(device.prefs.values[kLocalStoreOrgNameKey], 'org-a');
    });

    test('nothing is wiped for the same organization, or for none', () async {
      await filledByOrgA();

      final db = await open(signedIn());
      expect(await _count(db), (1, 1));

      device.prefs.values.remove(kOrganizationCacheKey);
      final second = signedIn();
      expect(await _count(await open(second)), (1, 1));
      expect(marker(), 'org-a');
    });

    test('while the wipe fails the person is kept out, and it is finished on a '
        'retry', () async {
      await filledByOrgA();
      cache('org-b');
      var fails = true;
      var attempts = 0;
      beforeWipe = () async {
        attempts++;
        if (fails) throw Exception('disk busy');
      };
      final container = signedIn();
      final sessions = <PowerSyncSession>[];
      container.listen(powerSyncProvider, (_, next) {
        if (next case AsyncData(:final value)) sessions.add(value);
      });

      await _until(() => attempts > 0);
      await _quiet();
      expect(sessions, isEmpty);
      expect(marker(), 'org-a');

      fails = false;
      await _until(() => sessions.isNotEmpty);
      expect(await _count(sessions.single.db), (0, 0));
      expect(marker(), 'org-b');
    });

    test('moving back before the wipe finished keeps the work', () async {
      await filledByOrgA();
      cache('org-b');
      var attempts = 0;
      beforeWipe = () async {
        attempts++;
        throw Exception('disk busy');
      };
      final container = signedIn();
      final sessions = <PowerSyncSession>[];
      container.listen(powerSyncProvider, (_, next) {
        if (next case AsyncData(:final value)) sessions.add(value);
      });
      await _until(() => attempts > 0);

      cache('org-a');

      await _until(() => sessions.isNotEmpty);
      expect(await _count(sessions.single.db), (1, 1));
    });

    test(
      'a move during the wipe hands out nothing wiped for the old answer',
      () async {
        await filledByOrgA();
        cache('org-b');
        var moves = 0;
        beforeWipe = () async {
          if (moves++ == 0) cache('org-c');
        };
        final container = signedIn();
        // The marker each time a session was handed out.
        final handedOut = <String?>[];
        container.listen(powerSyncProvider, (_, next) {
          if (next case AsyncData() when !next.isLoading) {
            handedOut.add(marker());
          }
        });

        await _until(() => handedOut.isNotEmpty);

        expect(handedOut, ['org-c']);
        expect(moves, 2);
      },
    );

    test('the purge for another user forgets the organization too', () async {
      await filledByOrgA();
      device.prefs.values[kLocalStoreSubjectKey] = 'someone else';

      await open(signedIn());

      expect(marker(), isNot('org-a'));
    });

    test(
      'a move while the app is open reopens a wiped store, and nothing reads '
      'the old one meanwhile',
      () async {
        await filledByOrgA();
        // What the to-do list needs to read the row.
        final db = await device.open();
        await db.execute(
          "UPDATE $todosTable SET priority = 'low', status = 'open'",
        );
        await db.close();
        final container = signedIn();
        container.listen(membershipLossPurgeProvider, (_, _) {});
        final seen = <List<String>>[];
        container.listen(todosStreamProvider, (_, next) {
          if (next case AsyncData(:final value) when !next.isLoading) {
            seen.add([for (final todo in value) todo.id]);
          }
        });
        final first = await open(container);
        await _until(() => seen.isNotEmpty);
        expect(seen.last, ['t1']);

        final gate = Completer<void>();
        beforeWipe = () => gate.future;
        seen.clear();
        cache('org-b');
        organization.resolveTo(_organization('org-b'));
        var waited = false;
        final repository = container
            .read(todosRepositoryProvider.future)
            .then((repo) => waited = true);
        await _quiet();
        expect(waited, isFalse);
        expect(seen, isEmpty);

        gate.complete();
        await repository;
        await _until(() => seen.isNotEmpty);
        expect(seen, everyElement(isEmpty));
        expect(first.closed, isTrue);
        expect(marker(), 'org-b');
      },
    );

    test('a store opened before the marker takes it from the organization '
        'already answered', () async {
      cache('org-a');
      final container = signedIn();
      await container.read(organizationProvider.future);

      await open(container);

      expect(marker(), 'org-a');
    });

    test('a tab left open for the old organization reopens once and then '
        'uploads, without wiping again', () async {
      final pushed = <List<Object?>>[];
      final client = MockClient((request) async {
        final body = jsonDecode(request.body) as Map<String, dynamic>;
        pushed.add([for (final op in body['ops'] as List) (op as Map)['id']]);
        return http.Response('{"results":[]}', 200);
      });
      await http.runWithClient(() async {
        await filledByOrgA();
        var wipes = 0;
        beforeWipe = () async => wipes++;
        final oldOrganization = organization;
        final old = signedIn(token: 'token');
        // As the router does: somebody watches the organization.
        old.listen(organizationProvider, (_, _) {});
        final sessions = <PowerSyncSession>[];
        old.listen(powerSyncProvider, (_, next) {
          if (next case AsyncData(:final value) when !next.isLoading) {
            sessions.add(value);
          }
        });
        await _until(() => sessions.isNotEmpty);

        // Another tab is opened after the person moved: it wipes the store.
        cache('org-b');
        organization = _Organization(_organization('org-b'));
        final other = await open(signedIn(token: 'token'));
        expect(marker(), 'org-b');
        await other.execute(
          'INSERT INTO $todosTable (id, title, priority, status, updated_at) '
          'VALUES (?, ?, ?, ?, ?)',
          [
            '22222222-2222-4222-8222-222222222222',
            'from the new tab',
            'low',
            'open',
            '2026-07-14T09:00:00.000Z',
          ],
        );
        final asked = oldOrganization.builds;

        await expectLater(
          sessions.first.connector.uploadData(sessions.first.db),
          throwsA(isA<StoreOrganizationChanged>()),
        );
        await expectLater(
          sessions.first.connector.uploadData(sessions.first.db),
          throwsA(anything),
        );
        expect(pushed, isEmpty);

        await _until(() => sessions.length == 2);
        await sessions.last.connector.uploadData(sessions.last.db);
        expect(pushed, [
          ['22222222-2222-4222-8222-222222222222'],
        ]);
        await _quiet();
        expect(sessions, hasLength(2));
        expect(oldOrganization.builds, asked + 1);
        // The only wipe is the other tab's.
        expect(wipes, 1);
      }, () => client);
    });

    /// The server: the person belongs to [organizationId], and refuses uploads
    /// made for another organization.
    MockClient server(String Function() organizationId, List<String?> named) =>
        MockClient((request) async {
          http.Response json(int status, Map<String, dynamic> body) =>
              http.Response(
                jsonEncode(body),
                status,
                headers: {'content-type': 'application/json'},
              );
          const at = '2026-01-01T00:00:00.000Z';
          if (request.url.path.endsWith('/organizations/me')) {
            return json(200, {
              'id': organizationId(),
              'name': 'Serra',
              'role': 'user',
              'created_at': at,
              'updated_at': at,
            });
          }
          if (request.url.path.endsWith('/profile')) {
            return json(200, {
              'id': 'current-user',
              'created_at': at,
              'updated_at': at,
            });
          }
          final expected = request.headers['X-Expected-Organization'];
          named.add(expected);
          if (expected != null && expected != organizationId()) {
            return json(409, {'code': 'organization.mismatch'});
          }
          return json(200, {'results': <Object>[]});
        });

    /// A signed-in app that asks [client] for the organization and profile. A
    /// failed request is retried only when [retries].
    ProviderContainer online(http.Client client, {bool retries = false}) {
      final container = ProviderContainer(
        retry: retries ? null : (_, _) => null,
        overrides: [
          authControllerProvider.overrideWith(
            () => _SwitchableAuthController(_sessionOf('a'), token: 'token'),
          ),
          localPrefsProvider.overrideWithValue(device.prefs),
          hasOrganizationProvider.overrideWithValue(false),
          apiClientProvider.overrideWith(
            (ref) => ApiClient(ref, httpClient: client),
          ),
          authPlatformProvider.overrideWithValue(
            FakeAuthPlatform(initialUri: Uri.parse('https://app.example/')),
          ),
          storeWipeProvider.overrideWithValue((db) => db.disconnectAndClear()),
        ],
      );
      addTearDown(container.dispose);
      return container;
    }

    test('a move while offline: the upload is refused, the app asks again and '
        'wipes, and another tab recovers without a reload (#1124)', () async {
      var current = 'org-a';
      final named = <String?>[];
      final client = server(() => current, named);
      await http.runWithClient(() async {
        final db = await device.open();
        await _writeValid(db, '11111111-1111-4111-8111-111111111111');
        await db.close();
        device.prefs.values[kLocalStoreSubjectKey] = 'a';
        device.prefs.values[kLocalStoreOrgKey] = 'org-a';
        cache('org-a');
        final sessions = <List<PowerSyncSession>>[[], []];
        final tabs = <ProviderContainer>[];
        for (final tab in sessions) {
          final container = online(client);
          tabs.add(container);
          container.listen(organizationProvider, (_, _) {});
          container.listen(membershipLossPurgeProvider, (_, _) {});
          await container.read(organizationProvider.future);
          container.listen(powerSyncProvider, (_, next) {
            if (next case AsyncData(:final value) when !next.isLoading) {
              tab.add(value);
            }
          });
          await _until(() => tab.isNotEmpty);
        }
        final [first, second] = sessions;

        current = 'org-b';
        await expectLater(
          first.first.connector.uploadData(first.first.db),
          throwsA(isA<http.ClientException>()),
        );
        expect(named, ['org-a']);
        await _until(() => first.length == 2);
        expect(await _count(first.last.db), (0, 0));
        expect(marker(), 'org-b');

        await _writeValid(
          first.last.db,
          '22222222-2222-4222-8222-222222222222',
        );
        await expectLater(
          second.first.connector.uploadData(second.first.db),
          throwsA(isA<StoreOrganizationChanged>()),
        );
        await _until(() => second.length == 2);
        expect(await _count(second.last.db), (1, 1));
        expect(tabs[1].read(organizationProvider).value?.id, 'org-b');
        await second.last.connector.uploadData(second.last.db);
        expect(named, ['org-a', 'org-b']);
        expect(await _count(second.last.db), (1, 0));
      }, () => client);
    });

    /// A device whose caches and store are another person's.
    void leftByAnother() {
      device.prefs.values[kLocalStoreSubjectKey] = 'someone else';
      device.prefs.values[kOrganizationCacheKey] = jsonEncode({
        'id': 'their-organization',
        'created_at': '2026-01-01T00:00:00.000Z',
        'updated_at': '2026-01-01T00:00:00.000Z',
      });
      device.prefs.values[kProfileCacheKey] = jsonEncode({
        'id': 'them',
        'created_at': '2026-01-01T00:00:00.000Z',
        'updated_at': '2026-01-01T00:00:00.000Z',
      });
    }

    test('the purge for another user keeps what the server already answered '
        'the current one (#1124)', () async {
      final client = server(() => 'org-a', []);
      await filledByOrgA();
      leftByAnother();
      final container = online(client);
      container.listen(organizationProvider, (_, _) {});
      container.listen(profileProvider, (_, _) {});
      await container.read(organizationProvider.future);
      await container.read(profileProvider.future);

      await open(container);
      await _quiet();

      expect(cachedOrganizationId(device.prefs), 'org-a');
      expect(device.prefs.values[kProfileCacheKey], contains('current-user'));
    });

    /// [client]'s requests, failing while [down] says so.
    MockClient unreliable(bool Function() down) {
      final up = server(() => 'org-a', []);
      return MockClient((request) async {
        if (down()) throw http.ClientException('offline');
        final sent = http.Request(request.method, request.url)
          ..headers.addAll(request.headers)
          ..body = request.body;
        return http.Response.fromStream(await up.send(sent));
      });
    }

    /// Every organization and profile id the app showed, in order.
    (List<String>, List<String>) shown(ProviderContainer container) {
      final organizations = <String>[];
      final profiles = <String>[];
      container.listen(organizationProvider, (_, next) {
        if (next.value case final value?) organizations.add(value.id);
      });
      container.listen(profileProvider, (_, next) {
        if (next.value case final value?) profiles.add(value.id);
      });
      container.listen(membershipLossPurgeProvider, (_, _) {});
      return (organizations, profiles);
    }

    test('a network blip at sign-in shows nothing of the person before, and '
        'the current one once back online (#1124)', () async {
      var down = true;
      await filledByOrgA();
      leftByAnother();
      final container = online(unreliable(() => down), retries: true);
      final (organizations, profiles) = shown(container);
      await _quiet();

      await open(container);
      down = false;
      await _until(() => organizations.isNotEmpty && profiles.isNotEmpty);
      await _quiet();

      expect(organizations.toSet(), {'org-a'});
      expect(profiles.toSet(), {'current-user'});
      expect(cachedOrganizationId(device.prefs), 'org-a');
      expect(device.prefs.values[kProfileCacheKey], contains('current-user'));
      expect(marker(), 'org-a');
    });

    test('the purge for another user keeps nothing of theirs while offline '
        '(#1124)', () async {
      await filledByOrgA();
      leftByAnother();
      final container = online(unreliable(() => true));
      final (organizations, profiles) = shown(container);
      await _quiet();

      await open(container);
      await _quiet();

      expect(organizations, isEmpty);
      expect(profiles, isEmpty);
      expect(container.read(organizationProvider).value, isNull);
      expect(container.read(profileProvider).value, isNull);
      expect(device.prefs.values[kOrganizationCacheKey], isNull);
      expect(device.prefs.values[kProfileCacheKey], isNull);
    });

    test('answers already there survive the purge with the network lost '
        '(#1124)', () async {
      var down = false;
      await filledByOrgA();
      leftByAnother();
      final container = online(unreliable(() => down));
      shown(container);
      await container.read(organizationProvider.future);
      await container.read(profileProvider.future);
      down = true;

      await open(container);
      await _quiet();

      expect(cachedOrganizationId(device.prefs), 'org-a');
      expect(device.prefs.values[kProfileCacheKey], contains('current-user'));
      // What the next offline start reads.
      expect(
        (await container.read(organizationRepositoryProvider).fetchMine()).id,
        'org-a',
      );
    });

    for (final (owner, kept) in [('b', 1), ('a', 0)]) {
      test('opening as a, a cached org-b fetched for $owner leaves $kept '
          'unsent record (#1124)', () async {
        await filledByOrgA();
        cache('org-b');
        device.prefs.values[kOrganizationCacheOwnerKey] = owner;

        final db = await open(signedIn());

        expect(await _count(db), (kept, kept));
        expect(marker(), kept == 1 ? 'org-a' : 'org-b');
      });
    }

    test('the current person\'s caches survive a purge whose wipe throws '
        '(#1124)', () async {
      await filledByOrgA();
      leftByAnother();
      device.prefs.values[kOrganizationCacheKey] = 'mine';
      device.prefs.values[kOrganizationCacheOwnerKey] = 'a';
      device.broken = true;
      final container = signedIn();
      var failed = false;
      container.listen(powerSyncProvider, (_, next) {
        if (next.hasError) failed = true;
      });

      await _until(() => failed);

      expect(device.prefs.values[kOrganizationCacheKey], 'mine');
      expect(device.prefs.values[kProfileCacheKey], isNull);
    });

    test('signing out finishes while the wipe keeps failing', () async {
      await filledByOrgA();
      cache('org-b');
      beforeWipe = () async => throw Exception('disk busy');
      final platform = FakeAuthPlatform(
        initialUri: Uri.parse('https://app.example/?code=c&state=s'),
      );
      platform.writeSession('bk.oauth_state', 's');
      platform.writeSession('bk.pkce_verifier', 'v');
      final container = ProviderContainer(
        overrides: [
          oidcIssuerProvider.overrideWith((ref) async => fakeIssuer()),
          authControllerProvider.overrideWith(
            () => AuthController(
              platform: platform,
              httpClient: MockClient(
                (request) async => http.Response(
                  jsonEncode({
                    'access_token': 'access',
                    'refresh_token': 'refresh',
                    'id_token': _idTokenFor('a'),
                    'expires_in': 3600,
                    'token_type': 'Bearer',
                  }),
                  200,
                  headers: {'content-type': 'application/json'},
                  request: request,
                ),
              ),
              localPrefs: device.prefs,
              authNetworkTimeout: const Duration(seconds: 1),
            ),
          ),
          localPrefsProvider.overrideWithValue(device.prefs),
          hasOrganizationProvider.overrideWithValue(false),
          storeWipeProvider.overrideWithValue(
            (db) async => throw Exception('disk busy'),
          ),
        ],
      );
      addTearDown(container.dispose);
      await container.read(authControllerProvider.future);
      container.listen(powerSyncProvider, (_, _) {});

      await container.read(authControllerProvider.notifier).logout();

      expect(container.read(authControllerProvider).value, isNull);
      expect(device.prefs.values[kLocalStoreSubjectKey], isNull);
    });
  });

  group('TeardownGuard (HIGH #2 — async ref.onDispose is fire-and-forget)', () {
    test('waitForPrior resolves immediately when nothing is pending', () {
      fakeAsync((async) {
        final guard = TeardownGuard();
        var resolved = false;

        unawaited(guard.waitForPrior().then((_) => resolved = true));
        // No `elapse`: "immediately" is zero elapsed time, not "within 200ms".
        async.flushMicrotasks();

        expect(
          resolved,
          isTrue,
          reason: 'nothing is pending, so nothing may be waited on',
        );
      });
    });

    test('waitForPrior waits for a registered teardown to actually finish '
        'before returning — the fix for the dispose race: without this, the '
        "next powerSyncProvider open could race the previous instance's "
        'db.close() and trigger PowerSync\'s own "Multiple instances" '
        'warning', () {
      fakeAsync((async) {
        final guard = TeardownGuard();
        var teardownFinished = false;

        guard.registerTeardown(() async {
          await Future<void>.delayed(const Duration(milliseconds: 50));
          teardownFinished = true;
        });

        // Immediately after registering — matches production, where the
        // *next* provider read happens right after `ref.onDispose` fires.
        expect(
          teardownFinished,
          isFalse,
          reason: 'sanity check: the teardown really is still in flight',
        );

        var waitResolved = false;
        unawaited(guard.waitForPrior().then((_) => waitResolved = true));

        async.elapse(const Duration(milliseconds: 49));

        expect(
          waitResolved,
          isFalse,
          reason:
              'waitForPrior must not return until the registered teardown '
              'actually completed — and 1ms short of 50ms it has not',
        );

        async.elapse(const Duration(milliseconds: 1));

        expect(teardownFinished, isTrue);
        expect(
          waitResolved,
          isTrue,
          reason: 'and it returns as soon as it has, at exactly 50ms',
        );
      });
    });

    test('registerTeardown is fire-and-forget — it does not block the caller '
        '(mirrors ref.onDispose being a void Function())', () {
      fakeAsync((async) {
        final guard = TeardownGuard();
        var teardownFinished = false;

        guard.registerTeardown(() async {
          await Future<void>.delayed(const Duration(seconds: 10));
          teardownFinished = true;
        });

        // registerTeardown returned synchronously without waiting for the
        // (10-second) teardown to finish.
        expect(teardownFinished, isFalse);

        // ...and the teardown really was *started*, which the assertion above
        // cannot tell apart from a `registerTeardown` that silently dropped
        // it on the floor. Under real time this could not be checked without
        // sleeping ten seconds (and the pending real `Timer` outlived the
        // test); under fake time it costs nothing, so the mutation gap is
        // closed rather than lived with.
        async.elapse(const Duration(seconds: 10));

        expect(
          teardownFinished,
          isTrue,
          reason: 'fire-and-forget means not awaited, not never started',
        );
      });
    });

    test('a second waitForPrior call after the first resolved does not wait '
        'again (no stale/leaked pending future)', () {
      fakeAsync((async) {
        final guard = TeardownGuard();
        guard.registerTeardown(() async {
          await Future<void>.delayed(const Duration(milliseconds: 20));
        });

        var firstResolved = false;
        unawaited(guard.waitForPrior().then((_) => firstResolved = true));
        async.elapse(const Duration(milliseconds: 20));

        expect(
          firstResolved,
          isTrue,
          reason: 'sanity check: the first wait is done',
        );

        // The first teardown is done; a second call must resolve
        // immediately rather than somehow re-waiting on it — at zero further
        // elapsed time, which is stricter than the old "within 50ms".
        var secondResolved = false;
        unawaited(guard.waitForPrior().then((_) => secondResolved = true));
        async.flushMicrotasks();

        expect(secondResolved, isTrue);
      });
    });

    test('waitForPrior also waits for a teardown registered while it was '
        'waiting', () {
      fakeAsync((async) {
        final guard = TeardownGuard();
        guard.registerTeardown(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        var resolved = false;
        unawaited(guard.waitForPrior().then((_) => resolved = true));

        // A failed ownership check queues its close this late.
        async.elapse(const Duration(milliseconds: 10));
        guard.registerTeardown(
          () => Future<void>.delayed(const Duration(milliseconds: 30)),
        );
        async.elapse(const Duration(milliseconds: 29));
        expect(resolved, isFalse);

        async.elapse(const Duration(milliseconds: 1));
        expect(resolved, isTrue);
      });
    });

    test('waitForPrior awaits EVERY teardown still in flight, not just the '
        'most recently registered one', () {
      // The previous shape of this test only asserted that the *second*
      // teardown had run, which the old overwriting `_pending = teardown()`
      // satisfied while silently dropping the first from the wait. Two
      // disposals in quick succession are real here (logout into a fresh
      // login; #125's purge landing on top of one), and a dropped teardown
      // means the next session can open the database while the previous
      // `close()` is still holding the file. The slow-then-fast ordering is
      // what makes the bug observable: with the old code `waitForPrior`
      // returned as soon as the *fast* one finished.
      //
      // Fake time lets that be asserted head-on: the wait is checked at the
      // instant the fast teardown lands and must still be unresolved, where
      // the old shape could only inspect the world *after* awaiting.
      fakeAsync((async) {
        final guard = TeardownGuard();
        final done = <String>[];

        guard.registerTeardown(() async {
          await Future<void>.delayed(const Duration(milliseconds: 60));
          done.add('slow-first');
        });
        guard.registerTeardown(() async {
          await Future<void>.delayed(const Duration(milliseconds: 5));
          done.add('fast-second');
        });

        var waitResolved = false;
        unawaited(guard.waitForPrior().then((_) => waitResolved = true));

        async.elapse(const Duration(milliseconds: 5));

        expect(done, <String>['fast-second']);
        expect(
          waitResolved,
          isFalse,
          reason:
              'waitForPrior returned while an earlier teardown was still '
              'in flight — the next PowerSyncDatabase could open against a '
              'file the previous close() still holds',
        );

        async.elapse(const Duration(milliseconds: 54));

        expect(
          waitResolved,
          isFalse,
          reason: 'still 1ms short of the slow teardown',
        );

        async.elapse(const Duration(milliseconds: 1));

        expect(waitResolved, isTrue);
        expect(done, <String>['fast-second', 'slow-first']);
      });
    });
  });

  group('sessionScopedAccessToken (#675 — the connector outlives the provider '
      'that built it, so its token read must be session-scoped; FR-OF-1, '
      'NFR-MNT-1)', () {
    test('reads the current token on every call — nothing is cached or '
        'captured, because an access token expires and the session that owns '
        'it is the only thing that can mint a fresh one', () async {
      var token = 'first';
      var reads = 0;

      final getAccessToken = sessionScopedAccessToken(
        sessionAlive: () => true,
        readAccessToken: () async {
          reads++;
          return token;
        },
      );

      expect(await getAccessToken(), 'first');
      expect(reads, 1);

      token = 'second';

      expect(
        await getAccessToken(),
        'second',
        reason:
            'a closure that captured the value would keep handing PowerSync '
            'an expired token forever',
      );
      expect(reads, 2);
    });

    test('once the session is gone the token resolves to null AND the reader '
        'is never called — that is what keeps a later refactor from reaching '
        'into a disposed notifier (#675)', () async {
      var alive = true;
      var reads = 0;

      final getAccessToken = sessionScopedAccessToken(
        sessionAlive: () => alive,
        readAccessToken: () async {
          reads++;
          return 'tok';
        },
      );

      expect(await getAccessToken(), 'tok');
      final readsWhileAlive = reads;

      alive = false;

      expect(
        await getAccessToken(),
        isNull,
        reason:
            'null is BeekeepingitConnector.fetchCredentials\' own "no '
            'credentials — stay disconnected" answer',
      );
      expect(
        reads,
        readsWhileAlive,
        reason:
            'the whole point: after disposal the read must not happen at all, '
            'not merely have its result discarded',
      );
    });

    test('the liveness check and the read land in the same synchronous turn — '
        'a call issued while the session was alive still resolves with the '
        'token even though the session died before it was awaited (pins the '
        'deliberately non-async shape, #675)', () async {
      var alive = true;
      final pendingRead = Completer<String?>();

      final getAccessToken = sessionScopedAccessToken(
        sessionAlive: () => alive,
        readAccessToken: () => pendingRead.future,
      );

      // Issued while alive; awaited only after the session is gone.
      final inFlight = getAccessToken();
      alive = false;
      pendingRead.complete('tok');

      expect(
        await inFlight,
        'tok',
        reason:
            'an implementation that re-checked liveness after an await would '
            'drop a perfectly valid in-flight credential fetch',
      );
    });

    test('composed with a real Ref: after the container is disposed the '
        'guarded closure answers null where a bare ref.read throws — the '
        'regression #675 is about, pinned end to end', () async {
      final container = ProviderContainer(
        overrides: [
          authControllerProvider.overrideWith(_FakeAuthController.new),
        ],
      );
      // A throwaway stand-in for powerSyncProvider's own body: it builds the
      // two closures from the same `ref`, so what is compared is exactly the
      // wiring, not two different lifecycles.
      final closures =
          Provider<
            ({
              Future<String?> Function() guarded,
              Future<String?> Function() unguarded,
            })
          >((ref) {
            return (
              guarded: sessionScopedAccessToken(
                sessionAlive: () => ref.mounted,
                readAccessToken: () =>
                    ref.read(authControllerProvider.notifier).accessToken(),
              ),
              unguarded: () =>
                  ref.read(authControllerProvider.notifier).accessToken(),
            );
          });
      final (:guarded, :unguarded) = container.read(closures);

      // Sanity check: both work while the session is alive.
      expect(await guarded(), 'tok');
      expect(await unguarded(), 'tok');

      container.dispose();

      expect(
        await guarded(),
        isNull,
        reason:
            'PowerSync asking for credentials during the fire-and-forget '
            'teardown must get "stay disconnected", not an exception',
      );

      // Control assertion, not a behavioural requirement: this documents the
      // hazard #675 exists for. Matched on the message rather than the type
      // because riverpod 3.4.1 marks UnmountedRefException `@internal`, so
      // naming it here would trip `invalid_use_of_internal_member`.
      expect(
        unguarded,
        throwsA(
          predicate<Object>(
            (e) => e.toString().contains('after it has been disposed'),
          ),
        ),
      );
    });
  });

  // Read this before trusting the two subscription tests below as evidence for
  // #675. `statusSub.cancel()` was ALREADY synchronous before that change:
  // [TeardownGuard.registerTeardown] invokes its callback immediately, and a
  // Dart async body runs synchronously up to its first await, so in
  // `await statusSub.cancel()` the call itself was always evaluated in the
  // dispose turn. Both tests therefore pass against the pre-#675 code and are
  // FORWARD-looking guards — they fail if someone later moves the cancel below
  // an await — not proof that #675 fixed them. The test that actually
  // discriminates is the gate/probe one: those two genuinely moved out of the
  // async half.
  group('sessionTeardown (#675 — what a stream or listener can reach is '
      'detached in the SYNCHRONOUS half of ref.onDispose; FR-OF-1, '
      'NFR-MNT-1)', () {
    test('cancels the status subscription synchronously, with no await in '
        'between — a forward-looking guard: this fails if cancel() is ever '
        'moved below an await, where the rearm callback it feeds could still '
        'read a disposed ref (it was already synchronous before #675)', () {
      final controller = StreamController<bool>();
      addTearDown(controller.close);
      final probe = _FakeProbe();
      final gate = SyncGate(probe: probe, onGatePassed: () async {});
      final statusSub = rearmGateOnDisconnect(
        connectedStream: controller.stream,
        rearm: () {},
        onConnectedChanged: (_) {},
      );

      final disposeSession = sessionTeardown(
        statusSub: statusSub,
        gate: gate,
        probe: probe,
        disconnect: () async {},
        close: () async {},
        disposeConnector: () {},
        // A local guard, never the process-wide one: this test must not
        // leave a pending teardown behind for an unrelated test to await.
        guard: TeardownGuard(),
      );
      disposeSession();

      expect(controller.hasListener, isFalse);
    });

    test('(also pre-#675 behaviour, kept as a guard) after disposal no further '
        'status event can reach the rearm callback '
        '— the callback that reads autoSyncEnabledProvider off the very ref '
        'being disposed (#675)', () async {
      final controller = StreamController<bool>();
      addTearDown(controller.close);
      final probe = _FakeProbe();
      final gate = SyncGate(probe: probe, onGatePassed: () async {});
      var rearms = 0;
      final statusSub = rearmGateOnDisconnect(
        connectedStream: controller.stream,
        rearm: () => rearms++,
        onConnectedChanged: (_) {},
      );

      final disposeSession = sessionTeardown(
        statusSub: statusSub,
        gate: gate,
        probe: probe,
        disconnect: () async {},
        close: () async {},
        disposeConnector: () {},
        guard: TeardownGuard(),
      );
      disposeSession();

      // The exact shape production sees: the engine reports one last
      // connected → disconnected transition while it is being shut down.
      controller.add(true);
      controller.add(false);
      await pumpEventQueue();

      expect(rearms, 0);
    });

    test('THE discriminating guard for #675: disposes the gate and the probe '
        'synchronously, where they previously went a microtask late — so a '
        'probe passing mid-teardown can no longer call connect() while '
        'disconnect()/close() are already in flight', () async {
      final controller = StreamController<bool>();
      addTearDown(controller.close);
      final probe = _FakeProbe();
      final gate = SyncGate(probe: probe, onGatePassed: () async {});
      final statusSub = rearmGateOnDisconnect(
        connectedStream: controller.stream,
        rearm: () {},
        onConnectedChanged: (_) {},
      );

      final disposeSession = sessionTeardown(
        statusSub: statusSub,
        gate: gate,
        probe: probe,
        disconnect: () async {},
        close: () async {},
        disposeConnector: () {},
        guard: TeardownGuard(),
      );
      disposeSession();

      expect(probe.disposeCalls, 1);

      // A disposed gate ignores rearm(), so the probe loop never restarts.
      gate.rearm();
      await pumpEventQueue();

      expect(probe.checkCalls, 0);
    });

    test('the async remainder still runs disconnect → close → disposeConnector '
        'in that order, and waitForPrior does not resolve until it has '
        'finished (the TeardownGuard contract is unchanged)', () async {
      // Deliberately NOT on fake time, unlike the TeardownGuard group above
      // (#705). Two reasons, and the first alone settles it:
      //
      // 1. This test never races a window. The two 20ms delays belong to the
      //    injected `disconnect`/`close` fakes and the assertion waits on
      //    `guard.waitForPrior()` — the thing itself — rather than on "surely
      //    40ms was enough by now". A starved isolate makes it slower, never
      //    wrong, so it has none of the lower-bound flake shape #697/#705 are
      //    about.
      // 2. It could not be converted anyway: `sessionTeardown`'s async
      //    remainder opens with `await statusSub.cancel()`, and for a
      //    `StreamController` with no `onCancel` — which is exactly the one
      //    below — that cancel future is the root zone's, so it never
      //    completes inside `fakeAsync` and the remainder would simply never
      //    run. (A controller *with* an async `onCancel` does complete there;
      //    this one has none.)
      final controller = StreamController<bool>();
      addTearDown(controller.close);
      final probe = _FakeProbe();
      final gate = SyncGate(probe: probe, onGatePassed: () async {});
      final statusSub = rearmGateOnDisconnect(
        connectedStream: controller.stream,
        rearm: () {},
        onConnectedChanged: (_) {},
      );
      final guard = TeardownGuard();
      final order = <String>[];

      final disposeSession = sessionTeardown(
        statusSub: statusSub,
        gate: gate,
        probe: probe,
        disconnect: () async {
          await Future<void>.delayed(const Duration(milliseconds: 20));
          order.add('disconnect');
        },
        close: () async {
          await Future<void>.delayed(const Duration(milliseconds: 20));
          order.add('close');
        },
        disposeConnector: () => order.add('disposeConnector'),
        guard: guard,
      );
      disposeSession();

      expect(
        order,
        isEmpty,
        reason:
            'sanity check: dispose returned without awaiting the async '
            'remainder, mirroring ref.onDispose being a void Function()',
      );

      await guard.waitForPrior();

      expect(order, ['disconnect', 'close', 'disposeConnector']);
    });
  });

  group('rearmGateOnDisconnect (HIGH #3 — zero test coverage on sync-engine '
      'wiring logic)', () {
    test(
      're-arms exactly once on a connected → disconnected transition',
      () async {
        final controller = StreamController<bool>();
        var rearmCalls = 0;

        final sub = rearmGateOnDisconnect(
          connectedStream: controller.stream,
          rearm: () => rearmCalls++,
          onConnectedChanged: (_) {},
        );
        addTearDown(sub.cancel);

        controller.add(true); // connected
        await pumpEventQueue();
        controller.add(false); // → disconnected: should rearm
        await pumpEventQueue();

        expect(rearmCalls, 1);
      },
    );

    test(
      'never rearms while staying connected or starting disconnected',
      (() async {
        final controller = StreamController<bool>();
        var rearmCalls = 0;

        final sub = rearmGateOnDisconnect(
          connectedStream: controller.stream,
          rearm: () => rearmCalls++,
          onConnectedChanged: (_) {},
        );
        addTearDown(sub.cancel);

        controller.add(false); // starts disconnected — not a transition
        await pumpEventQueue();
        controller.add(true);
        await pumpEventQueue();
        controller.add(true); // still connected
        await pumpEventQueue();

        expect(rearmCalls, 0);
      }),
    );

    test('rearms again on a second connected → disconnected transition '
        '(not just the first)', () async {
      final controller = StreamController<bool>();
      var rearmCalls = 0;

      final sub = rearmGateOnDisconnect(
        connectedStream: controller.stream,
        rearm: () => rearmCalls++,
        onConnectedChanged: (_) {},
      );
      addTearDown(sub.cancel);

      controller.add(true);
      controller.add(false); // rearm #1
      controller.add(true);
      controller.add(false); // rearm #2
      await pumpEventQueue();

      expect(rearmCalls, 2);
    });

    test(
      'reports every observed connectivity value via onConnectedChanged',
      () async {
        final controller = StreamController<bool>();
        final observed = <bool>[];

        final sub = rearmGateOnDisconnect(
          connectedStream: controller.stream,
          rearm: () {},
          onConnectedChanged: observed.add,
        );
        addTearDown(sub.cancel);

        controller.add(true);
        controller.add(false);
        controller.add(true);
        await pumpEventQueue();

        expect(observed, [true, false, true]);
      },
    );
  });

  group('applySyncPreconditions (#81 — the sync-settings screen honored by '
      'the EPIC-06 sync layer; #622 — the membership precondition)', () {
    test('both preconditions met starts a fresh (not-yet-started) gate — the '
        'probe loop actually runs', () async {
      final probe = _FakeProbe();
      final gate = SyncGate(probe: probe, onGatePassed: () async {});
      addTearDown(gate.dispose);

      applySyncPreconditions(
        autoSyncEnabled: true,
        hasMembership: true,
        gate: gate,
      );
      await pumpEventQueue();

      expect(probe.checkCalls, greaterThan(0));
    });

    test(
      'autoSyncEnabled: false never starts the gate\'s probe loop',
      () async {
        final probe = _FakeProbe();
        final gate = SyncGate(probe: probe, onGatePassed: () async {});
        addTearDown(gate.dispose);

        applySyncPreconditions(
          autoSyncEnabled: false,
          hasMembership: true,
          gate: gate,
        );
        await pumpEventQueue();

        expect(probe.checkCalls, 0);
      },
    );

    test('autoSyncEnabled: false stops an already-running gate — a pending '
        'backoff never fires another probe', () {
      // Fake time (#705): the old assertion was "no probe fired in the next
      // real 60ms", three times the 20ms backoff. Under fake time the window
      // is free, so it becomes a full hour — a loop that ignored the stop and
      // kept probing, at any backoff length, growing or capped, would have
      // fired dozens of probes inside it. Same property, far more of it.
      fakeAsync((async) {
        final probe = _FakeProbe(result: false); // keeps backing off
        final gate = SyncGate(
          probe: probe,
          onGatePassed: () async {},
          initialBackoff: const Duration(milliseconds: 20),
        );
        addTearDown(gate.dispose);
        gate.start();
        async.flushMicrotasks();
        final callsWhileRunning = probe.checkCalls;
        expect(
          callsWhileRunning,
          greaterThan(0),
          reason: 'sanity check: the loop really is running',
        );

        applySyncPreconditions(
          autoSyncEnabled: false,
          hasMembership: true,
          gate: gate,
        );
        async.elapse(const Duration(hours: 1));

        expect(
          probe.checkCalls,
          callsWhileRunning,
          reason: 'stop() must cancel the backoff timer',
        );
      });
    });

    test('autoSyncEnabled: true re-arms a gate previously stopped by this '
        'same function (the toggle-back-on case)', () async {
      final probe = _FakeProbe();
      final gate = SyncGate(probe: probe, onGatePassed: () async {});
      addTearDown(gate.dispose);
      gate.start();
      await pumpEventQueue(); // passes immediately, hands off to "engine"
      applySyncPreconditions(
        autoSyncEnabled: false,
        hasMembership: true,
        gate: gate,
      );
      final callsWhileOff = probe.checkCalls;

      applySyncPreconditions(
        autoSyncEnabled: true,
        hasMembership: true,
        gate: gate,
      );
      await pumpEventQueue();

      expect(probe.checkCalls, greaterThan(callsWhileOff));
    });

    test('no membership: auto-sync on is NOT enough to start the gate — no '
        'probe, no connect churn while the user is still on the '
        'create-organization step (#622, FR-OF-3, FR-ONB-2/D-3)', () async {
      final probe = _FakeProbe();
      final gate = SyncGate(probe: probe, onGatePassed: () async {});
      addTearDown(gate.dispose);

      applySyncPreconditions(
        autoSyncEnabled: true,
        hasMembership: false,
        gate: gate,
      );
      await pumpEventQueue();

      expect(
        probe.checkCalls,
        0,
        reason: 'nothing to sync — and nothing that could authenticate — yet',
      );
    });

    test('no membership stops an already-running gate too — a pending backoff '
        'fires no further probe (the membership-lost case, #125)', () {
      fakeAsync((async) {
        final probe = _FakeProbe(result: false); // keeps backing off
        final gate = SyncGate(
          probe: probe,
          onGatePassed: () async {},
          initialBackoff: const Duration(milliseconds: 20),
        );
        addTearDown(gate.dispose);
        gate.start();
        async.flushMicrotasks();
        final callsWhileRunning = probe.checkCalls;
        expect(
          callsWhileRunning,
          greaterThan(0),
          reason: 'sanity check: the loop really is running',
        );

        applySyncPreconditions(
          autoSyncEnabled: true,
          hasMembership: false,
          gate: gate,
        );
        // An hour of fake time, where this used to be a real 60ms window —
        // see the sibling auto-sync test above.
        async.elapse(const Duration(hours: 1));

        expect(
          probe.checkCalls,
          callsWhileRunning,
          reason: 'losing the membership must cancel the backoff timer too',
        );
      });
    });

    test('membership gained: a gate stopped for lack of one starts probing AND '
        'connects — this is what makes sync begin the moment '
        'POST /v1/organizations returns 201, with no reload (#622)', () async {
      final probe = _FakeProbe();
      var connects = 0;
      final gate = SyncGate(probe: probe, onGatePassed: () async => connects++);
      addTearDown(gate.dispose);

      applySyncPreconditions(
        autoSyncEnabled: true,
        hasMembership: false,
        gate: gate,
      );
      await pumpEventQueue();
      expect(probe.checkCalls, 0, reason: 'sanity check: still onboarding');

      // The false → true edge organizationProvider emits on creation.
      applySyncPreconditions(
        autoSyncEnabled: true,
        hasMembership: true,
        gate: gate,
      );
      await pumpEventQueue();

      expect(probe.checkCalls, greaterThan(0));
      expect(
        connects,
        1,
        reason: 'the gate passed through to connect, no app restart needed',
      );
    });

    test('a membership does not override the user\'s auto-sync choice — both '
        'must hold (FR-ST-1 not regressed by the new dimension)', () async {
      final probe = _FakeProbe();
      final gate = SyncGate(probe: probe, onGatePassed: () async {});
      addTearDown(gate.dispose);

      applySyncPreconditions(
        autoSyncEnabled: false,
        hasMembership: true,
        gate: gate,
      );
      await pumpEventQueue();

      expect(probe.checkCalls, 0);
    });
  });

  group('connectIfAllowed (#622 — the last word before db.connect())', () {
    test('no membership: never connects, even though a probe just passed — '
        'this is the membership-lost-mid-probe case, the one '
        'applySyncPreconditions alone cannot cover', () async {
      var connects = 0;

      await connectIfAllowed(
        alreadyConnected: false,
        hasMembership: false,
        connect: () async => connects++,
      );

      expect(connects, 0);
    });

    test('membership and not connected: connects exactly once', () async {
      var connects = 0;

      await connectIfAllowed(
        alreadyConnected: false,
        hasMembership: true,
        connect: () async => connects++,
      );

      expect(connects, 1);
    });

    test('already connected: does not connect again — a passing probe (or a '
        'concurrent manual "sync now") must not stack a second connect on a '
        'live engine', () async {
      var connects = 0;

      await connectIfAllowed(
        alreadyConnected: true,
        hasMembership: true,
        connect: () async => connects++,
      );

      expect(connects, 0);
    });

    test('awaits the connect it issues, so the gate\'s own callback does not '
        'resolve before the engine has actually been asked', () async {
      final started = Completer<void>();
      final finish = Completer<void>();
      var done = false;

      final call = connectIfAllowed(
        alreadyConnected: false,
        hasMembership: true,
        connect: () {
          started.complete();
          return finish.future;
        },
      ).then((_) => done = true);

      await started.future;
      await pumpEventQueue();
      expect(done, isFalse, reason: 'still inside connect()');

      finish.complete();
      await call;
      expect(done, isTrue);
    });
  });

  group('membershipChangeHandler (#622 — the composed membership '
      'listener)', () {
    test('true: remembers the new value AND starts the gate\'s probe loop — '
        'the org-created edge, sync begins with no reload', () async {
      final probe = _FakeProbe();
      final gate = SyncGate(probe: probe, onGatePassed: () async {});
      addTearDown(gate.dispose);
      bool? remembered;

      final handler = membershipChangeHandler(
        rememberMembership: (has) => remembered = has,
        autoSyncEnabled: () => true,
        gate: gate,
      );
      handler(true);
      await pumpEventQueue();

      expect(remembered, isTrue);
      expect(
        probe.checkCalls,
        greaterThan(0),
        reason: 'the probe loop is what turns into a connect attempt',
      );
    });

    test('false: remembers the loss AND stops the gate — a pending backoff '
        'fires no further probe (#125 membership loss)', () {
      fakeAsync((async) {
        final probe = _FakeProbe(result: false); // keeps backing off
        final gate = SyncGate(
          probe: probe,
          onGatePassed: () async {},
          initialBackoff: const Duration(milliseconds: 20),
        );
        addTearDown(gate.dispose);
        gate.start();
        async.flushMicrotasks();
        final callsWhileRunning = probe.checkCalls;
        expect(callsWhileRunning, greaterThan(0), reason: 'sanity check');
        bool? remembered;

        final handler = membershipChangeHandler(
          rememberMembership: (has) => remembered = has,
          autoSyncEnabled: () => true,
          gate: gate,
        );
        handler(false);
        // An hour of fake time, where this used to be a real 60ms window —
        // a loop that ignored the stop would fire many probes inside it.
        async.elapse(const Duration(hours: 1));

        expect(remembered, isFalse);
        expect(probe.checkCalls, callsWhileRunning);
      });
    });

    test('auto-sync off: still remembers the membership (the connector reads '
        'it on every credential fetch) but never starts the gate', () async {
      final probe = _FakeProbe();
      final gate = SyncGate(probe: probe, onGatePassed: () async {});
      addTearDown(gate.dispose);
      bool? remembered;

      final handler = membershipChangeHandler(
        rememberMembership: (has) => remembered = has,
        autoSyncEnabled: () => false,
        gate: gate,
      );
      handler(true);
      await pumpEventQueue();

      expect(remembered, isTrue);
      expect(probe.checkCalls, 0);
    });

    test(
      'reads the auto-sync setting at call time, not at wiring time — the '
      'listener is built once per session and outlives every toggle',
      () async {
        final probe = _FakeProbe();
        final gate = SyncGate(probe: probe, onGatePassed: () async {});
        addTearDown(gate.dispose);
        var autoSync = false;

        final handler = membershipChangeHandler(
          rememberMembership: (_) {},
          autoSyncEnabled: () => autoSync,
          gate: gate,
        );
        handler(true);
        await pumpEventQueue();
        expect(
          probe.checkCalls,
          0,
          reason: 'sanity check: auto-sync still off',
        );

        autoSync = true;
        handler(true);
        await pumpEventQueue();

        expect(probe.checkCalls, greaterThan(0));
      },
    );
  });

  // The wiring #664/D-38 turns on: WHO the store is opened for, resolved from
  // the app's own auth session before `powerSyncProvider` opens anything. The
  // provider body itself cannot be awaited in a test (see
  // `debugOpenPowerSyncDatabase`), so its one new input is pinned here.
  group('storeOwnerProvider (#664, D-38)', () {
    test('waits for the session to resolve rather than sampling it — a boot '
        'that sampled would read "signed out" and defer the check for the '
        'whole session, leaving the previous user\'s rows in place', () async {
      final container = ProviderContainer(
        overrides: [
          authControllerProvider.overrideWith(
            () => _SlowAuthController(_sessionWith(_idTokenFor('sub-user-b'))),
          ),
        ],
      );
      addTearDown(container.dispose);

      expect(
        container.read(authControllerProvider).isLoading,
        isTrue,
        reason: 'sanity check: sampling right now would see no session at all',
      );

      final owner = await container.read(storeOwnerProvider.future);

      expect(owner, isA<KnownOwner>());
      expect((owner as KnownOwner).subject, 'sub-user-b');
    });

    test('a boot that resolves logged-out classifies as SignedOutOwner, which '
        'defers rather than purging (#664 AC 2)', () async {
      final container = ProviderContainer(
        overrides: [
          authControllerProvider.overrideWith(() => _SlowAuthController(null)),
        ],
      );
      addTearDown(container.dispose);

      expect(
        await container.read(storeOwnerProvider.future),
        isA<SignedOutOwner>(),
      );
    });

    test('a session whose id token carries no readable subject is unproven, '
        'and therefore purges', () async {
      final container = ProviderContainer(
        overrides: [
          authControllerProvider.overrideWith(
            () => _SlowAuthController(_sessionWith('')),
          ),
        ],
      );
      addTearDown(container.dispose);

      expect(
        await container.read(storeOwnerProvider.future),
        isA<UnprovenOwner>(),
        reason:
            'the offline stale-session placeholder can carry an empty id '
            'token, and a store we cannot attribute is not handed over',
      );
    });
  });

  group('ensureStoreOwnershipOrTeardown (#664, D-38 - the wiring itself)', () {
    test(
      'a clean check purges and does NOT hand the database to teardown',
      () async {
        final guard = TeardownGuard();
        final prefs = _MarkerPrefs()..values[kLocalStoreSubjectKey] = 'sub-a';
        var purges = 0;
        var closes = 0;

        await ensureStoreOwnershipOrTeardown(
          owner: const KnownOwner('sub-b'),
          prefs: prefs,
          purge: () async => purges++,
          guard: guard,
          closeDb: () async => closes++,
        );

        expect(purges, 1);
        expect(closes, 0, reason: 'the session is live; ref.onDispose owns it');
        expect(prefs.values[kLocalStoreSubjectKey], 'sub-b');
      },
    );

    test('the same subject is a no-op: no purge, no teardown', () async {
      final guard = TeardownGuard();
      final prefs = _MarkerPrefs()..values[kLocalStoreSubjectKey] = 'sub-a';
      var purges = 0;
      var closes = 0;

      await ensureStoreOwnershipOrTeardown(
        owner: const KnownOwner('sub-a'),
        prefs: prefs,
        purge: () async => purges++,
        guard: guard,
        closeDb: () async => closes++,
      );

      expect(purges, 0);
      expect(closes, 0);
    });

    test(
      'a failed purge rethrows AND closes the database exactly once, so the '
      'retry does not open a second instance against the same file',
      () async {
        final guard = TeardownGuard();
        var closes = 0;
        final closed = Completer<void>();

        await expectLater(
          ensureStoreOwnershipOrTeardown(
            owner: const KnownOwner('sub-b'),
            prefs: _MarkerPrefs()..values[kLocalStoreSubjectKey] = 'sub-a',
            purge: () async => throw StateError('wipe failed'),
            guard: guard,
            closeDb: () async {
              closes++;
              await Future<void>.delayed(const Duration(milliseconds: 5));
              closed.complete();
            },
          ),
          throwsA(isA<StateError>()),
          reason:
              'never hand out a store we failed to clean - powerSyncProvider '
              'erroring is the correct outcome',
        );

        await guard.waitForPrior();
        expect(closes, 1);
        expect(
          closed.isCompleted,
          isTrue,
          reason: 'the next build waits for the close instead of racing it',
        );
      },
    );

    test('a close that ALSO fails does not poison the guard for every later '
        'caller', () async {
      final guard = TeardownGuard();

      await expectLater(
        ensureStoreOwnershipOrTeardown(
          owner: const KnownOwner('sub-b'),
          prefs: _MarkerPrefs()..values[kLocalStoreSubjectKey] = 'sub-a',
          purge: () async => throw StateError('wipe failed'),
          guard: guard,
          closeDb: () async => throw StateError('close failed'),
        ),
        throwsA(isA<StateError>()),
      );

      await expectLater(
        guard.waitForPrior(),
        completes,
        reason:
            'a rejected future left on the guard would rethrow out of every '
            'later waitForPrior(), wedging the sync layer until a reload',
      );
    });
  });
}

/// An in-memory [LocalPrefs] for the ownership-marker tests.
class _MarkerPrefs implements LocalPrefs {
  final Map<String, String> values = {};

  @override
  String? read(String key) => values[key];

  @override
  void write(String key, String value) => values[key] = value;

  @override
  void remove(String key) => values.remove(key);
}
