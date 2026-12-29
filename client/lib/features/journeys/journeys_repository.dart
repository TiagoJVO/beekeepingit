import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:uuid/uuid.dart';

import '../../core/sync/kept_record.dart';
import '../../core/sync/local_store.dart';
import '../../core/sync/lww_delete.dart';
import '../../core/sync/powersync_local_store.dart';
import '../../core/sync/powersync_schema.dart';
import '../../core/sync/powersync_service.dart';
import '../../core/sync/retry_load.dart';
import '../../core/sync/sync_op_draft.dart';
import '../activities/activity_types.dart';
import '../apiaries/counter_types.dart';
import '../organization/organization_repository.dart';
import 'journey_stats.dart';
import 'journey_status.dart';

/// A local journey row (#45, EPIC-04 M4, FR-JO-4, FR-TEN-2, D-21): the
/// client mirror of one `journeys.journeys` row plus its LIVE
/// `journeys.journey_plan_items` set (the apiaries-to-visit plan), replicated
/// down by the org-scoped PowerSync Sync Rule.
///
/// [organizationId] is nullable — NOT because the server column is optional
/// (it isn't, FR-TEN-2), but because [JourneysRepository.create] deliberately
/// never writes it locally (mirrors [Activity]'s own doc comment): a
/// freshly-created, not-yet-uploaded row has it NULL until the write
/// round-trips through sync and the server-derived value replicates back
/// down.
///
/// [apiaryIds] is only populated by [JourneysRepository.getById] (the edit
/// form's pre-fill read) — [JourneysRepository.watchAll]/[watchById] (the
/// list screen and the #48 detail screen, respectively) both deliberately
/// leave it empty: the list never needs it (as before, #45/#47's own scope),
/// and the detail screen instead reads [watchPlanApiariesByJourney]'s
/// already-live map — which it needs anyway for FR-JO-3's visited-vs-planned
/// split — rather than [watchById] duplicating that same data in a second
/// live query.
class Journey {
  const Journey({
    required this.id,
    required this.name,
    required this.mainActivityType,
    required this.status,
    this.organizationId,
    this.apiaryIds = const [],
    this.defaultAttributes = const {},
  });

  final String id;
  final String name;
  final String mainActivityType;
  final String status;
  final String? organizationId;
  final List<String> apiaryIds;

  /// Journey-level subtype attribute defaults (#385) — e.g. a Treatment
  /// journey's `treatment_context`/`treatment_type`/`disease`, a Feeding
  /// journey's `feed_type` — that prefill an attached activity's own
  /// attributes on create (the separate prefill issue). Empty (never null)
  /// when the journey has none set, mirroring [Activity.attributes]'s own
  /// "empty map, not null" convention.
  final Map<String, dynamic> defaultAttributes;

  bool get isOpen => status == journeyStatusOpen;
}

/// Writes journeys against the local store (#45, FR-JO-4, FR-OF-1),
/// mirroring activities_repository.dart's/apiaries_repository.dart's own
/// local-first convention: every write is queued for the write-back seam
/// (walking-skeleton.md §4.4) rather than calling a REST write endpoint
/// directly.
///
/// `organization_id` is deliberately NOT written by [create] — exactly like
/// activities_repository's own omission — derived SERVER-SIDE from the
/// authenticated caller's token on write-back (FR-TEN-2), never from
/// client-supplied data.
///
/// The "apiaries to visit" plan rides a SEPARATE local table
/// ([journeyPlanItemsTable]) from the journey's own row
/// ([journeysTable]) — mirroring [apiaryCountersTable]'s own
/// parent-row-plus-child-rows split for a single owning service — so
/// [create]/[update] write BOTH tables, and PowerSync's CRUD queue carries
/// two independent kinds of op that the connector
/// (powersync_connector.dart's `entityTypeForTable`) routes to the SAME
/// journeys service.
class JourneysRepository {
  JourneysRepository(this._store, {this.currentOrganizationId});

  /// The current organization, for reads of what the needs-fix list holds.
  final String? Function()? currentOrganizationId;

  final LocalStoreEngine _store;
  static const _uuid = Uuid();

  /// The wire op a [create] (when [id] is null) or an [update] would queue for
  /// these values — the input to the **save-time** validation-parity check
  /// (#597, FR-OF-2, D-12, sync.md §9).
  ///
  /// Lives here, next to the SQL, on purpose: the column names below are the
  /// ones [create]'s INSERT and [update]'s UPDATE write. A form calls this and
  /// never builds a column-to-value mapping of its own; the one place it does
  /// name columns is its allow-list of the columns it binds, which a test pins
  /// to the keys this builds.
  ///
  /// `default_attributes` is carried as a **decoded object**, not as the
  /// JSON-encoded TEXT the local column stores: that is the shape the wire op
  /// has by the time it is validated (`powersync_connector.dart`'s
  /// `decodeJsonColumns`, #385), and validating the encoded string instead
  /// would fail the description's `jsonObject` rule against every save.
  ///
  /// The plan items are a separate entity (`journey_plan_item`) written by
  /// their own ops, and are not part of this draft — their only mechanical
  /// rules are that both ids are present UUIDs, which the multi-select cannot
  /// violate.
  static SyncOpDraft draftForSave({
    String? id,
    required String name,
    required String mainActivityType,
    Map<String, dynamic> defaultAttributes = const {},
  }) {
    final data = <String, dynamic>{
      'name': name,
      'main_activity_type': mainActivityType,
      // An edit never writes it: see [update].
      if (id == null) 'status': journeyStatusOpen,
    };
    // Present only when there ARE defaults, mirroring what PowerSync actually
    // uploads: "no defaults" is stored as SQL NULL
    // ([_encodeDefaultAttributes]), and `powersync_diff` DROPS null columns
    // from a `put` (it emits an explicit JSON `null` only from a `patch` that
    // clears a column — measured in #603). Omitting the key is therefore the
    // faithful shape here, and the safe one: absent has always been valid on
    // both sides, and since #603 the explicit `null` is accepted too
    // (`absentWhen: "jsonNull"` in the shared description), so neither form
    // can cost a beekeeper a valid save.
    if (defaultAttributes.isNotEmpty) {
      data['default_attributes'] = defaultAttributes;
    }
    // An edit queues a `patch`; a create queues
    // a `put`. Validating an edit as a `put` would apply `required` rules the
    // server applies to a `put` only (#378).
    return SyncOpDraft(
      op: id == null ? 'put' : 'patch',
      entityType: journeyEntityType,
      id: id ?? draftPlaceholderId,
      data: data,
      updatedAt: draftUpdatedAt(),
    );
  }

  /// Creates a journey with [apiaryIds] as its initial plan (FR-JO-4) —
  /// always starts **open** (D-21). [apiaryIds] may be empty: a journey can
  /// be created first and apiaries added to its plan later via [update].
  /// [defaultAttributes] (#385) is entirely optional — an empty/omitted map
  /// stores NULL, never an empty-object JSON literal (mirrors
  /// [_encodeDefaultAttributes]'s own doc comment).
  Future<String> create({
    required String name,
    required String mainActivityType,
    required List<String> apiaryIds,
    Map<String, dynamic> defaultAttributes = const {},
  }) async {
    final id = _uuid.v4();
    final now = _nowIso();
    // Journey row first, its plan items second — PowerSync uploads queued
    // ops in local write order, and the server's plan-item apply looks up
    // the parent journey row (mirrors apiaries_repository.dart's own
    // apiary-then-counter ordering rationale), so this guarantees the
    // parent exists by the time a plan-item op applies.
    await _store.execute(
      'INSERT INTO $journeysTable '
      '(id, name, main_activity_type, status, default_attributes, created_at, updated_at) '
      'VALUES (?, ?, ?, ?, ?, ?, ?)',
      [
        id,
        name,
        mainActivityType,
        journeyStatusOpen,
        _encodeDefaultAttributes(defaultAttributes),
        now,
        now,
      ],
    );
    for (final apiaryId in apiaryIds) {
      await _insertPlanItem(id, apiaryId, now);
    }
    return id;
  }

  /// JSON-encodes [defaultAttributes] for storage, or `null` (SQL NULL) when
  /// empty — mirrors the server's own NULL-means-no-defaults convention
  /// (services/journeys/store/migrations/00003_add_journey_default_attributes.sql)
  /// rather than ever storing the 2-byte `{}` literal for "no defaults".
  String? _encodeDefaultAttributes(Map<String, dynamic> defaultAttributes) =>
      defaultAttributes.isEmpty ? null : jsonEncode(defaultAttributes);

  Future<void> _insertPlanItem(
    String journeyId,
    String apiaryId,
    String now, [
    LocalWrite? write,
  ]) {
    return (write ?? _store.execute)(
      'INSERT INTO $journeyPlanItemsTable (id, journey_id, apiary_id, created_at) '
      'VALUES (?, ?, ?, ?)',
      [_uuid.v4(), journeyId, apiaryId, now],
    );
  }

  /// One-shot read of a journey by id, including its current plan, or null
  /// if it doesn't (or no longer) exist — mirrors [ActivitiesRepository]'s
  /// `getById`. Used by the edit form's initial load.
  Future<Journey?> getById(String id) async {
    final row = await _store.getOptional(
      'SELECT id, organization_id, name, main_activity_type, status, default_attributes '
      'FROM $journeysTable WHERE id = ?',
      [id],
    );
    // A refused create, and refused plan items, that have left the device
    // (#1014) are read from what the needs-fix list holds.
    final organizationId = currentOrganizationId?.call();
    final held = row != null
        ? null
        : (await heldCreates(
            _store.getAll,
            journeyEntityType,
            organizationId: organizationId,
          ))[id];
    if (row == null && held == null) return null;
    final planned = <String>{
      ...await _planApiaryIds(id),
      for (final item in (await _heldPlanItems(_store.getAll, id)).values)
        if (item['apiary_id'] case final String apiaryId) apiaryId,
    };
    return _fromRow(
      row ??
          {
            'name': '',
            'main_activity_type': '',
            'status': journeyStatusOpen,
            ...keptRow(id, held!),
          },
      planned.toList(),
    );
  }

  /// The refused plan items of [journeyId] the needs-fix list holds, by id.
  Future<Map<String, Map<String, dynamic>>> _heldPlanItems(
    LocalRead read,
    String journeyId,
  ) async => {
    for (final entry in (await heldCreates(
      read,
      journeyPlanItemEntityType,
      organizationId: currentOrganizationId?.call(),
    )).entries)
      if (entry.value['journey_id'] == journeyId) entry.key: entry.value,
  };

  Future<List<String>> _planApiaryIds(String journeyId) async {
    final rows = await _store.getAll(
      'SELECT apiary_id FROM $journeyPlanItemsTable WHERE journey_id = ? '
      'ORDER BY created_at',
      [journeyId],
    );
    return rows.map((r) => r['apiary_id'] as String).toList();
  }

  /// Live single-journey watch (#48, FR-JO-3): the detail screen's read
  /// path, mirroring [ApiariesRepository.watchById]'s/
  /// [ActivitiesRepository.watchById]'s own per-id pattern. Emits null when
  /// the id doesn't (or no longer) exist — deleted, or a stale deep link —
  /// which the caller (journey_detail_screen.dart) handles by bouncing back
  /// to the list, mirroring apiary_detail_screen.dart's own null handling.
  /// [apiaryIds] is deliberately left empty here — see [Journey]'s own doc
  /// comment on why.
  Stream<Journey?> watchById(String id) {
    return _store
        .watch(
          'SELECT id, organization_id, name, main_activity_type, status, default_attributes '
          'FROM $journeysTable WHERE id = ?',
          [id],
        )
        .map((rows) => rows.isEmpty ? null : _fromRow(rows.first, const []));
  }

  /// Updates a journey's name/main_activity_type/defaults and fully replaces
  /// its plan with [apiaryIds] (#45, FR-JO-4, D-21) — the edit form always
  /// resubmits the complete current state (mirrors
  /// add_activity_screen.dart's own convention), so this diffs the requested
  /// plan against the stored one: an apiary no longer in [apiaryIds] is
  /// removed (its local row deleted — a plain local DELETE queues a
  /// PowerSync `delete` op, no identity enrichment needed since a plan
  /// item's own id IS its stable server identity, powersync_schema.dart's
  /// doc comment), and a newly-added one gets a fresh row; an apiary present
  /// in both is left completely untouched.
  ///
  /// The status is left as stored: only [close] and [reopen] change it, so a
  /// form loaded before a change synced in cannot undo it (#752).
  ///
  /// [defaultAttributes] (#385) is REQUIRED, not optional, precisely because
  /// this is a full-resubmit write (this method's own doc comment) — an
  /// omitted value would silently WIPE the journey's stored defaults rather
  /// than preserve them, so every caller must explicitly decide what to
  /// send.
  Future<void> update(
    String id, {
    required String name,
    required String mainActivityType,
    required List<String> apiaryIds,
    required Map<String, dynamic> defaultAttributes,
  }) async {
    final now = _nowIso();
    // #378: skip the journeys-table write when nothing changed — it would
    // still bump updated_at and queue a sync op. The plan-item diffing below
    // is already change-scoped. default_attributes (#385) is compared via its
    // encoded form since Map equality is reference-based.
    final current = await getById(id);
    final encodedDefaultAttributes = _encodeDefaultAttributes(
      defaultAttributes,
    );
    final journeyRowChanged =
        current == null ||
        current.name != name ||
        current.mainActivityType != mainActivityType ||
        _encodeDefaultAttributes(current.defaultAttributes) !=
            encodedDefaultAttributes;
    // One transaction: the plan given here is the whole plan, and what the
    // needs-fix list holds of it changes with it.
    await atomically(_store, (write, read) async {
      // A refused create that has left the device is saved whole, even when
      // nothing changed: that is what sends it again (#1014).
      final created = await insertHeldCreate(
        write,
        read,
        entityType: journeyEntityType,
        id: id,
        values: {
          'name': name,
          'main_activity_type': mainActivityType,
          'default_attributes': encodedDefaultAttributes,
        },
      );
      if (!created && journeyRowChanged) {
        await write(
          'UPDATE $journeysTable SET name = ?, main_activity_type = ?, default_attributes = ?, updated_at = ? '
          'WHERE id = ?',
          [name, mainActivityType, encodedDefaultAttributes, now, id],
        );
      }
      final existing = await read(
        'SELECT id, apiary_id FROM $journeyPlanItemsTable WHERE journey_id = ?',
        [id],
      );
      final existingIdByApiary = {
        for (final row in existing)
          row['apiary_id'] as String: row['id'] as String,
      };
      final desired = apiaryIds.toSet();

      for (final row in existing) {
        if (!desired.contains(row['apiary_id'])) {
          // #276: stamped like every other synced delete, so a plan-item
          // removal queued offline keeps its own delete-time LWW comparator
          // across retries and app restarts.
          await writeDeleteWithLwwStamp(
            write,
            journeyPlanItemsTable,
            row['id'] as String,
          );
        }
      }
      for (final apiaryId in apiaryIds) {
        if (!existingIdByApiary.containsKey(apiaryId)) {
          await _insertPlanItem(id, apiaryId, now, write);
        }
      }
      // A held item whose own row is still there and still wanted is not
      // queued again here: its entry stays, and goes out with a put of the
      // journey. Every other one is replaced by this plan.
      final stillPlanned = {
        for (final row in existing)
          if (desired.contains(row['apiary_id'])) row['id'] as String,
      };
      for (final item in (await _heldPlanItems(read, id)).keys) {
        if (stillPlanned.contains(item)) continue;
        await write('DELETE FROM $rejectedOpsTable WHERE $dedupKeyColumn = ?', [
          item,
        ]);
      }
    });
  }

  /// Closes a journey (D-21): the #46 activity-form picker then hides it by
  /// default. A no-op if [id] doesn't exist or is already closed.
  Future<void> close(String id) => _setStatus(id, journeyStatusClosed);

  /// Reopens a closed journey (D-21, #752), with the same no-op rule.
  Future<void> reopen(String id) => _setStatus(id, journeyStatusOpen);

  /// Writes only the status, so the queued patch cannot carry a stale name,
  /// type, defaults or plan.
  Future<void> _setStatus(String id, String status) async {
    final journey = await getById(id);
    if (journey == null || journey.status == status) return;
    await _store.execute(
      'UPDATE $journeysTable SET status = ?, updated_at = ? WHERE id = ?',
      [status, _nowIso(), id],
    );
  }

  /// Deletes the journey row (FR-JO-4). A local delete — PowerSync's
  /// CRUD queue observes it as a `delete` op regardless, applied server-side
  /// as a tombstone (services/journeys/api/sync.go's applyJourneyOp). The
  /// journey's plan-item rows are deliberately left in place: inert and
  /// invisible once their parent journey is gone, mirroring
  /// apiaries_repository.dart's own "delete apiary, leave its counter rows"
  /// convention. Issued through [deleteWithLwwStamp] (#276) so the op's LWW
  /// comparator is the delete moment, not the upload moment.
  Future<void> delete(String id) =>
      deleteWithLwwStamp(_store, journeysTable, id);

  /// Every journey in the caller's org (#45's minimal list screen; #47 adds
  /// filters later), newest-first. Tenancy (FR-TEN-2) is primarily enforced
  /// by the org-scoped PowerSync Sync Rule; the `organization_id = ? OR
  /// organization_id IS NULL` clause is the same defense-in-depth + "don't
  /// hide a just-created, not-yet-round-tripped local row" tolerance
  /// [ActivitiesRepository.watchAll]'s own doc comment explains.
  Stream<List<Journey>> watchAll({required String? organizationId}) {
    if (organizationId == null) return Stream.value(const []);
    return _store
        .watch(
          'SELECT id, organization_id, name, main_activity_type, status, default_attributes '
          'FROM $journeysTable '
          'WHERE organization_id = ? OR organization_id IS NULL '
          'ORDER BY created_at DESC',
          [organizationId],
        )
        .map((rows) => rows.map((r) => _fromRow(r, const [])).toList());
  }

  /// Candidate journeys for the #46 activity-form picker (FR-JO-1, D-21):
  /// every journey — open OR closed, both are returned here, the picker
  /// itself decides what to show by default vs. behind the "show hidden
  /// journeys" toggle (journey_matching.dart's `splitJourneyCandidates`) —
  /// whose plan currently includes [apiaryId] AND whose
  /// `main_activity_type` is [activityType]. This is the ENTIRE matching
  /// rule (D-21: "the app looks for an open journey whose apiary and
  /// activity type match"), evaluated purely against locally-synced data so
  /// it works fully offline. Newest-first, same convention as [watchAll], so
  /// the picker's auto-select (the first OPEN entry after splitting) is
  /// "the most recently created matching journey".
  Stream<List<Journey>> watchMatching({
    required String apiaryId,
    required String activityType,
    required String? organizationId,
  }) {
    if (organizationId == null) return Stream.value(const []);
    return _store
        .watch(
          'SELECT j.id, j.organization_id, j.name, j.main_activity_type, j.status, j.default_attributes '
          'FROM $journeysTable j '
          'JOIN $journeyPlanItemsTable p ON p.journey_id = j.id '
          'WHERE (j.organization_id = ? OR j.organization_id IS NULL) '
          'AND j.main_activity_type = ? AND p.apiary_id = ? '
          'ORDER BY j.created_at DESC',
          [organizationId, activityType, apiaryId],
        )
        .map((rows) => rows.map((r) => _fromRow(r, const [])).toList());
  }

  /// The relaxed candidate set for the #440/D-31 "attach to a journey that
  /// didn't plan this apiary" picker toggle: every **open** journey whose
  /// `main_activity_type` is [activityType] but whose plan does NOT currently
  /// include [apiaryId] — the exact complement of [watchMatching]'s
  /// apiary-plan JOIN, still scoped to the matching activity type. Closed
  /// journeys are deliberately excluded (D-21 keeps those behind the separate
  /// "show hidden journeys" toggle); this relaxation only ever surfaces open
  /// journeys the user could still meaningfully attach to and grow the plan of
  /// (D-31). Org-scoped and newest-first exactly like [watchMatching]/
  /// [watchAll], evaluated purely against locally-synced data so it works
  /// fully offline. The `NOT EXISTS` guard is what makes a zero-apiary journey
  /// (D-30 — empty plan, matches no apiary) reachable here: it plans no
  /// apiary, so it never includes [apiaryId], so it always qualifies.
  Stream<List<Journey>> watchTypeMatchingUnplanned({
    required String apiaryId,
    required String activityType,
    required String? organizationId,
  }) {
    if (organizationId == null) return Stream.value(const []);
    return _store
        .watch(
          'SELECT j.id, j.organization_id, j.name, j.main_activity_type, j.status, j.default_attributes '
          'FROM $journeysTable j '
          'WHERE (j.organization_id = ? OR j.organization_id IS NULL) '
          'AND j.main_activity_type = ? AND j.status = ? '
          'AND NOT EXISTS ('
          'SELECT 1 FROM $journeyPlanItemsTable p '
          'WHERE p.journey_id = j.id AND p.apiary_id = ?) '
          'ORDER BY j.created_at DESC',
          [organizationId, activityType, journeyStatusOpen, apiaryId],
        )
        .map((rows) => rows.map((r) => _fromRow(r, const [])).toList());
  }

  /// Idempotently adds [apiaryId] to [journeyId]'s plan (D-31, #440) — the
  /// plan-growth half of attaching an activity to a journey that didn't plan
  /// this apiary. Reuses the SAME [_insertPlanItem] write path
  /// [create]/[update] use, so PowerSync's CRUD queue carries the identical
  /// `journey_plan_items` op the server's existing plan-item apply handles and
  /// audits — no new plan-write or history path is invented (FR-HIS). Guarded
  /// by a pre-check so re-selecting (or re-saving) a journey that already
  /// plans the apiary never inserts a duplicate plan row — the newly-planned
  /// apiary then shows in the journey's stats as planned+visited (its
  /// [watchStats] query re-fires on the plan-item write), keeping
  /// "apiaries visited vs planned" coherent (visited ⊆ planned).
  Future<void> addApiaryToPlan(String journeyId, String apiaryId) async {
    final existing = await _store.getOptional(
      'SELECT id FROM $journeyPlanItemsTable '
      'WHERE journey_id = ? AND apiary_id = ?',
      [journeyId, apiaryId],
    );
    if (existing != null) return;
    await _insertPlanItem(journeyId, apiaryId, _nowIso());
  }

  /// One-shot [JourneyStats] for [journeyId] (#49, FR-JO-1, D-2, D-21) — see
  /// [watchStats]'s doc for the query shape; this is its one-shot
  /// counterpart, mirroring [getById]/[watchById]'s existing split.
  Future<JourneyStats> getStats(String journeyId) async {
    final rows = await _store.getAll(_statsSql, [
      journeyId,
      journeyId,
      journeyId,
    ]);
    return _statsFromRows(rows);
  }

  /// Live [JourneyStats] for one journey (#49, FR-JO-1, D-2, D-21, #391) —
  /// apiaries visited vs. planned, hives harvested, honey collected, média
  /// alças/colmeia, and hive-level completion, recomputed whenever a plan
  /// item, an activity, or a planned apiary's hive counter is
  /// added/edited/deleted (a plain write to any of the three re-triggers
  /// this watch — PowerSync/sqlite_async auto-detect a watched query's
  /// source tables via `EXPLAIN QUERY PLAN`, so ONE UNION query spanning
  /// [journeyPlanItemsTable], [activitiesTable], AND [apiaryCountersTable]
  /// is enough to invalidate on writes to any of the three, no manual
  /// multi-stream combination needed).
  ///
  /// Every attribution is by the activity's STORED `journey_id` column (D-21
  /// — "supersedes Q-JOUR" per this issue's own note): this is NOT a live
  /// re-match against the journey's current plan/apiary/type the way
  /// [watchMatching] is. Editing an unrelated activity, or later removing an
  /// apiary from this journey's plan, never changes an activity's own
  /// already-recorded `journey_id` link or retroactively re-attributes it —
  /// only [apiariesVisited]'s membership check against the CURRENT plan can
  /// shift (by design: "planned vs. done" is always against the live plan;
  /// the harvest sums are always against the immutable per-activity link).
  ///
  /// [_statsFromRows] does the row-shape parsing (single query, three row
  /// "kinds" via a `source` discriminator column); [computeJourneyStats]
  /// (journey_stats.dart) does the actual arithmetic, kept dependency-free
  /// and independently unit-tested.
  Stream<JourneyStats> watchStats(String journeyId) {
    return _store
        .watch(_statsSql, [journeyId, journeyId, journeyId])
        .map(_statsFromRows);
  }

  /// One UNION query touching [journeyPlanItemsTable] (the plan),
  /// [activitiesTable] (every activity attributed to this journey by its
  /// stored `journey_id`), AND [apiaryCountersTable] (#391: the planned
  /// apiaries' `hive` counters, the denominator for hive-level completion) —
  /// kept as a single statement specifically so [watchStats]'s live query
  /// invalidates on a write to ANY of the three tables (see its own doc): a
  /// hive-counter edit re-fires the same watch a plan/activity write already
  /// does. The `source` column tells [_statsFromRows] which branch a row
  /// came from; `type`/`attributes` are NULL outside the `activity` branch,
  /// `value` is NULL outside the `hive_count` branch.
  ///
  /// The `hive_count` branch is driven by [journeyPlanItemsTable] (one row
  /// per CURRENTLY planned apiary, never per counter row) with a correlated
  /// subquery for `value` — the exact same `ORDER BY updated_at DESC LIMIT
  /// 1` newest-row-wins shape as apiaries_repository.dart's own
  /// `_hiveCountSubquery`, so the brief optimistic-sync window where a
  /// locally-created counter row and its server-authoritative replacement
  /// coexist never double-counts a planned apiary's hive count here either.
  /// `value` is NULL (not 0) when the apiary has no hive counter row at all
  /// — [_statsFromRows] keeps that apiary out of the resulting map entirely,
  /// which is what lets [JourneyStats.hivesPlanned] distinguish "no counter
  /// data yet" from "some planned apiaries have 0 hives".
  static const _statsSql =
      "SELECT 'plan' AS source, apiary_id, NULL AS type, NULL AS attributes, "
      'NULL AS value '
      'FROM $journeyPlanItemsTable WHERE journey_id = ? '
      'UNION ALL '
      "SELECT 'activity' AS source, apiary_id, type, attributes, NULL AS value "
      'FROM $activitiesTable WHERE journey_id = ? '
      'UNION ALL '
      "SELECT 'hive_count' AS source, p.apiary_id AS apiary_id, NULL AS type, "
      'NULL AS attributes, '
      '(SELECT hc.value FROM $apiaryCountersTable hc '
      'WHERE hc.apiary_id = p.apiary_id AND hc.counter_type = \'$counterTypeHive\' '
      'ORDER BY hc.updated_at DESC LIMIT 1) AS value '
      'FROM $journeyPlanItemsTable p WHERE p.journey_id = ?';

  /// Splits [_statsSql]'s combined row set back into the plan-item apiary
  /// ids, the set of apiary ids with ANY attributed activity (regardless of
  /// type — an apiary counts as "visited" the same way the Melargil
  /// prototype's own `statsJornada` does, docs/design/prototype.md), every
  /// HARVEST-type activity's numeric attributes (D-2: only harvest
  /// activities feed the hive/honey/supers sums), every activity's own
  /// `hives_involved` regardless of type (#391: [JourneyStats.hivesWorked]'s
  /// input — harvest/feeding/treatment all carry it), and the planned
  /// apiaries' hive counter values (#391: [JourneyStats.hivesPlanned]'s
  /// input) — then hands all of it to [computeJourneyStats] for the
  /// arithmetic.
  JourneyStats _statsFromRows(List<Map<String, Object?>> rows) {
    final plannedApiaryIds = <String>[];
    final visitedApiaryIds = <String>{};
    final harvestTotals = <HarvestActivityTotals>[];
    final activityHivesInvolved = <int?>[];
    final plannedApiaryHiveCounts = <String, int>{};

    for (final row in rows) {
      final source = row['source'];
      final apiaryId = row['apiary_id'] as String;
      if (source == 'plan') {
        plannedApiaryIds.add(apiaryId);
        continue;
      }
      if (source == 'hive_count') {
        final value = (row['value'] as num?)?.toInt();
        if (value != null) plannedApiaryHiveCounts[apiaryId] = value;
        continue;
      }

      // source == 'activity'
      visitedApiaryIds.add(apiaryId);
      final rawAttributes = row['attributes'] as String?;
      final attrs = rawAttributes == null
          ? const <String, dynamic>{}
          : (jsonDecode(rawAttributes) as Map<String, dynamic>);
      final hivesInvolved = (attrs['hives_involved'] as num?)?.toInt();
      activityHivesInvolved.add(hivesInvolved);
      if (row['type'] != activityTypeHarvest) continue;
      harvestTotals.add(
        HarvestActivityTotals(
          hivesInvolved: hivesInvolved,
          honeyKg: attrs['honey_kg'] as num?,
          honeySupers: (attrs['honey_supers'] as num?)?.toInt(),
        ),
      );
    }

    return computeJourneyStats(
      plannedApiaryIds: plannedApiaryIds,
      visitedApiaryIds: visitedApiaryIds,
      harvestTotals: harvestTotals,
      activityHivesInvolved: activityHivesInvolved,
      plannedApiaryHiveCounts: plannedApiaryHiveCounts,
    );
  }

  /// Every journey's planned apiary ids across the caller's org (#47,
  /// FR-JO-2), keyed by journey id — the progress-badge input
  /// (journey_filters.dart's `computeJourneyProgress`) that [watchAll]
  /// deliberately leaves out of the list query itself ([Journey]'s own doc
  /// comment above explains why). A journey with no plan items simply has no
  /// entry in the returned map (callers treat a missing key as "nothing
  /// planned yet", [JourneyProgress.zero] in journey_filters.dart).
  ///
  /// Live (`watch`, not a one-shot read) so the badge updates the moment a
  /// plan item is added/removed — mirrors [watchAll]'s own live convention.
  Stream<Map<String, List<String>>> watchPlanApiariesByJourney({
    required String? organizationId,
  }) {
    if (organizationId == null) return Stream.value(const {});
    return _store
        .watch(
          'SELECT p.journey_id AS journey_id, p.apiary_id AS apiary_id '
          'FROM $journeyPlanItemsTable p '
          'JOIN $journeysTable j ON j.id = p.journey_id '
          'WHERE (j.organization_id = ? OR j.organization_id IS NULL)',
          [organizationId],
        )
        .map((rows) {
          final map = <String, List<String>>{};
          for (final row in rows) {
            final journeyId = row['journey_id'] as String;
            (map[journeyId] ??= []).add(row['apiary_id'] as String);
          }
          return map;
        });
  }

  Journey _fromRow(Map<String, Object?> r, List<String> apiaryIds) => Journey(
    id: r['id'] as String,
    organizationId: r['organization_id'] as String?,
    name: r['name'] as String,
    mainActivityType: r['main_activity_type'] as String,
    status: r['status'] as String,
    apiaryIds: apiaryIds,
    defaultAttributes: _decodeDefaultAttributes(
      r['default_attributes'] as String?,
    ),
  );

  /// Decodes a stored `default_attributes` JSON-text column back to a map —
  /// `null` (no defaults set) decodes to an empty map, mirroring
  /// [Journey.defaultAttributes]'s own "empty, never null" doc comment.
  Map<String, dynamic> _decodeDefaultAttributes(String? raw) =>
      raw == null ? const {} : (jsonDecode(raw) as Map<String, dynamic>);

  String _nowIso() => DateTime.now().toUtc().toIso8601String();
}

final journeysRepositoryProvider = FutureProvider<JourneysRepository>((
  ref,
) async {
  final session = await ref.watch(powerSyncProvider.future);
  return JourneysRepository(
    PowerSyncLocalStore(session.db),
    currentOrganizationId: () => ref.read(organizationProvider).value?.id,
  );
}, retry: noRetry);

/// Every journey across the org, live from local SQLite (offline-first) —
/// mirrors [activitiesStreamProvider]'s own org-dependent, never-erroring
/// shape.
final journeysStreamProvider = StreamProvider.autoDispose<List<Journey>>((
  ref,
) async* {
  final repo = await ref.watch(journeysRepositoryProvider.future);
  final org = await ref.watch(organizationProvider.future);
  yield* repo.watchAll(organizationId: org?.id);
}, retry: localReadRetry);

/// Live single journey by id (#48, FR-JO-3) — the detail screen's read path.
/// Family-keyed + autoDispose, mirroring [activityByIdProvider]'s/
/// [apiaryByIdProvider]'s own per-id pattern: a write to an unrelated
/// journey never re-triggers this.
final journeyByIdProvider = StreamProvider.autoDispose.family<Journey?, String>(
  (ref, journeyId) async* {
    final repo = await ref.watch(journeysRepositoryProvider.future);
    yield* repo.watchById(journeyId);
  },
  retry: localReadRetry,
);

/// One journey's live [JourneyStats] (#49, FR-JO-1) — family-keyed +
/// autoDispose, mirroring [activityByIdProvider]'s per-id pattern
/// (activities_repository.dart): a write to an unrelated journey's plan or
/// activities never re-triggers this.
final journeyStatsProvider = StreamProvider.autoDispose
    .family<JourneyStats, String>((ref, journeyId) async* {
      final repo = await ref.watch(journeysRepositoryProvider.future);
      yield* repo.watchStats(journeyId);
    }, retry: localReadRetry);

/// Every journey's planned apiary ids across the org (#47), live from local
/// SQLite — the progress-badge input journeys_list_screen.dart needs
/// alongside [journeysStreamProvider], mirroring that provider's own
/// org-dependent, never-erroring shape.
final journeyPlanApiariesByJourneyProvider =
    StreamProvider.autoDispose<Map<String, List<String>>>((ref) async* {
      final repo = await ref.watch(journeysRepositoryProvider.future);
      final org = await ref.watch(organizationProvider.future);
      yield* repo.watchPlanApiariesByJourney(organizationId: org?.id);
    });
