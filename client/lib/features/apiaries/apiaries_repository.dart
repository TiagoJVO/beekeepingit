import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:uuid/uuid.dart';

import '../../core/geo/haversine.dart';
import '../../core/l10n/diacritics.dart';
import '../../core/sync/kept_record.dart';
import '../../core/sync/local_store.dart';
import '../../core/sync/lww_delete.dart';
import '../../core/sync/powersync_local_store.dart';
import '../../core/sync/powersync_schema.dart';
import '../../core/sync/powersync_service.dart';
import '../../core/sync/retry_load.dart';
import '../../core/sync/sync_op_draft.dart';
import '../organization/organization_repository.dart';
import 'counter_types.dart';

/// A local apiary row (name + hive count + optional free-text notes,
/// FR-AP-8/#196 + optional location + optional place label, #252).
/// Location is nullable (#33/#34/#37, FR-AP-2/FR-AP-3/FR-AP-5):
/// older/incomplete records or apiaries created without a map pin have no
/// coordinates, and callers (offline proximity ordering, the map screen, the
/// offline distance calculation) must skip/handle that case rather than
/// assume every apiary is located. `locationLon`/`locationLat` are null
/// exactly when the apiary has no location set server-side
/// (powersync_schema.dart's doc comment). `placeLabel` (#252) is an
/// independent optional free-text place name (e.g. "Montargil") — unrelated
/// to the coordinates and to the apiary's own [name]; used by the detail
/// screen and by #254's search.
///
/// [hiveCount] (#256) is no longer a column on the local apiaries table — it
/// is resolved from the apiary's `hive` counter row (apiary_counters, the
/// typed 1-N counters table) at read time, defaulting to 0 when no row
/// exists. The model keeps the plain field so every consumer (list row,
/// detail badge, map marker) is untouched by the decoupling.
class Apiary {
  const Apiary({
    required this.id,
    required this.name,
    required this.hiveCount,
    this.locationLon,
    this.locationLat,
    this.placeLabel,
    this.registrationNumber,
    this.notes,
  });

  final String id;
  final String name;
  final int hiveCount;
  final double? locationLon;
  final double? locationLat;
  final String? placeLabel;

  /// The per-apiary OVERRIDE of the organization's beekeeper
  /// registration-number default (FR-AP-9, #296). Null means "no override",
  /// i.e. this apiary belongs to the beekeeper whose number the organization
  /// carries -- the normal case. Resolve the number actually displayed with
  /// [effectiveRegistrationNumber], never by reading this field alone.
  final String? registrationNumber;
  final String? notes;

  bool get hasLocation => locationLon != null && locationLat != null;
}

/// One typed counter row of an apiary (#256, FR-AP-7): the client-side
/// mirror of `apiaries.apiary_counters`. [counterType] is one of
/// [knownCounterTypes] for rows this client writes; rows replicated from a
/// newer server may carry types this version doesn't know yet — consumers
/// (the detail screen's generic counters rendering) skip those rather than
/// fail (counter_types.dart's [counterValueLabel]).
class ApiaryCounter {
  const ApiaryCounter({
    required this.apiaryId,
    required this.counterType,
    required this.value,
  });

  final String apiaryId;
  final String counterType;
  final int value;
}

/// Reads and writes apiaries against the local store (NFR-ARC-2, #55: behind
/// [LocalStoreEngine], never a concrete engine type like `PowerSyncDatabase`
/// directly, so the sync engine can be swapped without rewriting this file).
/// Every write is local-first and queued for the write-back seam
/// (walking-skeleton.md §4.4); the client never calls the apiaries REST
/// write API directly. The server derives `organization_id` from the token,
/// so writes here omit it.
///
/// hive count (#256): reads resolve it via a correlated subquery over the
/// local apiary_counters table (0 when no `hive` row exists — the #256
/// "always displays, 0 default" rule at the data layer); writes go to the
/// counter row (insert-or-update by (apiary_id, counter_type), the client
/// half of the server's upsert semantics), never to an apiaries column.
/// A subquery rather than a LEFT JOIN keeps the result one-row-per-apiary
/// even during the brief optimistic window where a locally-created counter
/// row and its server-authoritative replacement (different row id, same
/// (apiary_id, counter_type)) can coexist before PowerSync reconciles —
/// `ORDER BY updated_at DESC LIMIT 1` deterministically prefers the newest.
class ApiariesRepository {
  ApiariesRepository(this._store);

  final LocalStoreEngine _store;
  static const _uuid = Uuid();

  static const _hiveCountSubquery =
      '(SELECT hc.value FROM $apiaryCountersTable hc '
      'WHERE hc.apiary_id = a.id AND hc.counter_type = \'$counterTypeHive\' '
      'ORDER BY hc.updated_at DESC LIMIT 1)';

  /// Every apiary in the caller's org, newest-created-first.
  ///
  /// Tenancy (FR-TEN-2) is primarily enforced by the org-scoped PowerSync
  /// Sync Rule; the `organization_id = ? OR organization_id IS NULL` clause
  /// is a second, defense-in-depth layer — the same convention
  /// [TodosRepository.watchAll]/[ActivitiesRepository.watchAll]/
  /// [JourneysRepository.watchAll] already carry, and the one this
  /// repository was the last local read path in the client to be missing
  /// (closed by #658, when Home became the landing screen and started
  /// rendering apiary NAMES the moment a session opens).
  ///
  /// It must tolerate a just-created, not-yet-round-tripped local row (whose
  /// `organization_id` is NULL until sync — [create] never sets it, the
  /// server derives it from the token) while still excluding any row that
  /// DOES carry a foreign `organization_id`. That case is not hypothetical
  /// and needs no Sync-Rule failure to reach: nothing purges the local store
  /// at LOGIN (the only [LocalStoreEngine.clear] call sites are logout and
  /// membership loss), so on a shared device a previous user's replicated
  /// rows are still on disk when the next user — possibly of another org —
  /// signs in, and offline PowerSync never reconciles the buckets.
  ///
  /// [organizationId] is the caller's own org id (organization_repository.
  /// dart's `organizationProvider`). A null value (no organization loaded
  /// yet — the onboarding gate should make this unreachable in practice)
  /// yields an empty stream rather than an unscoped query.
  Stream<List<Apiary>> watchAll({required String? organizationId}) {
    if (organizationId == null) return Stream.value(const []);
    return _store
        .watch(
          'SELECT a.id, a.name, a.notes, a.place_label, a.registration_number, a.location_lon, a.location_lat, '
          'COALESCE($_hiveCountSubquery, 0) AS hive_count '
          'FROM $apiariesTable a '
          'WHERE a.organization_id = ? OR a.organization_id IS NULL '
          'ORDER BY a.created_at DESC, a.name',
          [organizationId],
        )
        .map((rows) => rows.map(_fromRow).toList());
  }

  /// One apiary by id, or null when it doesn't exist **or belongs to another
  /// organization** — org-scoped exactly like [watchAll], and for the same
  /// reason (#658): the detail screen this feeds is deep-linkable and is
  /// linked into straight from Home, so an unscoped by-id read would hand
  /// back a foreign row that the list itself refuses to show.
  Future<Apiary?> getById(String id, {required String? organizationId}) async {
    if (organizationId == null) return null;
    final row = await _store.getOptional(
      'SELECT a.id, a.name, a.notes, a.place_label, a.registration_number, a.location_lon, a.location_lat, '
      'COALESCE($_hiveCountSubquery, 0) AS hive_count '
      'FROM $apiariesTable a WHERE a.id = ? '
      'AND (a.organization_id = ? OR a.organization_id IS NULL)',
      [id, organizationId],
    );
    if (row != null) return _fromRow(row);
    // A refused create that has left the device (#1014).
    final held = (await heldCreates(
      _store.getAll,
      apiaryEntityType,
      organizationId: organizationId,
    ))[id];
    return held == null ? null : _fromRow({'name': '', ...keptRow(id, held)});
  }

  /// [update]'s own pre-read: the current values it merges its partial edit
  /// into. Deliberately NOT org-scoped, unlike the public [getById].
  ///
  /// This is a write path, not a read path, and scoping only its pre-read
  /// would be theater: the `UPDATE`/`DELETE` it precedes are themselves
  /// by-id, and a cross-org write is authoritatively refused server-side
  /// (the owning service derives `organization_id` from the token and never
  /// from the payload). It would also have a real cost — an edit issued
  /// before `organizationProvider` resolved would silently become a no-op
  /// rather than saving. The foreign row is already unreachable through the
  /// UI: every screen that can reach an edit gets there through [watchAll]
  /// or [getById]/[watchById], all three of which exclude it.
  Future<Apiary?> _currentForWrite(String id) async {
    final row = await _store.getOptional(
      'SELECT a.id, a.name, a.notes, a.place_label, a.registration_number, a.location_lon, a.location_lat, '
      'COALESCE($_hiveCountSubquery, 0) AS hive_count '
      'FROM $apiariesTable a WHERE a.id = ?',
      [id],
    );
    return row == null ? null : _fromRow(row);
  }

  /// Live single-row watch for one apiary by id (HIGH finding: the detail
  /// screen no longer needs to watch/rescan the whole org apiary list, via
  /// [watchAll]/`apiariesStreamProvider`, just to `firstWhere` one row by
  /// id — a write to any OTHER apiary/counter in the org used to re-trigger
  /// that screen's full rebuild). Mirrors [watchCountersFor]'s existing
  /// per-id/family pattern. Emits null when the id doesn't (or no longer)
  /// exist — deleted, or a stale deep link — which the caller
  /// (apiary_detail_screen.dart) already handles by bouncing back to the
  /// list.
  ///
  /// Org-scoped like [watchAll]/[getById] (#658) — see [getById]'s doc for
  /// why the by-id reads need the predicate too.
  Stream<Apiary?> watchById(String id, {required String? organizationId}) {
    if (organizationId == null) return Stream.value(null);
    return _store
        .watch(
          'SELECT a.id, a.name, a.notes, a.place_label, a.registration_number, a.location_lon, a.location_lat, '
          'COALESCE($_hiveCountSubquery, 0) AS hive_count '
          'FROM $apiariesTable a WHERE a.id = ? '
          'AND (a.organization_id = ? OR a.organization_id IS NULL)',
          [id, organizationId],
        )
        .map((rows) => rows.isEmpty ? null : _fromRow(rows.first));
  }

  /// The apiary's counter rows (#256), newest-per-type (deduplicated the
  /// same way [_hiveCountSubquery] resolves the hive value, for the same
  /// optimistic-window reason), ordered with [knownCounterTypes] first (in
  /// that list's order) and any unknown newer-server types after. The detail
  /// screen renders these generically — hive always (0 default via
  /// [Apiary.hiveCount]), other known types only when a row exists here.
  Stream<List<ApiaryCounter>> watchCountersFor(String apiaryId) {
    return _store
        .watch(
          'SELECT apiary_id, counter_type, value, updated_at '
          'FROM $apiaryCountersTable WHERE apiary_id = ? '
          'ORDER BY updated_at DESC',
          [apiaryId],
        )
        .map(_countersFromRows);
  }

  /// The wire op a [create] (when [id] is null) or an [update] would queue for
  /// these values — the input to the **save-time** validation-parity check
  /// (#597, FR-OF-2, D-12, sync.md §9).
  ///
  /// Lives here, next to the SQL, on purpose: the column names below are the
  /// same ones [create]'s INSERT and [update]'s UPDATE write, so a column
  /// renamed in one has to be renamed in the other, in the same file, in the
  /// same edit. A form supplies values, never a column-to-value mapping of its
  /// own; the one place it does name columns is its allow-list of the columns
  /// it binds, which a test pins to the keys this builds.
  ///
  /// `hive_count` is absent because this write path never touches a counter
  /// row (#346, D-20 — counters go through [setCounter]).
  static SyncOpDraft draftForSave({
    String? id,
    required String name,
    String? notes,
    String? placeLabel,
    String? registrationNumber,
    double? locationLon,
    double? locationLat,
  }) => SyncOpDraft(
    // An edit rewrites the whole row, so it queues a `patch` carrying every
    // column below; a create queues a `put`. The distinction matters — the
    // server's `required` rules apply to `put` only (#378), so validating an
    // edit as a `put` would reject partial updates the server accepts.
    op: id == null ? 'put' : 'patch',
    entityType: apiaryEntityType,
    id: id ?? draftPlaceholderId,
    data: {
      'name': name,
      'notes': notes,
      'place_label': placeLabel,
      'registration_number': registrationNumber,
      'location_lon': locationLon,
      'location_lat': locationLat,
    },
    updatedAt: draftUpdatedAt(),
  );

  /// The op [setCounter] would queue, for the save-time check (#644).
  static SyncOpDraft draftForCounter({
    required String apiaryId,
    required String counterType,
    required num value,
  }) => SyncOpDraft(
    op: 'put',
    entityType: apiaryCounterEntityType,
    id: draftPlaceholderId,
    data: {'apiary_id': apiaryId, 'counter_type': counterType, 'value': value},
    updatedAt: draftUpdatedAt(),
  );

  /// Creates an apiary. [locationLon]/[locationLat] (#252) are both-or-
  /// neither — a location-less create passes both null (the pre-#252
  /// default), matching the server's REST/sync-apply "both valid or both
  /// NULL" convention (api/geo.go's geoPointInput, api/sync.go's
  /// apiaryData doc comment) so the queued op never carries a lone lon or
  /// lat. [placeLabel] (#252) is independent free-text, alongside [notes].
  ///
  /// [hiveCount] is now optional (#346, D-20): the create form no longer
  /// sets any counter ("no counter set at creation") — counters are managed
  /// on the detail screen. When omitted (null), NO counter row is written,
  /// and the hive count reads back as 0 through the COALESCE default (the
  /// "hive always displays, 0 when no row exists" rule). A non-null value
  /// still writes a hive counter row, so callers that DO want to seed one
  /// (and the repository's own tests) are unchanged.
  Future<String> create({
    required String name,
    int? hiveCount,
    String? notes,
    String? placeLabel,
    String? registrationNumber,
    double? locationLon,
    double? locationLat,
  }) async {
    final id = _uuid.v4();
    final now = _nowIso();
    // Apiary row first, its (optional) hive counter second: PowerSync
    // uploads queued ops in local write order, and the server's counter
    // apply references the apiary row (FK) — this ordering guarantees the
    // parent exists by the time the counter op applies.
    await _store.execute(
      'INSERT INTO $apiariesTable '
      '(id, name, notes, place_label, registration_number, '
      'location_lon, location_lat, created_at, updated_at) '
      'VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)',
      [
        id,
        name,
        notes,
        placeLabel,
        registrationNumber,
        locationLon,
        locationLat,
        now,
        now,
      ],
    );
    if (hiveCount != null) {
      await _insertCounter(id, counterTypeHive, hiveCount, now);
    }
    return id;
  }

  /// Sets one typed counter's value (#346, D-20) — the generic write path
  /// the detail screen uses to edit or add ANY counter type (hive included),
  /// keyed by (apiary_id, counter_type) via the same upsert semantics as the
  /// hive-only [update] path. The write goes to the local apiary_counters
  /// table, which PowerSync uploads as an `apiary_counter` op
  /// (powersync_connector.dart's `_toOp`) and the owning service audits under
  /// `entity_type = 'apiary_counter'` (FR-HIS). Callers are responsible for
  /// only ever setting a [counterType] from [knownCounterTypes].
  Future<void> setCounter(String apiaryId, String counterType, int value) =>
      _upsertCounter(apiaryId, counterType, value);

  /// Updates the given fields of an existing apiary. `notes`/`placeLabel`
  /// use a present-vs-absent sentinel via [notesProvided]/[placeLabelProvided]
  /// (rather than treating null as "leave unchanged") so a caller can
  /// explicitly clear either back to empty — mirroring the server's PATCH
  /// semantics (write.go's `notesSet`/`fields["notes"]` presence check,
  /// mirrored for `place_label`).
  ///
  /// Location (#252) uses its own [locationProvided] sentinel rather than a
  /// plain nullable pair: `null` lon/lat is itself a meaningful value
  /// ("clear the location", the form's own clear affordance), so "the
  /// caller didn't touch location at all" needs a THIRD state a bare
  /// nullable pair can't express — the same reason [notesProvided] exists
  /// for `notes` rather than treating its own null as ambiguous.
  ///
  /// Writes are change-scoped (#256): the apiaries row is written only when
  /// name/notes/place_label/location actually change, and the hive counter
  /// row only when [hiveCount] is provided and differs — so a hive-only edit
  /// queues one counter op (and never bumps the apiary row's LWW stamp), and
  /// a name-only edit never touches the counter (whose own LWW stamp would
  /// otherwise supersede another device's pending offline hive edit). This
  /// is the client half of what decoupling the counter buys: name and hive
  /// edits from different devices no longer collide on one record
  /// (sync.md §4.4's lossy case, resolved for hive by #256).
  Future<void> update(
    String id, {
    String? name,
    int? hiveCount,
    String? notes,
    bool notesProvided = false,
    String? placeLabel,
    bool placeLabelProvided = false,
    String? registrationNumber,
    bool registrationNumberProvided = false,
    double? locationLon,
    double? locationLat,
    bool locationProvided = false,
  }) async {
    final current = await _currentForWrite(id);
    if (current == null) {
      final saved = await saveHeldCreate(
        _store,
        entityType: apiaryEntityType,
        id: id,
        values: {
          'name': ?name,
          if (notesProvided) 'notes': notes,
          if (placeLabelProvided) 'place_label': placeLabel,
          if (registrationNumberProvided)
            'registration_number': registrationNumber,
          if (locationProvided) 'location_lon': locationLon,
          if (locationProvided) 'location_lat': locationLat,
        },
      );
      if (saved && hiveCount != null) {
        await _upsertCounter(id, counterTypeHive, hiveCount);
      }
      return;
    }

    final newName = name ?? current.name;
    final newNotes = notesProvided ? notes : current.notes;
    final newPlaceLabel = placeLabelProvided ? placeLabel : current.placeLabel;
    final newRegistrationNumber = registrationNumberProvided
        ? registrationNumber
        : current.registrationNumber;
    final newLon = locationProvided ? locationLon : current.locationLon;
    final newLat = locationProvided ? locationLat : current.locationLat;
    if (newName != current.name ||
        newNotes != current.notes ||
        newPlaceLabel != current.placeLabel ||
        newRegistrationNumber != current.registrationNumber ||
        newLon != current.locationLon ||
        newLat != current.locationLat) {
      await _store.execute(
        'UPDATE $apiariesTable SET name = ?, notes = ?, place_label = ?, '
        'registration_number = ?, '
        'location_lon = ?, location_lat = ?, updated_at = ? WHERE id = ?',
        [
          newName,
          newNotes,
          newPlaceLabel,
          newRegistrationNumber,
          newLon,
          newLat,
          _nowIso(),
          id,
        ],
      );
    }

    if (hiveCount != null && hiveCount != current.hiveCount) {
      await _upsertCounter(id, counterTypeHive, hiveCount);
    }
  }

  /// Deletes the apiary row only. Its local counter rows are deliberately
  /// left in place: counters have no delete op (the owning service rejects
  /// one — a counter has no lifecycle apart from its apiary), so deleting
  /// them locally would queue ops the server refuses, wedging the batch.
  /// They become invisible immediately (every read resolves counters
  /// through the apiary row, which is gone) and inert — mirroring the
  /// server's own soft-delete treatment, where a tombstoned apiary's
  /// counter rows survive unreferenced.
  ///
  /// Goes through [deleteWithLwwStamp] (#276) rather than a plain
  /// `DELETE FROM`, so the delete's LWW comparator is the moment the user
  /// deleted — captured here and persisted with the queued op — instead of
  /// whenever the op happens to upload.
  Future<void> delete(String id) =>
      deleteWithLwwStamp(_store, apiariesTable, id);

  /// Insert-or-update of one counter row by (apiary_id, counter_type) — the
  /// client half of #256's "enforce the uniqueness by upsert semantics".
  /// PowerSync's local schema has no unique constraints, so the uniqueness
  /// is maintained by this look-up-then-write shape (single-writer local UI,
  /// no concurrency to race) and authoritatively by the server's ON CONFLICT
  /// upsert keyed the same way.
  Future<void> _upsertCounter(
    String apiaryId,
    String counterType,
    int value,
  ) async {
    final existing = await _store.getOptional(
      'SELECT id, value FROM $apiaryCountersTable WHERE apiary_id = ? AND '
      'counter_type = ? ORDER BY updated_at DESC LIMIT 1',
      [apiaryId, counterType],
    );
    if (existing == null) {
      await _insertCounter(apiaryId, counterType, value, _nowIso());
      return;
    }
    // #378: skip the write entirely when the value hasn't actually changed
    // (e.g. saving a counter edit back to its original value) — otherwise
    // this still bumps updated_at, queuing a sync op whose diffed payload
    // carries no `value` at all (PowerSync uploads only changed columns),
    // which the server used to reject outright ("value is required").
    if ((existing['value'] as int?) == value) return;
    await _store.execute(
      'UPDATE $apiaryCountersTable SET value = ?, updated_at = ? WHERE id = ?',
      [value, _nowIso(), existing['id']],
    );
  }

  Future<void> _insertCounter(
    String apiaryId,
    String counterType,
    int value,
    String nowIso,
  ) {
    return _store.execute(
      'INSERT INTO $apiaryCountersTable '
      '(id, apiary_id, counter_type, value, created_at, updated_at) '
      'VALUES (?, ?, ?, ?, ?, ?)',
      [_uuid.v4(), apiaryId, counterType, value, nowIso, nowIso],
    );
  }

  Apiary _fromRow(Map<String, Object?> r) => Apiary(
    id: r['id'] as String,
    name: r['name'] as String,
    hiveCount: (r['hive_count'] as int?) ?? 0,
    locationLon: (r['location_lon'] as num?)?.toDouble(),
    locationLat: (r['location_lat'] as num?)?.toDouble(),
    placeLabel: r['place_label'] as String?,
    registrationNumber: r['registration_number'] as String?,
    notes: r['notes'] as String?,
  );

  /// Maps counter rows (already newest-first by updated_at) to one
  /// [ApiaryCounter] per counter_type (first — i.e. newest — occurrence
  /// wins), ordered [knownCounterTypes]-first so the detail screen renders
  /// known types in their canonical order.
  List<ApiaryCounter> _countersFromRows(List<Map<String, Object?>> rows) {
    final byType = <String, ApiaryCounter>{};
    for (final r in rows) {
      final type = r['counter_type'] as String;
      byType.putIfAbsent(
        type,
        () => ApiaryCounter(
          apiaryId: r['apiary_id'] as String,
          counterType: type,
          value: (r['value'] as int?) ?? 0,
        ),
      );
    }
    return [
      for (final type in knownCounterTypes)
        if (byType.containsKey(type)) byType.remove(type)!,
      ...byType.values,
    ];
  }

  String _nowIso() => DateTime.now().toUtc().toIso8601String();
}

final apiariesRepositoryProvider = FutureProvider<ApiariesRepository>((
  ref,
) async {
  final session = await ref.watch(powerSyncProvider.future);
  return ApiariesRepository(PowerSyncLocalStore(session.db));
}, retry: noRetry);

/// Live list of the org's apiaries, straight from local SQLite
/// (offline-first) — depends on [organizationProvider] so the query is
/// org-scoped in Dart as well as by the Sync Rule (#658, FR-TEN-2) and
/// naturally re-scopes if the org context changes. Mirrors
/// [todosStreamProvider]'s identical shape (todos_repository.dart).
final apiariesStreamProvider = StreamProvider<List<Apiary>>((ref) async* {
  final repo = await ref.watch(apiariesRepositoryProvider.future);
  final org = await ref.watch(organizationProvider.future);
  yield* repo.watchAll(organizationId: org?.id);
}, retry: localReadRetry);

/// Live counter rows for one apiary (#256) — what the detail screen's
/// generic counters section watches. Family-keyed by apiary id; overridable
/// in widget tests the same way [apiariesStreamProvider] already is.
final apiaryCountersProvider = StreamProvider.autoDispose
    .family<List<ApiaryCounter>, String>((ref, apiaryId) async* {
      final repo = await ref.watch(apiariesRepositoryProvider.future);
      yield* repo.watchCountersFor(apiaryId);
    }, retry: localReadRetry);

/// Live single apiary by id (HIGH finding) — what the detail screen watches
/// instead of the whole-org [apiariesStreamProvider]. Family-keyed +
/// autoDispose, mirroring [apiaryCountersProvider]'s existing pattern, so a
/// write to an unrelated apiary/counter no longer re-triggers this screen.
final apiaryByIdProvider = StreamProvider.autoDispose.family<Apiary?, String>((
  ref,
  apiaryId,
) async* {
  final repo = await ref.watch(apiariesRepositoryProvider.future);
  final org = await ref.watch(organizationProvider.future);
  yield* repo.watchById(apiaryId, organizationId: org?.id);
}, retry: localReadRetry);

/// Client-side search over the locally-synced apiary set (FR-AP-6, D-17:
/// client-side, apiaries-only, matches on name and location). Originally
/// name-only: there was no free-text location/address field on an apiary
/// (just the GeoPoint, #33's own scope), so "search by location" had
/// nothing textual to search against. #252/#254 add [Apiary.placeLabel] —
/// the place NAME a beekeeper can now attach independent of the map pin —
/// so this now also matches that field, closing D-17's original gap.
/// Case-insensitive AND diacritic-insensitive (#254 AC: PT "São" matches
/// "sao" — [normalizeForSearch] folds both the query and the candidate text
/// the same way before comparing), substring match (not prefix-only) so
/// "orte" matches "Encosta Norte". An empty/whitespace-only query returns
/// [apiaries] unfiltered.
List<Apiary> filterApiariesByQuery(List<Apiary> apiaries, String query) {
  final needle = normalizeForSearch(query.trim());
  if (needle.isEmpty) return apiaries;
  return apiaries
      .where(
        (a) =>
            normalizeForSearch(a.name).contains(needle) ||
            (a.placeLabel != null &&
                normalizeForSearch(a.placeLabel!).contains(needle)),
      )
      .toList();
}

/// Offline proximity ordering (FR-AP-2, #33 AC: "the list works offline
/// using the locally synced apiary set and an offline distance
/// computation"): sorts [apiaries] ascending by haversine distance
/// (core/geo/haversine.dart, consistent with D-15/#37's approach) from
/// (originLat, originLon). Apiaries without a location sort after every
/// apiary that has one (mirrors the server's `near` ordering, NULLS LAST —
/// api/apiaries.go's ListApiariesByProximity), staying in their relative
/// (name) order among themselves.
///
/// Boundary rule (#756, #445): computation APIs like this one and
/// [haversineDistanceMeters] take latitude first. Coordinate-carrying types
/// stay longitude-first (`Apiary.locationLon`/`locationLat`,
/// `DeviceLocationAvailable`, the `location_lon`/`location_lat` columns)
/// because `GeoPoint` in `contracts/openapi/_shared/components.openapi.yaml`
/// is GeoJSON `[longitude, latitude]`. Don't "fix" the other side to match.
List<Apiary> sortApiariesByDistance(
  List<Apiary> apiaries, {
  required double originLat,
  required double originLon,
}) {
  final withLocation = apiaries.where((a) => a.hasLocation).toList()
    ..sort(
      (a, b) =>
          haversineDistanceMeters(
            lat1: originLat,
            lon1: originLon,
            lat2: a.locationLat!,
            lon2: a.locationLon!,
          ).compareTo(
            haversineDistanceMeters(
              lat1: originLat,
              lon1: originLon,
              lat2: b.locationLat!,
              lon2: b.locationLon!,
            ),
          ),
    );
  final withoutLocation = apiaries.where((a) => !a.hasLocation).toList()
    ..sort((a, b) => a.name.compareTo(b.name));
  return [...withLocation, ...withoutLocation];
}

/// The deterministic fallback ordering (#33 AC: "when location is
/// unavailable or denied, the list falls back to a deterministic order
/// (e.g. by name)") — alphabetical by name, used when the device location
/// isn't available rather than leaving the (arbitrary, sync-order-dependent)
/// [ApiariesRepository.watchAll] ordering in place.
List<Apiary> sortApiariesByName(List<Apiary> apiaries) {
  return [...apiaries]..sort((a, b) => a.name.compareTo(b.name));
}
