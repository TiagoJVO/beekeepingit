import 'local_prefs_stub.dart'
    if (dart.library.js_interop) 'local_prefs_web.dart';

/// A tiny key-value seam over durable browser storage (`localStorage` on
/// web), used to cache last-known-good snapshots for offline-first reads
/// (#390) — e.g. the onboarding gate's profile/organization checks
/// (`features/profile/profile_repository.dart`,
/// `features/organization/organization_repository.dart`). Kept separate from
/// `core/auth/auth_platform.dart`'s own `readLocal`/`writeLocal`: that seam is
/// scoped to the OIDC redirect flow's concerns (session tokens, PKCE
/// verifier/state, browser navigation) and its non-web stub deliberately
/// *throws* (auth is only available on web) — general-purpose caching should
/// instead degrade silently (no cache) on a non-web/VM target, which is what
/// widget/unit tests run on.
abstract interface class LocalPrefs {
  String? read(String key);
  void write(String key, String value);
  void remove(String key);
}

/// Constructs the platform implementation for the current target.
LocalPrefs createLocalPrefs() => makeLocalPrefs();

/// Cache key for the onboarding gate's last-known-good profile snapshot
/// (`ProfileRepository.fetch()`). Public (not private to
/// profile_repository.dart) because `AuthController.logout()`/
/// `_clearLocalSession()` also needs it, to purge the cache on logout so a
/// second user on the same shared device never sees a prior user's cached
/// onboarding state (#390).
const kProfileCacheKey = 'bk.profile';

/// Cache key for the onboarding gate's last-known-good organization snapshot
/// (`OrganizationRepository.fetchMine()`) — see [kProfileCacheKey].
const kOrganizationCacheKey = 'bk.organization';

/// The OIDC subject each snapshot above was fetched for (#1124): on a shared
/// device it is never served to anybody else, see [isCacheFor].
const kProfileCacheOwnerKey = 'bk.profile_owner';
const kOrganizationCacheOwnerKey = 'bk.organization_owner';

/// Settings key (FR-ST-1, #81) for the "auto-sync" preference —
/// `features/settings/sync_settings_repository.dart` reads/writes it, and
/// `core/sync/powersync_service.dart` honors it (EPIC-06's sync layer).
/// Public for the same reason as [kProfileCacheKey]: `AuthController.logout()`
/// purges it so a second user on a shared device doesn't inherit the prior
/// user's device-local sync preference.
const kAutoSyncEnabledKey = 'bk.settings.auto_sync_enabled';

/// Settings key (FR-ST-1, #81) for the notifications master switch —
/// `features/settings/notification_settings_repository.dart` reads/writes it.
/// Gates the notification engine's own per-event preferences below
/// ([kNotificationPreferencesKey]): `NotificationChecker.check` and
/// `shell/app_shell.dart`'s real-time sync-conflict toast listener both
/// consult this key in addition to the per-event map, so switching it off
/// stops delivery outright rather than only dimming the settings-screen
/// toggle list (D-24, #500). Purged on logout — see [kAutoSyncEnabledKey].
const kNotificationsEnabledKey = 'bk.settings.notifications_enabled';

/// Cache key for the notification engine's per-event preference map (#82's
/// preference-key contract, D-24, FR-ST-1) — see
/// `features/notifications/notification_preferences_repository.dart`. Purged
/// on logout (`auth_controller.dart`'s `_clearLocalSession`) for the same
/// reason as [kProfileCacheKey]: a second user on a shared device must never
/// inherit a prior user's notification toggles.
const kNotificationPreferencesKey = 'bk.notification_prefs';

/// Cache key for the notification engine's durable "already notified for
/// this condition" dedup state (#82's once-per-condition-change repeat
/// policy) — see `features/notifications/notification_dedup_store.dart`.
/// Purged on logout for the same reason as [kNotificationPreferencesKey].
const kNotificationDedupStateKey = 'bk.notification_state';

/// Marker key recording the **OIDC subject the on-device local store was
/// opened for** (#664, D-38) — read and written by
/// `core/sync/local_store_owner.dart`'s `ensureLocalStoreBelongsTo`, which
/// `powerSyncProvider` calls the moment the database is opened. A different
/// `sub` than the one recorded here means the store belongs to a previous user
/// of this shared device, and it is purged before anyone reads it
/// (FR-TEN-1, FR-TEN-2, NFR-SEC-1).
///
/// Durable (`localStorage`) rather than per-tab session storage, deliberately:
/// the store it guards is itself durable (SQLite over OPFS/IndexedDB), so a
/// marker that vanished on a browser restart would purge every returning
/// user's unsynced offline work — the exact loss D-38 exists to avoid
/// (FR-OF-1).
///
/// Purged on logout (`auth_controller.dart`'s `_clearLocalSession`) like every
/// other key here, so no user identifier outlives a session on a shared
/// device. That can never weaken the guarantee: a missing marker fails
/// **closed** (purge), so the next sign-in re-decides from scratch — including
/// in the case where logout's own best-effort store wipe failed.
const kLocalStoreSubjectKey = 'bk.local_store_subject';

/// The organization the on-device local store was filled for. Durable, so a
/// move to another organization is seen across restarts and the store is wiped
/// before it is read (`local_store_owner.dart`, #990, #1014, FR-TEN-1). Not in
/// [kPerUserPrefsKeys]: it names no person, and forgetting it would hide the
/// next move. Only the purge that empties the store removes it, or the loss of
/// the organization.
const kLocalStoreOrgKey = 'bk.local_store_org';

/// The name of the organization of [kLocalStoreOrgKey], for the notice after a
/// wipe: its cache is gone by then (#506).
const kLocalStoreOrgNameKey = 'bk.local_store_org_name';

/// What a wipe removed unsent and has not been said yet (#506).
const kRemovedChangesKey = 'bk.removed_changes';

/// Every key above that belongs to **one signed-in user** rather than to the
/// device, in one list so the two places that must forget a user cannot drift
/// apart: `AuthController._clearLocalSession()` (logout) and the shared-device
/// subject-change purge (#664, D-38).
///
/// The subject-change purge is why this list exists rather than each call site
/// keeping its own. Wiping only the PowerSync store there would leave user A's
/// [kProfileCacheKey] and [kOrganizationCacheKey] snapshots on the device — and
/// those are read as last-known-good whenever the first post-login
/// `GET /profile` or `GET /organizations/me` fails, or the device is simply
/// offline (`features/profile/profile_repository.dart`,
/// `features/organization/organization_repository.dart`, #390). User B would
/// then see A's name, email and organization, and `organizationProvider` would
/// resolve to **A's org id** — the value every repository read is scoped by.
/// That is the same cross-tenant disclosure #664 is about, one storage layer
/// over (FR-TEN-1, FR-TEN-2, NFR-SEC-1).
///
/// [kLocalStoreSubjectKey] is included deliberately: the purge re-stamps it
/// afterwards, and every other caller wants it gone.
const kPerUserPrefsKeys = <String>[
  kProfileCacheKey,
  kProfileCacheOwnerKey,
  kOrganizationCacheKey,
  kOrganizationCacheOwnerKey,
  kAutoSyncEnabledKey,
  kNotificationsEnabledKey,
  kNotificationPreferencesKey,
  kNotificationDedupStateKey,
  kLocalStoreSubjectKey,
  kLocalStoreOrgNameKey,
  kRemovedChangesKey,
];

/// Caches [value] under [key] as fetched for [subject].
void writeCache(
  LocalPrefs prefs,
  String key,
  String ownerKey,
  String value,
  String? subject,
) {
  prefs.remove(ownerKey);
  prefs.write(key, value);
  if (subject != null) prefs.write(ownerKey, subject);
}

/// Whether the snapshot owned as [ownerKey] may be served to [subject]: not
/// when it is known to be another person's. One cached before owners were
/// recorded is taken to be of whoever the local store is.
bool isCacheFor(LocalPrefs prefs, String ownerKey, String? subject) {
  final owner = prefs.read(ownerKey) ?? prefs.read(kLocalStoreSubjectKey);
  return subject == null || owner == null || owner == subject;
}

/// Removes every [kPerUserPrefsKeys] entry, best-effort per key: one key whose
/// removal is refused by the storage backend (blocked site data, a partitioned
/// third-party context) must not stop the rest from being cleared, because a
/// partial forget is strictly better than none.
///
/// The snapshots already fetched for [keepCachesOf], the person signing in,
/// stay (#1124): their next offline start needs them.
void clearPerUserPrefs(LocalPrefs prefs, {String? keepCachesOf}) {
  const owned = {
    kProfileCacheKey: kProfileCacheOwnerKey,
    kProfileCacheOwnerKey: kProfileCacheOwnerKey,
    kOrganizationCacheKey: kOrganizationCacheOwnerKey,
    kOrganizationCacheOwnerKey: kOrganizationCacheOwnerKey,
  };
  // Read before anything is removed, the owners among it.
  final kept = <String>{};
  if (keepCachesOf != null) {
    for (final MapEntry(:key, value: ownerKey) in owned.entries) {
      try {
        if (prefs.read(ownerKey) == keepCachesOf) kept.add(key);
      } on Object catch (e) {
        if (e is Error) rethrow; // unreadable: not known to be theirs
      }
    }
  }
  for (final key in kPerUserPrefsKeys) {
    if (kept.contains(key)) continue;
    try {
      prefs.remove(key);
    } on Object catch (e) {
      // `Error` still escapes: a NoSuchMethodError/TypeError here is a bug in a
      // LocalPrefs implementation, not a storage condition
      // (dart-conventions.md — never swallow an Error).
      if (e is Error) rethrow;
    }
  }
}
