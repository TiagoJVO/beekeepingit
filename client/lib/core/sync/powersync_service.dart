import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:meta/meta.dart';
import 'package:powersync/powersync.dart';

import '../../features/organization/organization_repository.dart';
import '../../features/profile/profile_repository.dart';
import '../../features/settings/sync_settings_repository.dart';
import '../auth/auth_controller.dart';
import '../diagnostics/log.dart';
import '../storage/local_prefs.dart';
import 'connectivity_probe.dart';
import 'connectivity_signal.dart';
import 'data_version_lock.dart';
import 'local_store.dart';
import 'local_store_owner.dart';
import 'powersync_connector.dart';
import 'powersync_local_store.dart';
import 'powersync_schema.dart';
import 'sync_gate.dart';

const _dbFilename = 'beekeepingit.db';

/// Test-only seam over the single step in [powerSyncProvider] that needs a
/// real device: constructing and initializing the on-device
/// [PowerSyncDatabase]. When non-null, [_openDatabase] calls this instead.
///
/// Why it exists (#286): `PowerSyncDatabase`'s *constructor* immediately
/// registers the database path in PowerSync's process-wide active-instance
/// registry (`ActiveDatabaseGroup`), and only `close()` deregisters it —
/// after awaiting the same initialization the constructor kicked off. Under
/// `testWidgets` that initialization never resolves: its real disk/isolate
/// I/O doesn't progress under the widget binding's fake-async clock (probed
/// locally: `initialize()` completes in a plain `test()`, and is still
/// pending after 2s of pumped time inside `testWidgets`). So the provider
/// body below stays suspended right here, never reaches its `ref.onDispose`,
/// and the registration is never released — the same outcome an *erroring*
/// open would have. Every widget test rendering a screen that watches
/// `syncStatusProvider` (or any repository provider) therefore leaked one
/// registration, and PowerSync logged "Multiple instances for the same
/// database have been detected" from the second one onward — hundreds of
/// lines of noise across an otherwise green `flutter test` run.
///
/// `test/flutter_test_config.dart` sets this once for the whole suite to a
/// future that never completes, which is what widget tests already observe
/// today (`powerSyncProvider` stays pending) minus the leaked database
/// handle and the stray on-disk `beekeepingit.db`. A widget test that needs
/// a *resolved* sync session still overrides the Riverpod providers it
/// depends on, as `account_screen_test.dart`/`app_shell_test.dart` already
/// do; awaiting `powerSyncProvider` itself without an override hangs until
/// the test times out.
///
/// Never set outside tests — production leaves it null and opens the real
/// database below.
@visibleForTesting
Future<PowerSyncDatabase> Function()? debugOpenPowerSyncDatabase;

/// Opens (and initializes) the on-device database, honoring the
/// [debugOpenPowerSyncDatabase] test seam.
Future<PowerSyncDatabase> _openDatabase() async {
  final openOverride = debugOpenPowerSyncDatabase;
  if (openOverride != null) return openOverride();

  final db = PowerSyncDatabase(schema: appSchema, path: _dbFilename);
  await db.initialize();
  return db;
}

/// The durable key-value seam (`localStorage` on web, a silent no-op on the
/// VM) [powerSyncProvider] reads the store-owner marker through (#664, D-38 —
/// `local_store_owner.dart`). A provider rather than a bare
/// `createLocalPrefs()` call so a test can substitute the marker's storage
/// without a browser, matching how `local_data_purge.dart` exposes its own
/// `AuthPlatform` seam. Feature repositories that only ever cache their own
/// snapshots keep constructing theirs directly.
final localPrefsProvider = Provider<LocalPrefs>((ref) => createLocalPrefs());

/// Empties the store of another organization's records; a test makes it fail.
final storeWipeProvider = Provider<Future<void> Function(PowerSyncDatabase)>(
  (ref) =>
      (db) => PowerSyncLocalStore(db).clear(),
);

/// Who the local store belongs to this session — the input to #664/D-38's
/// ownership check, read by [powerSyncProvider] before it opens anything.
///
/// **Awaits the session (`.future`), never samples it (`.value`), and that
/// distinction is the whole point.** [powerSyncProvider] is NOT only built
/// after login: `app.dart` watches `notificationCheckProvider` on the first
/// frame, which keeps `todosStreamProvider` alive, which awaits
/// `todosRepositoryProvider` → [powerSyncProvider] with no auth or org gate in
/// between. So this runs on every cold start, concurrently with
/// `AuthController.build()` — which on an offline boot spends up to 5s
/// attempting a refresh before falling back to its stale-session placeholder,
/// while opening a local SQLite/OPFS database takes milliseconds. Sampling
/// there would read "signed out" on a plain browser restart and defer the
/// check for the whole session, leaving the previous user's rows in place for
/// the person who just signed in.
///
/// `ref.read`, not `ref.watch`: a re-classification must never rebuild
/// [powerSyncProvider], which would tear down and reopen the database on
/// every token refresh. Signing in or out does rebuild it
/// ([_rebuildOnSignInOrOut], #842), after invalidating this provider.
final storeOwnerProvider = FutureProvider<StoreOwner>((ref) async {
  final session = await ref.read(authControllerProvider.future);
  return storeOwnerFromSession(
    signedIn: session != null,
    idToken: session?.idToken,
  );
});

/// Serializes a sequence of async teardowns against the *next* caller's
/// startup — the general pattern behind [powerSyncProvider]'s dispose-race
/// fix (HIGH finding: Riverpod's `ref.onDispose` is `void Function()`, so it
/// never awaits whatever Future a callback returns; without this, a rebuild
/// soon after disposal — logout → fresh login, or the #125 membership-loss
/// purge's `ref.invalidate` — could open a new [PowerSyncDatabase] against
/// the same on-disk file while the previous one's `db.close()` is still in
/// flight, producing PowerSync's own "Multiple instances for the same
/// database" warning, per its own docs "unexpected results").
///
/// `@visibleForTesting` and standalone (no PowerSync/Riverpod dependency) so
/// the actual serialization logic is unit-testable with fake delayed
/// Futures, independent of a real PowerSyncDatabase or widget lifecycle.
@visibleForTesting
class TeardownGuard {
  Future<void>? _pending;

  /// Awaits any teardown registered by a previous [registerTeardown] call
  /// that hasn't finished yet, also one registered while waiting: a failed
  /// ownership check queues its close late. Resolves at once if nothing is
  /// pending.
  Future<void> waitForPrior() async {
    Future<void>? awaited;
    while (_pending != null && !identical(_pending, awaited)) {
      await (awaited = _pending);
    }
  }

  /// Registers [teardown] so the *next* [waitForPrior] call awaits it, along
  /// with any teardown still in flight. Fire-and-forget by design — [teardown]
  /// starts running immediately but is never awaited here, mirroring the
  /// synchronous-callback constraint of Riverpod's `ref.onDispose` this
  /// exists to work around.
  ///
  /// Chains rather than overwrites. Two disposals in quick succession — logout
  /// straight into a fresh login, or #125's membership-loss purge landing on
  /// top of one — would otherwise drop the FIRST teardown from what the next
  /// [waitForPrior] awaits, and that guarantee is the entire reason this class
  /// exists: it is what stops a new [PowerSyncDatabase] opening against a file
  /// the previous `close()` is still holding. [teardown] is invoked before the
  /// chain is built, so the fire-and-forget contract is unchanged — only the
  /// *awaiting* is combined, never the starting.
  void registerTeardown(Future<void> Function() teardown) {
    final prior = _pending;
    final current = teardown();
    _pending = prior == null
        ? current
        : Future.wait<void>([prior, current]).then((_) {});
  }
}

/// Process-wide by necessity: the race [TeardownGuard] guards against is
/// between *separate* [powerSyncProvider] instances (e.g. a disposed
/// ProviderScope followed by a fresh one), which by definition don't share a
/// `ref` to hang shared state off of.
final _teardownGuard = TeardownGuard();

/// Hands a test the teardowns still pending and forgets them, so one waiting on
/// an open that never completes cannot hold up the next test.
@visibleForTesting
Future<void> debugTakeStoreTeardowns() {
  final pending = _teardownGuard.waitForPrior();
  _teardownGuard._pending = null;
  return pending;
}

/// #664/D-38's ownership check as [powerSyncProvider] actually performs it:
/// run [ensureLocalStoreBelongsTo], and if it throws, make sure the database
/// handle that was already opened still gets closed before the failure
/// propagates.
///
/// A failure **must** propagate — `powerSyncProvider` erroring is the correct
/// outcome for "could not prove this store is yours", never handing it out
/// anyway. But at the call site `ref.onDispose` has not adopted the database
/// yet, so nothing else in the app would ever close that handle, and the
/// provider's retry would then open a SECOND instance against the same file
/// (PowerSync's own docs: "unexpected results"). Handing it to the same
/// [TeardownGuard] the live session uses makes the next build wait for the
/// close instead of racing it.
///
/// [closeDb] is wrapped because a rejected future left on the guard would
/// rethrow out of every later `waitForPrior()`, wedging the tab's sync layer
/// until a full reload — so a close that also fails is logged, not surfaced.
/// The *original* error still wins, which is the one worth reporting.
///
/// `@visibleForTesting` and parameterised over the guard and the close, in
/// the same style as [applySyncPreconditions] and [sessionTeardown] below,
/// because the suite's `debugOpenPowerSyncDatabase` stub never completes —
/// so this ordering is unreachable through `powerSyncProvider` itself.
@visibleForTesting
Future<void> ensureStoreOwnershipOrTeardown({
  required StoreOwner owner,
  required LocalPrefs prefs,
  required Future<void> Function() purge,
  required TeardownGuard guard,
  required Future<void> Function() closeDb,
  bool Function()? stillCurrent,
}) async {
  await _closingOnFailure(guard: guard, closeDb: closeDb, () async {
    final purged = await ensureLocalStoreBelongsTo(
      owner: owner,
      prefs: prefs,
      purge: purge,
      stillCurrent: stillCurrent,
    );
    if (purged) {
      // The only place in the client that destroys unsynced work with no user
      // action, and a security-relevant event on a shared device (NFR-SEC-1),
      // so it is recorded — the way both other purge sites already log. The
      // subject itself is deliberately NOT logged.
      appLog(
        'local store purged on open: the signed-in subject differs from the '
        'one it was opened for, or could not be proven (D-38, #664)',
        name: 'sync',
      );
    }
  });
}

/// Runs a check of the opened store. When it throws, the handle is queued to be
/// closed and the failure propagates: the store is not handed out.
Future<void> _closingOnFailure(
  Future<void> Function() check, {
  required TeardownGuard guard,
  required Future<void> Function() closeDb,
}) async {
  try {
    await check();
  } on Object {
    guard.registerTeardown(() async {
      try {
        await closeDb();
      } on Object catch (e, st) {
        appLog(
          'closing the store after a failed check also failed',
          name: 'sync',
          level: LogLevel.error,
          error: e,
          stackTrace: st,
        );
      }
    });
    rethrow;
  }
}

/// Rebuilds [powerSyncProvider] when the session settles on the other side of
/// signed in than the one it was built for. A renewed token changes nothing.
/// Returns true when that is already so: the owner was read too long ago.
bool _rebuildOnSignInOrOut(Ref ref, {required bool signedIn}) {
  var stale = false;
  ref.listen<AsyncValue<AuthSession?>>(authControllerProvider, (_, auth) {
    if (auth.isLoading || !auth.hasValue) return;
    if ((auth.value != null) == signedIn) return;
    stale = true;
    ref.invalidate(storeOwnerProvider);
    ref.invalidateSelf();
  }, fireImmediately: true);
  return stale;
}

/// Opens the database and makes sure it is [owner]'s before anyone reads it.
/// When the check fails it has already queued the close.
Future<PowerSyncDatabase> _openOwnedDatabase(
  StoreOwner owner,
  LocalPrefs prefs, {
  required bool Function() disposed,
  required bool Function() stillCurrent,
  required Future<void> Function(PowerSyncDatabase) wipe,
  required void Function() cacheAgain,
}) async {
  final db = await _openDatabase();
  // The session may have ended during the open, and the store on this disk may
  // be the next user's by now: leave it for whoever opens it next to check.
  if (disposed()) return db;

  // The store just opened may belong to a PREVIOUS user of this shared device
  // (#664, D-38, FR-TEN-1/FR-TEN-2/NFR-SEC-1). `_dbFilename` is a constant, so
  // every account on this browser profile opens the same on-disk database, and
  // closing the browser without logging out leaves it fully populated — the
  // two existing purge triggers (logout, membership loss) never fire on that
  // path. This is the third: compare the signed-in OIDC subject against the
  // one the store was opened for and wipe before anyone reads it. The SAME
  // subject returning (token expiry, browser restart) keeps their unsynced
  // offline work (FR-OF-1, #664 AC 2).
  //
  // Deliberately here — after the open, before the connector/gate wiring below
  // and before any repository can hold a `LocalStoreEngine` over this database
  // — so no read of another user's rows is even briefly possible.
  await ensureStoreOwnershipOrTeardown(
    owner: owner,
    prefs: prefs,
    purge: () async {
      // The wipe goes through [PowerSyncLocalStore] rather than
      // `db.disconnectAndClear()` directly, so it uses the same NFR-ARC-2 seam
      // (#55) the other two purge sites do.
      await PowerSyncLocalStore(db).clear();
      // Empty now, so filled for no organization.
      prefs.remove(kLocalStoreOrgKey);
      if (!stillCurrent()) return;
      // ...and the sibling `localStorage` caches, which are just as much the
      // previous user's: `bk.profile`/`bk.organization` are read as
      // last-known-good whenever a post-login fetch fails or the device is
      // offline, so leaving them would hand user B user A's identity and org
      // id one storage layer over (see `kPerUserPrefsKeys`).
      clearPerUserPrefs(prefs);
      cacheAgain();
    },
    guard: _teardownGuard,
    closeDb: db.close,
    stillCurrent: stillCurrent,
  );
  // And it may belong to the person's previous organization (#1014).
  if (!disposed() && stillCurrent()) {
    await _closingOnFailure(
      guard: _teardownGuard,
      closeDb: db.close,
      () =>
          ensureLocalStoreIsOfOrganization(prefs: prefs, wipe: () => wipe(db)),
    );
  }
  return db;
}

/// The teardown of a session disposed before it was wired (#694): waits for the
/// open and the ownership check, then closes once. Never fails, or every later
/// [TeardownGuard.waitForPrior] would.
Future<void> _closeOnceOpen(Future<PowerSyncDatabase> opening) async {
  final PowerSyncDatabase db;
  try {
    db = await opening;
  } on Object {
    return; // Reported by the provider; the check closes its own handle.
  }
  try {
    await db.close();
  } on Object catch (e, st) {
    appLog(
      'closing an abandoned store failed',
      name: 'sync',
      level: LogLevel.error,
      error: e,
      stackTrace: st,
    );
  }
}

/// Runs a fetch for the cache it writes; offline, there is nothing to keep.
Future<void> _cached(Future<Object?> Function() fetch) async {
  try {
    await fetch();
  } on Exception catch (e, st) {
    appLog(
      'caching again after a purge failed',
      name: 'sync',
      error: e,
      stackTrace: st,
    );
  }
}

/// What a disposed, or signed-out, [powerSyncProvider] hands back: nothing.
Future<PowerSyncSession> _abandoned() => Completer<PowerSyncSession>().future;

/// Opens the on-device PowerSync database (local SQLite over OPFS/IndexedDB on
/// web) and connects it to the backend via [BeekeepingitConnector] — gated by
/// [SyncGate] (FR-OF-3, sync.md §7.1): the first `connect()` call, and every
/// reconnect after the link drops, waits for a passing connectivity-quality
/// probe rather than firing on the mere presence of "online".
///
/// **Not necessarily built after login.** This doc used to say so, and that
/// was wrong: `app.dart` watches `notificationCheckProvider` unconditionally
/// on the first frame, which `ref.listen`s `todosStreamProvider`, which awaits
/// `todosRepositoryProvider` — and that awaits *this* provider ahead of any
/// auth or org gate. So this body runs on every cold start, racing
/// `AuthController.build()`. That is why it awaits [storeOwnerProvider] rather
/// than sampling the auth state, and stays pending while signed out (#842).
///
/// Exposes the live [BeekeepingitConnector] and [SyncGate] too (not just the
/// db): #58's manual "sync now" needs to bypass the gate and
/// disconnect()/connect() the *same* connector — re-creating one would drop
/// its request-level state for no reason and diverge from how `connect()` is
/// normally called once at startup.
final powerSyncProvider = FutureProvider<PowerSyncSession>((ref) async {
  // Registered before anything is opened (#694): a disposal at any later await
  // must still close what was, or is being, opened.
  Future<PowerSyncDatabase>? opening;
  void Function()? disposeSession;
  var disposed = false;
  ref.onDispose(() {
    disposed = true;
    final wired = disposeSession;
    final pending = opening;
    if (wired != null) {
      wired();
    } else if (pending != null) {
      _teardownGuard.registerTeardown(() => _closeOnceOpen(pending));
    }
  });

  // Serialize against the previous instance's teardown (see [TeardownGuard]'s
  // doc) — without this, a rebuild soon after disposal (logout → fresh
  // login, or the #125 membership-loss purge's `ref.invalidate`) could open a
  // new [PowerSyncDatabase] against the same on-disk file while the old
  // one's `db.close()` is still in flight.
  await _teardownGuard.waitForPrior();
  if (!ref.mounted) return _abandoned();

  // WHO is opening this store — resolved BEFORE anything is opened (#664,
  // D-38). [storeOwnerProvider] awaits the session rather than sampling it;
  // see its doc for why that ordering is the fix and not a detail.
  final owner = await ref.read(storeOwnerProvider.future);
  if (!ref.mounted) return _abandoned();
  // Signed out, the store is left closed, not purged (#842, D-38): it stays on
  // disk for whoever wrote it, and nothing can read it meanwhile.
  final signedIn = owner is! SignedOutOwner;
  final stale = _rebuildOnSignInOrOut(ref, signedIn: signedIn);
  if (stale || !signedIn) return _abandoned();
  final prefs = ref.read(localPrefsProvider);

  // Tabs share storage, not memory: another user can have signed in without
  // this tab having heard of it yet.
  final auth = ref.read(authControllerProvider.notifier);
  final subject = owner is KnownOwner ? owner.subject : null;
  bool stillCurrent() => !auth.isStoredForAnother(subject);

  // Not while another version of the sync library has the data open (#1067).
  // Staying pending also keeps whatever is queued on this provider, a purge
  // above all, away from it; the page reloads when the other version is gone.
  final mayOpen = await ref.read(dataVersionGateProvider).enter();
  if (!mayOpen || !ref.mounted || !stillCurrent()) return _abandoned();
  final pending = opening = _openOwnedDatabase(
    owner,
    prefs,
    disposed: () => disposed,
    stillCurrent: stillCurrent,
    wipe: ref.read(storeWipeProvider),
    // The purge can clear what the server had already answered the current
    // user, whose next offline start needs it (#1124): ask again.
    cacheAgain: () {
      if (!ref.mounted) return;
      if (ref.read(organizationProvider.exists)) {
        unawaited(_cached(ref.read(organizationRepositoryProvider).fetchMine));
      }
      if (ref.read(profileProvider.exists)) {
        unawaited(_cached(ref.read(profileRepositoryProvider).fetch));
      }
    },
  );
  final db = await pending;
  // Never hand out a store whose owner was not checked.
  if (!ref.mounted || !stillCurrent()) return _abandoned();

  // Read into a local rather than handing the connector a `ref` to re-read
  // (#622): [BeekeepingitConnector] outlives this provider — PowerSync can
  // still call `fetchCredentials` during the fire-and-forget teardown
  // ([TeardownGuard]) — and a connector holding a `ref` would tie a
  // long-lived, engine-owned object to a Riverpod lifecycle it doesn't
  // control. The `ref.listen` further down keeps this local current for the
  // whole live session; once that subscription is closed on dispose the local
  // simply freezes at its last value, which is the right answer for a session
  // being torn down. (Since #675 this is one of three mechanisms rather than
  // the lone exception: the connector's token read just below is session-scoped
  // via [sessionScopedAccessToken], and the rearm callback further down can no
  // longer fire after disposal at all, because [sessionTeardown] cancels its
  // subscription in the synchronous half of `ref.onDispose`.)
  var hasMembership = ref.read(hasOrganizationProvider);

  // An organization answered before the store was open left no marker when the
  // store was emptied on the way; only if already there, so this asks nothing.
  if (prefs.read(kLocalStoreOrgKey) == null &&
      ref.read(organizationProvider.exists)) {
    final organization = ref.read(organizationProvider);
    final answered = organization.value;
    if (!organization.isLoading && answered != null && !answered.fromCache) {
      prefs.write(kLocalStoreOrgKey, answered.id);
    }
  }
  final filledFor = StoreOrganization(prefs);
  // The store, the server or a sync token named another organization (#1014,
  // #1124). While the store is still the cached organization's, this device has
  // not heard of the move: ask the server. Else reopen the store, once. In a
  // browser every tab uploads through one of them (powersync's shared sync
  // worker), so a tab left open for the old organization would hold back what
  // the others queued. The reopening runs outside the upload, which it closes
  // the database under.
  var reopening = false;
  void onOrganizationMismatch() {
    if (!ref.mounted) return;
    try {
      filledFor.check();
      // Through the container: `ref` would report a circular dependency.
      unawaited(ref.container.read(organizationProvider.notifier).confirm());
    } on StoreOrganizationChanged {
      if (reopening) return;
      reopening = true;
      Timer.run(() {
        if (!ref.mounted) return;
        ref.container.invalidate(organizationProvider);
        ref.invalidateSelf();
      });
    }
  }

  final connector = BeekeepingitConnector(
    // Session-scoped rather than a bare `ref.read` (#675): the connector can
    // still be asked for credentials after this provider is disposed, and
    // `Ref.mounted` is what makes that
    // resolve to "no credentials" instead of throwing inside PowerSync. See
    // [sessionScopedAccessToken] for why nothing here may be captured.
    getAccessToken: sessionScopedAccessToken(
      sessionAlive: () => ref.mounted,
      readAccessToken: () =>
          ref.read(authControllerProvider.notifier).accessToken(),
    ),
    hasMembership: () => hasMembership,
    checkStore: filledFor.check,
    sessionOrganization: () => filledFor.id,
    onOrganizationMismatch: onOrganizationMismatch,
  );
  final probe = HttpConnectivityProbe();

  // Tracks the engine's own connectivity so a connect attempt is only ever
  // issued while actually disconnected — guards against the gate's own probe
  // loop and a concurrent manual "sync now" (SyncGate.requestSync) both
  // resolving to a connect() call around the same time.
  var connected = false;

  final gate = SyncGate(
    probe: probe,
    onGatePassed: () => connectIfAllowed(
      alreadyConnected: connected,
      hasMembership: hasMembership,
      connect: () => db.connect(connector: connector),
    ),
    // The browser's `online` event, so a reconnect cuts a pending backoff
    // short and re-probes at once instead of leaving a queued offline write
    // unflushed for up to the gate's ~2-min max backoff (#240, FR-OF-3). A
    // hint only — the probe still decides whether the link is usable.
    onConnectivityRestored: createConnectivitySignal().onRestored,
  );

  // Re-arm the gate whenever the engine transitions from connected to
  // disconnected, so the *next* connect attempt is gated again instead of
  // being left to PowerSync's own unconditional retry (sync.md §7.1: the
  // gate governs "connect/flush", not just the very first attempt). Split
  // into [rearmGateOnDisconnect] (HIGH finding: this wiring previously had
  // zero test coverage) so the transition logic is unit-testable with a fake
  // `bool` stream, independent of a real PowerSyncDatabase.
  //
  // Gated by the same preconditions as everywhere else (FR-ST-1 #81, #622):
  // re-arming unconditionally here would undo a user's "auto-sync off" choice
  // the moment a manual "sync now" (`syncNowProvider` → `SyncGate.requestSync`,
  // which bypasses the gate entirely) connects and then later disconnects —
  // this is the one other place besides the listeners below that can re-enable
  // the probe loop, so it must consult the same answers.
  final statusSub = rearmGateOnDisconnect(
    connectedStream: db.statusStream.map((status) => status.connected),
    rearm: () => applySyncPreconditions(
      autoSyncEnabled: ref.read(autoSyncEnabledProvider),
      hasMembership: hasMembership,
      gate: gate,
    ),
    onConnectedChanged: (isConnected) => connected = isConnected,
  );

  // Initial gate start, honoring the persisted auto-sync setting (FR-ST-1,
  // #81) — defaults to `true` (SyncSettingsRepository), matching the
  // unconditional `gate.start()` this replaces for anyone who never visits
  // the settings screen — and the membership precondition (#622).
  applySyncPreconditions(
    autoSyncEnabled: ref.read(autoSyncEnabledProvider),
    hasMembership: hasMembership,
    gate: gate,
  );

  // Live toggle (AC: "changing a setting takes effect without requiring a
  // reinstall"): `ref.listen`, not `ref.watch` — this must NOT rebuild (and
  // thereby tear down/reopen) the whole PowerSync session on every toggle,
  // only react to it.
  final autoSyncSub = ref.listen<bool>(autoSyncEnabledProvider, (_, enabled) {
    applySyncPreconditions(
      autoSyncEnabled: enabled,
      hasMembership: hasMembership,
      gate: gate,
    );
  });

  // The membership edge (#622). `false → true` is the one that matters: it is
  // emitted the instant `POST /v1/organizations` returns 201 (the onboarding
  // form's `OrganizationController.submit` sets `AsyncData(created)`), and
  // re-applying the preconditions here is what starts sync there and then —
  // without it the session opened during onboarding would stay gate-stopped
  // until the app was reloaded. `true → false` (the #125 membership loss) is
  // the mirror image: stop probing rather than retry a session the server has
  // stopped issuing tokens for.
  //
  // `ref.listen`, not `ref.watch`, for the same reason as the toggle above —
  // a watch would tear down and reopen the whole PowerSyncDatabase on every
  // membership transition, which is precisely the churn this issue is about.
  // The composed reaction itself lives in [membershipChangeHandler] (same
  // rationale as [rearmGateOnDisconnect]'s extraction: this wiring is what
  // decides whether an onboarded user syncs at all, so it is unit-tested
  // rather than inlined here).
  final onMembershipChanged = membershipChangeHandler(
    rememberMembership: (value) => hasMembership = value,
    autoSyncEnabled: () => ref.read(autoSyncEnabledProvider),
    gate: gate,
  );
  final membershipSub = ref.listen<bool>(
    hasOrganizationProvider,
    (_, has) => onMembershipChanged(has),
  );

  // Synchronous by construction — Riverpod's `ref.onDispose` is a
  // `void Function()` and never awaits a Future a callback returns (HIGH
  // finding). [sessionTeardown] holds the invariant that makes that safe
  // (#675): everything this session owns — both `ref.listen` handles here,
  // plus the status subscription, gate and probe in there — is detached in
  // this synchronous half, so no callback of ours can outlive the `ref` it
  // reads. Only the engine shutdown itself is deferred, stashed on
  // [TeardownGuard] for the *next* [powerSyncProvider] instance to await
  // before opening a new database.
  //
  // The rearm callback wired above deliberately keeps its plain
  // `ref.read(autoSyncEnabledProvider)`: with its subscription now cancelled
  // synchronously it stands on exactly the same footing as these two
  // listeners, and adding a second guard mechanism there would blur which one
  // is actually load-bearing.
  final teardown = sessionTeardown(
    statusSub: statusSub,
    gate: gate,
    probe: probe,
    disconnect: db.disconnect,
    close: db.close,
    disposeConnector: connector.dispose,
    guard: _teardownGuard,
  );
  disposeSession = () {
    autoSyncSub.close();
    membershipSub.close();
    teardown();
  };
  return PowerSyncSession(db: db, connector: connector, gate: gate);
});

/// Applies the two preconditions of an *automatic* sync attempt to [gate].
/// Both must hold to (re-)arm the probe loop — [SyncGate.rearm] is safe to
/// call whether the gate is freshly constructed, already running, or
/// previously stopped by this same function — and either failing stops it,
/// canceling any pending backoff timer so no further automatic connect
/// attempt is made:
///
/// - [autoSyncEnabled] — the user's own auto-sync setting
///   (`features/settings/sync_settings_repository.dart`, FR-ST-1/#81);
/// - [hasMembership] — whether the caller belongs to an organization at all
///   (`hasOrganizationProvider`, FR-ONB-2/D-3). Until they do there is nothing
///   to replicate and nothing that could authenticate: the sync token is
///   org-scoped, so every connect attempt burned a `GET /v1/sync/token` the
///   server answers `403` by design (#622 — ~8 consecutive console errors on
///   the create-organization step). Probing the link for a session that
///   cannot connect is exactly the churn FR-OF-3's gate exists to avoid.
///
/// This is the sole place those two answers are translated into gate calls,
/// so all four wiring points above ([powerSyncProvider]'s initial setup, its
/// auto-sync listener, its membership listener, and `rearmGateOnDisconnect`'s
/// callback) share one tested decision.
///
/// Never disconnects an already-connected engine (`PowerSyncDatabase.connect`
/// is not [gate]'s to tear down, and an in-flight atomic push must not be
/// interrupted — FR-OF-2): a failing precondition only prevents *future*
/// automatic (re)connect attempts, matching FR-OF-3's framing of the gate as
/// an optimization over *when* to attempt a sync, never a hard block on an
/// active one. The membership dimension keeps that shape deliberately — the
/// authoritative membership check is the server's, on every request; this only
/// spares the client a request that cannot succeed.
///
/// `@visibleForTesting` — production only calls this from
/// [powerSyncProvider].
@visibleForTesting
void applySyncPreconditions({
  required bool autoSyncEnabled,
  required bool hasMembership,
  required SyncGate gate,
}) {
  if (autoSyncEnabled && hasMembership) {
    gate.rearm();
  } else {
    gate.stop();
  }
}

/// The decision [SyncGate]'s `onGatePassed` callback makes: connect, or don't.
/// [connect] runs only when the engine is not [alreadyConnected] **and**
/// [hasMembership] holds.
///
/// - [alreadyConnected] guards against the gate's own probe loop and a
///   concurrent manual "sync now" ([SyncGate.requestSync]) both resolving to a
///   connect around the same time; `PowerSyncDatabase.connect` is not
///   something to stack on a live engine.
/// - [hasMembership] is the last word before connecting (#622). It is not
///   redundant with [applySyncPreconditions]: [SyncGate.requestSync] invokes
///   this callback **directly**, bypassing the probe loop and therefore the
///   generation check that retires a stopped loop — so a `gate.stop()` from
///   the membership listener cannot reach a request already in flight through
///   that path. Connecting without a membership is not harmless: the connector
///   answers `fetchCredentials` with `null`, which parks PowerSync in a
///   `CredentialsException` retry loop (powersync_core's
///   `streaming_sync.dart`) rather than leaving it cleanly disconnected.
///
/// Awaits [connect] so the gate's callback doesn't resolve before the engine
/// has actually been asked.
///
/// `@visibleForTesting` and free of PowerSync/Riverpod types — production only
/// calls it from [powerSyncProvider]'s `onGatePassed` (same extraction
/// rationale as [rearmGateOnDisconnect]).
@visibleForTesting
Future<void> connectIfAllowed({
  required bool alreadyConnected,
  required bool hasMembership,
  required Future<void> Function() connect,
}) async {
  if (alreadyConnected) return;
  if (!hasMembership) return;
  await connect();
}

/// Builds the `getAccessToken` closure [powerSyncProvider] hands to
/// [BeekeepingitConnector] — a token read scoped to the *session* that built
/// it (#675, FR-OF-1, NFR-MNT-1).
///
/// [BeekeepingitConnector] outlives the provider that constructed it: PowerSync
/// can still call `fetchCredentials` during the fire-and-forget teardown
/// ([TeardownGuard]), i.e. after the provider's `ref` is disposed. An
/// unguarded `ref.read(...)` there throws — every `Ref` read/watch/listen
/// funnels through Riverpod's own `_throwIfInvalidUsage()` — from inside the
/// sync engine's internals, where nothing of ours is on the stack to handle it.
/// [sessionAlive] (production: `Ref.mounted`, a plain field read that stays
/// safe after disposal) is what turns that into a defined answer.
///
/// Three deliberate shapes, each of which a well-meaning refactor would undo:
///
/// - **Not `async`.** The liveness check and the read must land in the *same*
///   synchronous turn, so no disposal can slip in between deciding "alive" and
///   performing the `ref.read`. An `async` body that grew an `await` above the
///   check would reintroduce exactly the window this exists to close.
/// - **`null`, not an exception, once the session is gone.**
///   [BeekeepingitConnector.fetchCredentials] already contracts `null` as "no
///   credentials → stay disconnected" — the very answer a logged-out session
///   gives — which is far better than letting an exception escape into
///   PowerSync's internals. It does park PowerSync in its `CredentialsException`
///   retry loop (powersync_core's `streaming_sync.dart`) for the few
///   milliseconds until the teardown's `db.disconnect()` lands, which is the
///   same benign state a membership-less session already sits in.
/// - **Nothing is captured.** Not the token *value* — tokens expire, and
///   `AuthController.accessToken()` is what refreshes one on demand, so a
///   captured string would go stale mid-session. And not the `AuthController`
///   *notifier instance* either: pinning one instance would keep calling
///   `accessToken()` on a disposed notifier, whose `state` setter throws when a
///   refresh tries to persist the new session — a worse failure than today's,
///   and a genuinely different case from #622's `hasMembership`, where a plain
///   `bool` frozen at its last value is the right answer for a session being
///   torn down.
///
/// `@visibleForTesting` and free of PowerSync/Riverpod types — production only
/// calls it from [powerSyncProvider] (same extraction rationale as
/// [connectIfAllowed]).
@visibleForTesting
Future<String?> Function() sessionScopedAccessToken({
  required bool Function() sessionAlive,
  required Future<String?> Function() readAccessToken,
}) {
  return () => sessionAlive() ? readAccessToken() : Future<String?>.value(null);
}

/// Builds the callback [powerSyncProvider] hands to
/// `ref.listen(hasOrganizationProvider, ...)` — the membership edge (#622) as
/// one testable decision instead of a closure inlined in the provider body.
///
/// On every membership change it does two things, in this order:
///
/// 1. [rememberMembership] — updates the provider's local, which the
///    connector's synchronous `hasMembership` closure and
///    [connectIfAllowed] both read. First, so those two never observe a
///    staler answer than [gate] does;
/// 2. [applySyncPreconditions] — re-applies both preconditions, which is what
///    starts the probe loop on the `false → true` edge (`POST
///    /v1/organizations` returning 201: sync begins there and then, with no
///    reload) and stops it on `true → false` (the #125 membership loss).
///
/// [autoSyncEnabled] is a closure, not a bool: the listener is wired once per
/// session and must read the user's *current* setting on each change, not the
/// one that happened to be in effect when the session opened.
///
/// `@visibleForTesting` — production only calls this from [powerSyncProvider].
@visibleForTesting
void Function(bool) membershipChangeHandler({
  required void Function(bool) rememberMembership,
  required bool Function() autoSyncEnabled,
  required SyncGate gate,
}) {
  return (hasMembership) {
    rememberMembership(hasMembership);
    applySyncPreconditions(
      autoSyncEnabled: autoSyncEnabled(),
      hasMembership: hasMembership,
      gate: gate,
    );
  };
}

/// Re-arms [gate]'s rearm callback the moment [connectedStream] transitions
/// from `true` to `false` — the whole reason `db.statusStream` is subscribed
/// to in [powerSyncProvider] (sync.md §7.1: the gate governs *every*
/// reconnect, not just the first). Split out of the provider body — which
/// only wires this to [PowerSyncDatabase.statusStream]/[SyncGate.rearm] via
/// [onConnectedChanged] — so the transition logic itself is unit-testable
/// with a fake `Stream<bool>` (mirrors `handleUploadResponse`'s extraction in
/// powersync_connector.dart). [onConnectedChanged] reports every observed
/// value so the caller can keep its own "are we connected right now"
/// bookkeeping (used by `onGatePassed`'s guard) off a single subscription,
/// rather than listening to the same stream twice.
///
/// `@visibleForTesting` — production only ever calls this from
/// [powerSyncProvider].
@visibleForTesting
StreamSubscription<bool> rearmGateOnDisconnect({
  required Stream<bool> connectedStream,
  required void Function() rearm,
  required void Function(bool connected) onConnectedChanged,
}) {
  var wasConnected = false;
  return connectedStream.listen((isConnected) {
    if (wasConnected && !isConnected) rearm();
    wasConnected = isConnected;
    onConnectedChanged(isConnected);
  });
}

/// Builds [powerSyncProvider]'s dispose callback (#675, FR-OF-1, NFR-MNT-1):
/// everything the session owns *and that a stream or listener can reach* is
/// detached in the synchronous half of `ref.onDispose`, so no such callback can
/// fire against a disposed `ref`.
///
/// **What actually changed here is [gate] and [probe].** They used to be
/// disposed inside the fire-and-forget async teardown, one microtask turn late,
/// leaving a window in which a probe that had just passed could call
/// `db.connect()` while [disconnect]/[close] were already in flight. Disposing
/// them synchronously narrows that window: [SyncGate.dispose] retires an
/// in-flight probe before it can reach `onGatePassed`. It does not *close* the
/// window — a `db.connect()` already awaiting inside `_onGatePassed` has no
/// cancellation, and `SyncGate.requestSync()` still calls it regardless of
/// `_disposed`.
///
/// [statusSub] did **not** move, despite an earlier version of this comment
/// claiming it as the fix. Its `cancel()` was already synchronous before this
/// change and still is: [TeardownGuard.registerTeardown] invokes its callback
/// immediately, and a Dart `async` body runs synchronously up to its first
/// `await` — so in `await statusSub.cancel()` the *call* is evaluated in the
/// same turn as the two `ref.listen` handles, and only the awaiting suspends.
/// (Same semantic the comment in `local_data_purge.dart` relies on.) It is
/// listed as a parameter here because this function owns the teardown order,
/// not because its timing changed.
///
/// The invariant is scoped deliberately. It covers what streams and listeners
/// can reach; it does **not** cover the connector's `getAccessToken`, which the
/// sync engine owns and can invoke after disposal — that one is handled by
/// [sessionScopedAccessToken] instead. A disposal before the body wires the
/// session never gets here; the body closes what it opened itself (#694).
///
/// Deliberately *not* fixed here (out of scope for #675): `await cancelled`
/// preserves today's behaviour that the async remainder wedges if the cancel
/// future never completes.
///
/// `@visibleForTesting` and free of PowerSync/Riverpod types — production only
/// calls it from [powerSyncProvider] (same extraction rationale as
/// [rearmGateOnDisconnect]).
@visibleForTesting
void Function() sessionTeardown({
  required StreamSubscription<bool> statusSub,
  required SyncGate gate,
  required ConnectivityProbe probe,
  required Future<void> Function() disconnect,
  required Future<void> Function() close,
  required void Function() disposeConnector,
  required TeardownGuard guard,
}) {
  return () {
    // The synchronous half. `cancel()` detaches the listener right here; the
    // Future it returns is only awaited below, so nothing about the ordering
    // of the async steps changes.
    final cancelled = statusSub.cancel();
    gate.dispose();
    probe.dispose();

    // The async remainder, fire-and-forget: Riverpod's `ref.onDispose` is a
    // `void Function()` and never awaits a returned Future, so it is stashed
    // for the *next* [powerSyncProvider] instance to await instead.
    guard.registerTeardown(() async {
      await cancelled;
      await disconnect();
      await close();
      disposeConnector();
    });
  };
}

/// The open database plus the connector and gate it was wired with (see
/// [powerSyncProvider]'s doc comment for why all three are needed).
class PowerSyncSession {
  const PowerSyncSession({
    required this.db,
    required this.connector,
    required this.gate,
  });

  final PowerSyncDatabase db;
  final BeekeepingitConnector connector;
  final SyncGate gate;
}

/// The [LocalStoreEngine] seam (NFR-ARC-2, #55) over the same database
/// [powerSyncProvider] opens — so callers that only need read/write/`clear()`
/// (e.g. `AuthController.logout()`'s local-data wipe, #125) depend on the
/// engine-agnostic interface instead of reaching for [PowerSyncSession.db]
/// and wrapping it themselves. Feature repositories build their own
/// [PowerSyncLocalStore] today (`apiaries_repository.dart`) for symmetry with
/// their existing wiring; this provider exists for `core/` callers that sit
/// above any one feature.
final localStoreProvider = FutureProvider<LocalStoreEngine>((ref) async {
  final session = await ref.watch(powerSyncProvider.future);
  return PowerSyncLocalStore(session.db);
});
