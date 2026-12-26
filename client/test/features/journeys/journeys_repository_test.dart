import 'dart:async';

import 'package:beekeepingit_client/core/sync/local_store.dart';
import 'package:beekeepingit_client/core/sync/powersync_schema.dart';
import 'package:beekeepingit_client/features/journeys/journey_form_screen.dart';
import 'package:beekeepingit_client/features/journeys/journey_status.dart';
import 'package:beekeepingit_client/features/journeys/journeys_repository.dart';
import 'package:flutter_test/flutter_test.dart';

/// An in-memory [LocalStoreEngine] fake purpose-built to interpret the exact
/// SQL shapes [JourneysRepository] issues — mirrors
/// activities_repository_test.dart's/apiaries_repository_test.dart's own
/// `FakeLocalStore` convention (NFR-ARC-2's seam: testable against a plain
/// Dart fake, no PowerSync/platform channel involved). Models the TWO local
/// tables the repository touches: `journeys` ([rows]) and
/// `journey_plan_items` ([planRows]).
class FakeLocalStore implements LocalStoreEngine {
  final List<Map<String, Object?>> rows = [];
  final List<Map<String, Object?>> planRows = [];
  final _watchController = StreamController<void>.broadcast();

  void _notify() => _watchController.add(null);

  @override
  Stream<List<Map<String, Object?>>> watch(
    String sql, [
    List<Object?> args = const [],
  ]) async* {
    yield _select(sql, args);
    yield* _watchController.stream.map((_) => _select(sql, args));
  }

  @override
  Future<Map<String, Object?>?> getOptional(
    String sql, [
    List<Object?> args = const [],
  ]) async {
    final results = _select(sql, args);
    return results.isEmpty ? null : results.first;
  }

  @override
  Future<List<Map<String, Object?>>> getAll(
    String sql, [
    List<Object?> args = const [],
  ]) async => _select(sql, args);

  /// The delete-time LWW stamp (#276) each deleted row id was removed with —
  /// what `deleteWithLwwStamp` wrote into the hidden `_metadata` column and
  /// PowerSync persists with the queued op.
  final Map<String, String> deleteStamps = {};

  @override
  Future<void> execute(String sql, [List<Object?> args = const []]) async {
    final normalized = sql.trim().toUpperCase();
    // #276's metadata-carrying delete form (`UPDATE <table> SET _deleted =
    // TRUE, _metadata = ? WHERE id = ?`) — checked BEFORE the broad
    // `UPDATE JOURNEYS` branch below, which would otherwise swallow the
    // journeys variant and then mis-read its args as an edit's. The real core
    // extension turns exactly this statement into a local row delete plus a
    // queued DELETE op carrying the metadata.
    if (normalized.startsWith(
      'UPDATE $journeyPlanItemsTable SET _DELETED'.toUpperCase(),
    )) {
      final id = args[1] as String;
      deleteStamps[id] = args[0] as String;
      planRows.removeWhere((r) => r['id'] == id);
      _notify();
      return;
    }
    if (normalized.startsWith(
      'UPDATE $journeysTable SET _DELETED'.toUpperCase(),
    )) {
      final id = args[1] as String;
      deleteStamps[id] = args[0] as String;
      rows.removeWhere((r) => r['id'] == id);
      _notify();
      return;
    }
    if (normalized.startsWith('INSERT INTO $journeysTable'.toUpperCase())) {
      // (id, name, main_activity_type, status, default_attributes,
      //  created_at, updated_at)
      rows.add({
        'id': args[0],
        'organization_id': null,
        'name': args[1],
        'main_activity_type': args[2],
        'status': args[3],
        'default_attributes': args[4],
        'created_at': args[5],
        'updated_at': args[6],
      });
    } else if (normalized.startsWith(
      'INSERT INTO $journeyPlanItemsTable'.toUpperCase(),
    )) {
      // (id, journey_id, apiary_id, created_at)
      planRows.add({
        'id': args[0],
        'journey_id': args[1],
        'apiary_id': args[2],
        'created_at': args[3],
      });
    } else if (normalized.startsWith(
      'UPDATE $journeysTable SET status'.toUpperCase(),
    )) {
      // SET status = ?, updated_at = ? WHERE id = ?
      journeysUpdateCalls++;
      statusStatements.add(sql);
      final row = rows.firstWhere((r) => r['id'] == args[2]);
      row['status'] = args[0];
      row['updated_at'] = args[1];
    } else if (normalized.startsWith('UPDATE $journeysTable'.toUpperCase())) {
      // SET name = ?, main_activity_type = ?, default_attributes = ?,
      //     updated_at = ? WHERE id = ?
      journeysUpdateCalls++;
      final id = args[4];
      final row = rows.firstWhere((r) => r['id'] == id);
      row['name'] = args[0];
      row['main_activity_type'] = args[1];
      row['default_attributes'] = args[2];
      row['updated_at'] = args[3];
    } else {
      throw UnsupportedError('FakeLocalStore.execute: unhandled SQL: $sql');
    }
    _notify();
  }

  /// Count of UPDATE executions against the journeys table — used to assert
  /// a no-op update()/close() genuinely performs no write (#378), not just
  /// that the row's own fields happen to end up unchanged.
  int journeysUpdateCalls = 0;

  /// The SQL of each status-only write (close/reopen).
  final List<String> statusStatements = [];

  @override
  Future<void> clear() async {
    rows.clear();
    planRows.clear();
    _notify();
  }

  List<Map<String, Object?>> _select(String sql, List<Object?> args) {
    final normalized = sql.toUpperCase();
    // watchPlanApiariesByJourney's own query (#47): distinguished from
    // watchMatching's JOIN query below by its own distinctive SELECT list
    // (p.journey_id/p.apiary_id, vs. watchMatching's j.id/j.organization_id/
    // ...) — checked FIRST since both queries JOIN journey_plan_items and
    // would otherwise both match the generic branch below.
    if (normalized.contains('P.JOURNEY_ID AS JOURNEY_ID') &&
        normalized.contains('P.APIARY_ID AS APIARY_ID')) {
      final orgId = args[0];
      final matchingJourneyIds = rows
          .where(
            (r) =>
                r['organization_id'] == orgId || r['organization_id'] == null,
          )
          .map((r) => r['id'])
          .toSet();
      return planRows
          .where((p) => matchingJourneyIds.contains(p['journey_id']))
          .toList();
    }
    // watchTypeMatchingUnplanned's query (#440, D-31) mentions
    // journey_plan_items only inside a NOT EXISTS subquery (no JOIN) —
    // detected by that keyword and checked BEFORE the plain
    // journeyPlanItemsTable branch below (which would otherwise return raw
    // plan-item rows). Args order matches the query's own:
    // [organizationId, activityType, status(open), apiaryId].
    if (normalized.contains('NOT EXISTS')) {
      final orgId = args[0];
      final activityType = args[1];
      final status = args[2];
      final apiaryId = args[3];
      final plannedJourneyIds = planRows
          .where((p) => p['apiary_id'] == apiaryId)
          .map((p) => p['journey_id'])
          .toSet();
      final results =
          rows
              .where(
                (r) =>
                    r['main_activity_type'] == activityType &&
                    r['status'] == status &&
                    (r['organization_id'] == orgId ||
                        r['organization_id'] == null) &&
                    !plannedJourneyIds.contains(r['id']),
              )
              .toList()
            ..sort(
              (a, b) => (b['created_at'] as String).compareTo(
                a['created_at'] as String,
              ),
            );
      return results;
    }
    // watchMatching's join query (#46) mentions BOTH tables — check for the
    // JOIN shape first so it doesn't fall into the plain
    // journeyPlanItemsTable branch below (which would return raw plan-item
    // rows, not journeys). Args order matches watchMatching's own:
    // [organizationId, activityType, apiaryId].
    if (normalized.contains('JOIN') &&
        normalized.contains(journeyPlanItemsTable.toUpperCase())) {
      final orgId = args[0];
      final activityType = args[1];
      final apiaryId = args[2];
      final matchingJourneyIds = planRows
          .where((p) => p['apiary_id'] == apiaryId)
          .map((p) => p['journey_id'])
          .toSet();
      var results = rows
          .where(
            (r) =>
                matchingJourneyIds.contains(r['id']) &&
                r['main_activity_type'] == activityType &&
                (r['organization_id'] == orgId || r['organization_id'] == null),
          )
          .toList();
      results.sort(
        (a, b) =>
            (b['created_at'] as String).compareTo(a['created_at'] as String),
      );
      return results;
    }
    if (normalized.contains(journeyPlanItemsTable.toUpperCase())) {
      var results = List<Map<String, Object?>>.from(planRows);
      // addApiaryToPlan's idempotency pre-check (#440, D-31) filters on BOTH
      // journey_id AND apiary_id — checked first so it doesn't degrade to the
      // journey_id-only filter below (which would wrongly report "already
      // planned" for any other apiary in the same journey).
      if (normalized.contains('WHERE JOURNEY_ID = ? AND APIARY_ID = ?')) {
        results = results
            .where(
              (r) => r['journey_id'] == args[0] && r['apiary_id'] == args[1],
            )
            .toList();
      } else if (normalized.contains('WHERE JOURNEY_ID = ?')) {
        results = results.where((r) => r['journey_id'] == args[0]).toList();
      }
      results.sort(
        (a, b) =>
            (a['created_at'] as String).compareTo(b['created_at'] as String),
      );
      return results;
    }

    var results = List<Map<String, Object?>>.from(rows);
    if (normalized.contains('WHERE ID = ?')) {
      results = results.where((r) => r['id'] == args[0]).toList();
    } else if (normalized.contains(
      'ORGANIZATION_ID = ? OR ORGANIZATION_ID IS NULL',
    )) {
      final orgId = args[0];
      results = results
          .where(
            (r) =>
                r['organization_id'] == orgId || r['organization_id'] == null,
          )
          .toList();
    }
    results.sort(
      (a, b) =>
          (b['created_at'] as String).compareTo(a['created_at'] as String),
    );
    return results;
  }

  void dispose() => _watchController.close();
}

void main() {
  late FakeLocalStore store;
  late JourneysRepository repo;

  setUp(() {
    store = FakeLocalStore();
    repo = JourneysRepository(store);
  });

  tearDown(() => store.dispose());

  group('JourneysRepository.create()', () {
    test(
      'inserts a local journeys row that always starts open (D-21)',
      () async {
        final id = await repo.create(
          name: 'Colheita de Primavera',
          mainActivityType: 'harvest',
          apiaryIds: const ['a1', 'a2'],
        );

        expect(id, isNotEmpty);
        expect(store.rows, hasLength(1));
        final row = store.rows.single;
        expect(row['name'], 'Colheita de Primavera');
        expect(row['main_activity_type'], 'harvest');
        expect(row['status'], journeyStatusOpen);
        // Never set locally (server-derived) — see the class doc.
        expect(row['organization_id'], isNull);
      },
    );

    test('inserts one plan item per apiary id', () async {
      final id = await repo.create(
        name: 'Journey',
        mainActivityType: 'harvest',
        apiaryIds: const ['a1', 'a2', 'a3'],
      );

      expect(store.planRows, hasLength(3));
      expect(store.planRows.map((r) => r['apiary_id']).toSet(), {
        'a1',
        'a2',
        'a3',
      });
      expect(store.planRows.every((r) => r['journey_id'] == id), isTrue);
    });

    test('an empty apiary_ids list is valid — no plan items required at '
        'create time', () async {
      await repo.create(
        name: 'Journey',
        mainActivityType: 'generic',
        apiaryIds: const [],
      );
      expect(store.planRows, isEmpty);
    });

    test(
      'an omitted default_attributes stores NULL, not "{}"  (#385)',
      () async {
        await repo.create(
          name: 'Journey',
          mainActivityType: 'harvest',
          apiaryIds: const [],
        );
        expect(store.rows.single['default_attributes'], isNull);
      },
    );

    test('a non-empty default_attributes stores JSON text (#385)', () async {
      await repo.create(
        name: 'Journey',
        mainActivityType: 'treatment',
        apiaryIds: const [],
        defaultAttributes: const {
          'treatment_context': 'disease_specific',
          'disease': 'Varroose',
        },
      );
      expect(
        store.rows.single['default_attributes'],
        '{"treatment_context":"disease_specific","disease":"Varroose"}',
      );
    });
  });

  group('JourneysRepository.getById()', () {
    test('returns null for an unknown id', () async {
      expect(await repo.getById('missing'), isNull);
    });

    test('returns the journey with its plan apiary ids', () async {
      final id = await repo.create(
        name: 'Journey',
        mainActivityType: 'feeding',
        apiaryIds: const ['a1', 'a2'],
      );

      final journey = await repo.getById(id);

      expect(journey, isNotNull);
      expect(journey!.name, 'Journey');
      expect(journey.mainActivityType, 'feeding');
      expect(journey.status, journeyStatusOpen);
      expect(journey.isOpen, isTrue);
      expect(journey.apiaryIds.toSet(), {'a1', 'a2'});
    });

    test('a journey with no defaults set round-trips an empty map '
        '(#385)', () async {
      final id = await repo.create(
        name: 'Journey',
        mainActivityType: 'harvest',
        apiaryIds: const [],
      );

      final journey = await repo.getById(id);

      expect(journey!.defaultAttributes, isEmpty);
    });

    test('round-trips default_attributes (#385)', () async {
      final id = await repo.create(
        name: 'Journey',
        mainActivityType: 'feeding',
        apiaryIds: const [],
        defaultAttributes: const {'feed_type': 'Xarope 1:1'},
      );

      final journey = await repo.getById(id);

      expect(journey!.defaultAttributes, {'feed_type': 'Xarope 1:1'});
    });
  });

  group('JourneysRepository.watchById() (#48, FR-JO-3)', () {
    test('emits null for an unknown id', () async {
      expect(await repo.watchById('missing').first, isNull);
    });

    test('emits the journey without its plan apiary ids (see the class doc '
        'on why — the detail screen reads watchPlanApiariesByJourney '
        'instead)', () async {
      final id = await repo.create(
        name: 'Journey',
        mainActivityType: 'feeding',
        apiaryIds: const ['a1', 'a2'],
      );

      final journey = await repo.watchById(id).first;

      expect(journey, isNotNull);
      expect(journey!.name, 'Journey');
      expect(journey.mainActivityType, 'feeding');
      expect(journey.status, journeyStatusOpen);
      expect(journey.apiaryIds, isEmpty);
    });

    test('re-emits after the journey row is updated', () async {
      final id = await repo.create(
        name: 'Old name',
        mainActivityType: 'harvest',
        apiaryIds: const [],
      );

      final emissions = <String?>[];
      final sub = repo.watchById(id).listen((j) => emissions.add(j?.name));
      addTearDown(sub.cancel);
      await pumpEventQueue();
      expect(emissions, ['Old name']);

      await repo.update(
        id,
        name: 'New name',
        mainActivityType: 'harvest',
        apiaryIds: const [],
        defaultAttributes: const {},
      );
      await pumpEventQueue();

      expect(emissions.last, 'New name');
    });

    test('emits null again once the journey is deleted', () async {
      final id = await repo.create(
        name: 'Journey',
        mainActivityType: 'harvest',
        apiaryIds: const [],
      );

      final emissions = <bool>[];
      final sub = repo.watchById(id).listen((j) => emissions.add(j != null));
      addTearDown(sub.cancel);
      await pumpEventQueue();
      expect(emissions, [true]);

      await repo.delete(id);
      await pumpEventQueue();

      expect(emissions.last, isFalse);
    });
  });

  group('JourneysRepository.update() plan diffing (#45, FR-JO-4)', () {
    test('removes an apiary no longer in the requested set', () async {
      final id = await repo.create(
        name: 'Journey',
        mainActivityType: 'harvest',
        apiaryIds: const ['a1', 'a2'],
      );

      await repo.update(
        id,
        name: 'Journey',
        mainActivityType: 'harvest',
        apiaryIds: const ['a1'],
        defaultAttributes: const {},
      );

      final journey = await repo.getById(id);
      expect(journey!.apiaryIds, ['a1']);
    });

    test('adds a newly-requested apiary', () async {
      final id = await repo.create(
        name: 'Journey',
        mainActivityType: 'harvest',
        apiaryIds: const ['a1'],
      );

      await repo.update(
        id,
        name: 'Journey',
        mainActivityType: 'harvest',
        apiaryIds: const ['a1', 'a2'],
        defaultAttributes: const {},
      );

      final journey = await repo.getById(id);
      expect(journey!.apiaryIds.toSet(), {'a1', 'a2'});
    });

    test('leaves an unaffected apiary\'s plan-item row untouched (same '
        'local id, not deleted-and-reinserted)', () async {
      final id = await repo.create(
        name: 'Journey',
        mainActivityType: 'harvest',
        apiaryIds: const ['a1', 'a2'],
      );
      final originalRowId = store.planRows.firstWhere(
        (r) => r['apiary_id'] == 'a1',
      )['id'];

      await repo.update(
        id,
        name: 'Journey',
        mainActivityType: 'harvest',
        apiaryIds: const ['a1', 'a3'], // a2 removed, a3 added, a1 unchanged
        defaultAttributes: const {},
      );

      final a1Row = store.planRows.firstWhere((r) => r['apiary_id'] == 'a1');
      expect(a1Row['id'], originalRowId);
    });

    test(
      'updates name/main_activity_type, keeping the stored status (#752)',
      () async {
        final id = await repo.create(
          name: 'Old name',
          mainActivityType: 'harvest',
          apiaryIds: const [],
        );

        await repo.close(id);

        await repo.update(
          id,
          name: 'New name',
          mainActivityType: 'feeding',
          apiaryIds: const [],
          defaultAttributes: const {},
        );

        final journey = await repo.getById(id);
        expect(journey!.name, 'New name');
        expect(journey.mainActivityType, 'feeding');
        expect(journey.status, journeyStatusClosed);
      },
    );

    test('replaces default_attributes wholesale (#385)', () async {
      final id = await repo.create(
        name: 'Journey',
        mainActivityType: 'treatment',
        apiaryIds: const [],
        defaultAttributes: const {'treatment_context': 'general_preventive'},
      );

      await repo.update(
        id,
        name: 'Journey',
        mainActivityType: 'treatment',
        apiaryIds: const [],
        defaultAttributes: const {
          'treatment_context': 'disease_specific',
          'disease': 'Varroose',
        },
      );

      final journey = await repo.getById(id);
      expect(journey!.defaultAttributes, {
        'treatment_context': 'disease_specific',
        'disease': 'Varroose',
      });
    });

    test('an empty default_attributes clears any previously-stored '
        'defaults back to NULL (#385)', () async {
      final id = await repo.create(
        name: 'Journey',
        mainActivityType: 'feeding',
        apiaryIds: const [],
        defaultAttributes: const {'feed_type': 'Xarope 1:1'},
      );

      await repo.update(
        id,
        name: 'Journey',
        mainActivityType: 'feeding',
        apiaryIds: const [],
        defaultAttributes: const {},
      );

      expect(store.rows.single['default_attributes'], isNull);
      final journey = await repo.getById(id);
      expect(journey!.defaultAttributes, isEmpty);
    });

    test('with identical name/main_activity_type/status performs no '
        'journeys-table write at all (#378 — a saved-but-unchanged edit must '
        'not queue a sync op)', () async {
      final id = await repo.create(
        name: 'Journey',
        mainActivityType: 'harvest',
        apiaryIds: const ['a1'],
      );

      await repo.update(
        id,
        name: 'Journey',
        mainActivityType: 'harvest',
        apiaryIds: const ['a1'], // plan unchanged too
        defaultAttributes: const {},
      );

      expect(store.journeysUpdateCalls, 0, reason: 'no write means no sync op');
    });

    test(
      'with identical default_attributes ALSO performs no journeys-table '
      'write (#378+#385: defaults participate in the no-op check too)',
      () async {
        final id = await repo.create(
          name: 'Journey',
          mainActivityType: 'feeding',
          apiaryIds: const [],
          defaultAttributes: const {'feed_type': 'Xarope 1:1'},
        );

        await repo.update(
          id,
          name: 'Journey',
          mainActivityType: 'feeding',
          apiaryIds: const [],
          defaultAttributes: const {'feed_type': 'Xarope 1:1'},
        );

        expect(
          store.journeysUpdateCalls,
          0,
          reason: 'no write means no sync op',
        );
      },
    );

    test('a default_attributes-only change still triggers the '
        'journeys-table write (#378+#385: must not be masked by the '
        'no-op-detection unchanged name/type/status)', () async {
      final id = await repo.create(
        name: 'Journey',
        mainActivityType: 'feeding',
        apiaryIds: const [],
        defaultAttributes: const {'feed_type': 'Xarope 1:1'},
      );

      await repo.update(
        id,
        name: 'Journey',
        mainActivityType: 'feeding',
        apiaryIds: const [],
        defaultAttributes: const {'feed_type': 'Candi'},
      );

      expect(store.journeysUpdateCalls, 1);
      final journey = await repo.getById(id);
      expect(journey!.defaultAttributes, {'feed_type': 'Candi'});
    });
  });

  group('JourneysRepository.close() (#45, D-21)', () {
    test('sets status to closed, keeping name/type/plan unchanged', () async {
      final id = await repo.create(
        name: 'Journey',
        mainActivityType: 'harvest',
        apiaryIds: const ['a1'],
      );

      await repo.close(id);

      final journey = await repo.getById(id);
      expect(journey!.status, journeyStatusClosed);
      expect(journey.isOpen, isFalse);
      expect(journey.name, 'Journey');
      expect(journey.apiaryIds, ['a1']);
    });

    test('preserves default_attributes unchanged (#385)', () async {
      final id = await repo.create(
        name: 'Journey',
        mainActivityType: 'harvest',
        apiaryIds: const [],
        defaultAttributes: const {'lot_batch': 'LOTE-2026-07'},
      );

      await repo.close(id);

      final journey = await repo.getById(id);
      expect(journey!.defaultAttributes, {'lot_batch': 'LOTE-2026-07'});
    });

    test('is a no-op for an unknown id', () async {
      await repo.close('missing'); // must not throw
      expect(store.rows, isEmpty);
    });

    test('closing an already-closed journey performs no journeys-table write '
        '(#378 — a repeat close must not queue a sync op)', () async {
      final id = await repo.create(
        name: 'Journey',
        mainActivityType: 'harvest',
        apiaryIds: const ['a1'],
      );
      await repo.close(id);
      final callsAfterFirstClose = store.journeysUpdateCalls;
      expect(callsAfterFirstClose, greaterThan(0));

      await repo.close(id); // already closed

      expect(store.journeysUpdateCalls, callsAfterFirstClose);
    });
  });

  group('JourneysRepository.reopen() (#752, D-21)', () {
    Future<String> createClosed() async {
      final id = await repo.create(
        name: 'Journey',
        mainActivityType: 'harvest',
        apiaryIds: const ['a1'],
        defaultAttributes: const {'lot_batch': 'LOTE-2026-07'},
      );
      await repo.close(id);
      return id;
    }

    test('sets status to open, keeping name/type/plan/defaults', () async {
      final id = await createClosed();

      await repo.reopen(id);

      final journey = await repo.getById(id);
      expect(journey!.status, journeyStatusOpen);
      expect(journey.name, 'Journey');
      expect(journey.mainActivityType, 'harvest');
      expect(journey.apiaryIds, ['a1']);
      expect(journey.defaultAttributes, {'lot_batch': 'LOTE-2026-07'});
    });

    test('close and reopen write only status and updated_at', () async {
      final id = await createClosed();

      await repo.reopen(id);

      const narrow =
          'UPDATE journeys SET status = ?, updated_at = ? WHERE id = ?';
      expect(store.statusStatements, [narrow, narrow]);
      expect(store.journeysUpdateCalls, 2);
    });

    test('writes nothing for an open journey or an unknown id', () async {
      final id = await repo.create(
        name: 'Journey',
        mainActivityType: 'harvest',
        apiaryIds: const [],
      );

      await repo.reopen(id);
      await repo.reopen('missing');

      expect(store.journeysUpdateCalls, 0);
    });
  });

  group('JourneysRepository.delete()', () {
    test(
      'removes the journey row but leaves plan items in place (mirrors '
      'apiaries_repository.dart\'s own apiary+counter delete convention)',
      () async {
        final id = await repo.create(
          name: 'Journey',
          mainActivityType: 'harvest',
          apiaryIds: const ['a1'],
        );

        await repo.delete(id);

        expect(await repo.getById(id), isNull);
        expect(store.planRows, hasLength(1));
      },
    );

    test('captures the delete-time LWW stamp on the queued op (#276, '
        'FR-OF-1)', () async {
      final id = await repo.create(
        name: 'Journey',
        mainActivityType: 'harvest',
        apiaryIds: const [],
      );

      await repo.delete(id);

      expect(DateTime.parse(store.deleteStamps[id]!).isUtc, isTrue);
    });

    test('a plan-item removed by update() is also delete-time stamped '
        '(#276) — the plan diff queues a real delete op too', () async {
      final id = await repo.create(
        name: 'Journey',
        mainActivityType: 'harvest',
        apiaryIds: const ['a1'],
      );
      final planItemId = store.planRows.single['id'] as String;

      await repo.update(
        id,
        name: 'Journey',
        mainActivityType: 'harvest',
        apiaryIds: const [],
        defaultAttributes: const {},
      );

      expect(store.planRows, isEmpty);
      expect(DateTime.parse(store.deleteStamps[planItemId]!).isUtc, isTrue);
    });
  });

  group('JourneysRepository.watchAll() org-scoping (FR-TEN-2)', () {
    test('returns an empty stream when the organization id is null', () async {
      final journeys = await repo.watchAll(organizationId: null).first;
      expect(journeys, isEmpty);
    });

    test('excludes another organization\'s journeys', () async {
      store.rows.addAll([
        {
          'id': 'own-1',
          'organization_id': 'org-a',
          'name': 'Own journey',
          'main_activity_type': 'harvest',
          'status': journeyStatusOpen,
          'created_at': '2026-06-01T00:00:00Z',
          'updated_at': '2026-06-01T00:00:00Z',
        },
        {
          'id': 'foreign-1',
          'organization_id': 'org-b',
          'name': 'Foreign journey',
          'main_activity_type': 'harvest',
          'status': journeyStatusOpen,
          'created_at': '2026-06-02T00:00:00Z',
          'updated_at': '2026-06-02T00:00:00Z',
        },
      ]);

      final journeys = await repo.watchAll(organizationId: 'org-a').first;

      expect(journeys.map((j) => j.id).toList(), ['own-1']);
    });

    test('still shows a freshly-created, not-yet-synced local row (null '
        'organization_id)', () async {
      await repo.create(
        name: 'Journey',
        mainActivityType: 'harvest',
        apiaryIds: const [],
      );

      final journeys = await repo.watchAll(organizationId: 'org-a').first;

      expect(journeys, hasLength(1));
      expect(journeys.single.organizationId, isNull);
    });
  });

  group('JourneysRepository.watchMatching() (#46, FR-JO-1, D-21)', () {
    void seedJourney({
      required String id,
      required String mainActivityType,
      String status = journeyStatusOpen,
      String? organizationId = 'org-a',
      String createdAt = '2026-06-01T00:00:00Z',
      String? defaultAttributes,
    }) {
      store.rows.add({
        'id': id,
        'organization_id': organizationId,
        'name': 'Journey $id',
        'main_activity_type': mainActivityType,
        'status': status,
        'default_attributes': defaultAttributes,
        'created_at': createdAt,
        'updated_at': createdAt,
      });
    }

    void seedPlanItem(String journeyId, String apiaryId) {
      store.planRows.add({
        'id': 'plan-$journeyId-$apiaryId',
        'journey_id': journeyId,
        'apiary_id': apiaryId,
        'created_at': '2026-06-01T00:00:00Z',
      });
    }

    test('returns an empty stream when the organization id is null', () async {
      final matches = await repo
          .watchMatching(
            apiaryId: 'a1',
            activityType: 'harvest',
            organizationId: null,
          )
          .first;
      expect(matches, isEmpty);
    });

    test(
      'matches a journey whose plan includes the apiary AND whose main '
      'activity type equals the requested one (D-21\'s entire matching rule)',
      () async {
        seedJourney(id: 'j1', mainActivityType: 'harvest');
        seedPlanItem('j1', 'a1');

        final matches = await repo
            .watchMatching(
              apiaryId: 'a1',
              activityType: 'harvest',
              organizationId: 'org-a',
            )
            .first;

        expect(matches.map((j) => j.id), ['j1']);
      },
    );

    test('carries a matched journey\'s default_attributes through (#385, '
        'the prefill flow\'s data source)', () async {
      seedJourney(
        id: 'j1',
        mainActivityType: 'treatment',
        defaultAttributes: '{"treatment_context":"general_preventive"}',
      );
      seedPlanItem('j1', 'a1');

      final matches = await repo
          .watchMatching(
            apiaryId: 'a1',
            activityType: 'treatment',
            organizationId: 'org-a',
          )
          .first;

      expect(matches.single.defaultAttributes, {
        'treatment_context': 'general_preventive',
      });
    });

    test('excludes a journey on the SAME apiary but a DIFFERENT main activity '
        'type (auto-match miss by type)', () async {
      seedJourney(id: 'j1', mainActivityType: 'feeding');
      seedPlanItem('j1', 'a1');

      final matches = await repo
          .watchMatching(
            apiaryId: 'a1',
            activityType: 'harvest',
            organizationId: 'org-a',
          )
          .first;

      expect(matches, isEmpty);
    });

    test(
      'excludes a journey with the SAME activity type but a DIFFERENT apiary '
      'in its plan (auto-match miss by apiary)',
      () async {
        seedJourney(id: 'j1', mainActivityType: 'harvest');
        seedPlanItem('j1', 'a-other');

        final matches = await repo
            .watchMatching(
              apiaryId: 'a1',
              activityType: 'harvest',
              organizationId: 'org-a',
            )
            .first;

        expect(matches, isEmpty);
      },
    );

    test('includes both open and closed matches (the picker itself splits/hides them)', () async {
      seedJourney(
        id: 'open-1',
        mainActivityType: 'harvest',
        createdAt: '2026-06-01T00:00:00Z',
      );
      seedPlanItem('open-1', 'a1');
      seedJourney(
        id: 'closed-1',
        mainActivityType: 'harvest',
        status: journeyStatusClosed,
        createdAt: '2026-06-02T00:00:00Z',
      );
      seedPlanItem('closed-1', 'a1');

      final matches = await repo
          .watchMatching(
            apiaryId: 'a1',
            activityType: 'harvest',
            organizationId: 'org-a',
          )
          .first;

      expect(matches.map((j) => j.id).toSet(), {'open-1', 'closed-1'});
    });

    test(
      'excludes another organization\'s matching journey (FR-TEN-2)',
      () async {
        seedJourney(
          id: 'foreign',
          mainActivityType: 'harvest',
          organizationId: 'org-b',
        );
        seedPlanItem('foreign', 'a1');

        final matches = await repo
            .watchMatching(
              apiaryId: 'a1',
              activityType: 'harvest',
              organizationId: 'org-a',
            )
            .first;

        expect(matches, isEmpty);
      },
    );
  });

  group('JourneysRepository.watchTypeMatchingUnplanned() (#440, D-31)', () {
    void seedJourney({
      required String id,
      required String mainActivityType,
      String status = journeyStatusOpen,
      String? organizationId = 'org-a',
      String createdAt = '2026-06-01T00:00:00Z',
    }) {
      store.rows.add({
        'id': id,
        'organization_id': organizationId,
        'name': 'Journey $id',
        'main_activity_type': mainActivityType,
        'status': status,
        'default_attributes': null,
        'created_at': createdAt,
        'updated_at': createdAt,
      });
    }

    void seedPlanItem(String journeyId, String apiaryId) {
      store.planRows.add({
        'id': 'plan-$journeyId-$apiaryId',
        'journey_id': journeyId,
        'apiary_id': apiaryId,
        'created_at': '2026-06-01T00:00:00Z',
      });
    }

    test('returns an empty stream when the organization id is null', () async {
      final matches = await repo
          .watchTypeMatchingUnplanned(
            apiaryId: 'a1',
            activityType: 'harvest',
            organizationId: null,
          )
          .first;
      expect(matches, isEmpty);
    });

    test('matches an open, type-matching journey whose plan does NOT include '
        'the apiary', () async {
      seedJourney(id: 'j1', mainActivityType: 'harvest');
      seedPlanItem('j1', 'a-other');

      final matches = await repo
          .watchTypeMatchingUnplanned(
            apiaryId: 'a1',
            activityType: 'harvest',
            organizationId: 'org-a',
          )
          .first;

      expect(matches.map((j) => j.id), ['j1']);
    });

    test('surfaces a zero-apiary journey (D-30 — empty plan matches no '
        'apiary, so it always qualifies)', () async {
      seedJourney(id: 'empty-plan', mainActivityType: 'harvest');

      final matches = await repo
          .watchTypeMatchingUnplanned(
            apiaryId: 'a1',
            activityType: 'harvest',
            organizationId: 'org-a',
          )
          .first;

      expect(matches.map((j) => j.id), ['empty-plan']);
    });

    test('EXCLUDES a journey that already plans the apiary (that is '
        'watchMatching\'s job, not this relaxed query)', () async {
      seedJourney(id: 'j1', mainActivityType: 'harvest');
      seedPlanItem('j1', 'a1');

      final matches = await repo
          .watchTypeMatchingUnplanned(
            apiaryId: 'a1',
            activityType: 'harvest',
            organizationId: 'org-a',
          )
          .first;

      expect(matches, isEmpty);
    });

    test('excludes a journey with a DIFFERENT main activity type', () async {
      seedJourney(id: 'j1', mainActivityType: 'feeding');

      final matches = await repo
          .watchTypeMatchingUnplanned(
            apiaryId: 'a1',
            activityType: 'harvest',
            organizationId: 'org-a',
          )
          .first;

      expect(matches, isEmpty);
    });

    test('excludes CLOSED journeys (those stay behind the show-hidden '
        'toggle, D-21)', () async {
      seedJourney(
        id: 'closed-1',
        mainActivityType: 'harvest',
        status: journeyStatusClosed,
      );

      final matches = await repo
          .watchTypeMatchingUnplanned(
            apiaryId: 'a1',
            activityType: 'harvest',
            organizationId: 'org-a',
          )
          .first;

      expect(matches, isEmpty);
    });

    test('excludes another organization\'s journey (FR-TEN-2)', () async {
      seedJourney(
        id: 'foreign',
        mainActivityType: 'harvest',
        organizationId: 'org-b',
      );

      final matches = await repo
          .watchTypeMatchingUnplanned(
            apiaryId: 'a1',
            activityType: 'harvest',
            organizationId: 'org-a',
          )
          .first;

      expect(matches, isEmpty);
    });
  });

  group('JourneysRepository.addApiaryToPlan() (#440, D-31)', () {
    test(
      'adds the apiary to a journey whose plan did not include it',
      () async {
        final id = await repo.create(
          name: 'Journey',
          mainActivityType: 'harvest',
          apiaryIds: const [],
        );

        await repo.addApiaryToPlan(id, 'a1');

        final journey = await repo.getById(id);
        expect(journey!.apiaryIds, ['a1']);
      },
    );

    test('is idempotent — adding an already-planned apiary inserts no '
        'duplicate row', () async {
      final id = await repo.create(
        name: 'Journey',
        mainActivityType: 'harvest',
        apiaryIds: const ['a1'],
      );
      expect(store.planRows, hasLength(1));

      await repo.addApiaryToPlan(id, 'a1');

      expect(store.planRows, hasLength(1));
      final journey = await repo.getById(id);
      expect(journey!.apiaryIds, ['a1']);
    });

    test('a repeat call for the same new apiary is also a no-op', () async {
      final id = await repo.create(
        name: 'Journey',
        mainActivityType: 'harvest',
        apiaryIds: const [],
      );

      await repo.addApiaryToPlan(id, 'a1');
      await repo.addApiaryToPlan(id, 'a1');

      expect(store.planRows.where((r) => r['apiary_id'] == 'a1'), hasLength(1));
    });

    test('reuses the same plan-item write path — the added apiary shows in '
        'watchPlanApiariesByJourney (so journey stats recompute)', () async {
      final id = await repo.create(
        name: 'Journey',
        mainActivityType: 'harvest',
        apiaryIds: const [],
      );

      await repo.addApiaryToPlan(id, 'a1');

      final planByJourney = await repo
          .watchPlanApiariesByJourney(organizationId: 'org-a')
          .first;
      expect(planByJourney[id], ['a1']);
    });
  });

  group('JourneysRepository.watchPlanApiariesByJourney() (#47, FR-JO-2)', () {
    test('returns an empty map when the organization id is null', () async {
      final result = await repo
          .watchPlanApiariesByJourney(organizationId: null)
          .first;
      expect(result, isEmpty);
    });

    test('groups plan-item apiary ids by journey id', () async {
      final j1 = await repo.create(
        name: 'Journey 1',
        mainActivityType: 'harvest',
        apiaryIds: const ['a1', 'a2'],
      );
      final j2 = await repo.create(
        name: 'Journey 2',
        mainActivityType: 'feeding',
        apiaryIds: const ['a3'],
      );

      final result = await repo
          .watchPlanApiariesByJourney(organizationId: 'org-a')
          .first;

      expect(result[j1]!.toSet(), {'a1', 'a2'});
      expect(result[j2], ['a3']);
    });

    test(
      'omits a journey with no plan items — no entry, not an empty list',
      () async {
        final id = await repo.create(
          name: 'Empty plan journey',
          mainActivityType: 'generic',
          apiaryIds: const [],
        );

        final result = await repo
            .watchPlanApiariesByJourney(organizationId: 'org-a')
            .first;

        expect(result.containsKey(id), isFalse);
      },
    );

    test('excludes another organization\'s plan items (FR-TEN-2)', () async {
      store.rows.addAll([
        {
          'id': 'own-1',
          'organization_id': 'org-a',
          'name': 'Own journey',
          'main_activity_type': 'harvest',
          'status': journeyStatusOpen,
          'created_at': '2026-06-01T00:00:00Z',
          'updated_at': '2026-06-01T00:00:00Z',
        },
        {
          'id': 'foreign-1',
          'organization_id': 'org-b',
          'name': 'Foreign journey',
          'main_activity_type': 'harvest',
          'status': journeyStatusOpen,
          'created_at': '2026-06-02T00:00:00Z',
          'updated_at': '2026-06-02T00:00:00Z',
        },
      ]);
      store.planRows.addAll([
        {
          'id': 'plan-own',
          'journey_id': 'own-1',
          'apiary_id': 'a1',
          'created_at': '2026-06-01T00:00:00Z',
        },
        {
          'id': 'plan-foreign',
          'journey_id': 'foreign-1',
          'apiary_id': 'a9',
          'created_at': '2026-06-02T00:00:00Z',
        },
      ]);

      final result = await repo
          .watchPlanApiariesByJourney(organizationId: 'org-a')
          .first;

      expect(result.keys.toSet(), {'own-1'});
    });

    test('re-emits after a plan item is added', () async {
      final id = await repo.create(
        name: 'Journey',
        mainActivityType: 'harvest',
        apiaryIds: const ['a1'],
      );

      final emissions = <int>[];
      final sub = repo
          .watchPlanApiariesByJourney(organizationId: 'org-a')
          .listen((m) => emissions.add(m[id]?.length ?? 0));
      addTearDown(sub.cancel);

      await pumpEventQueue();
      expect(emissions, [1]);

      await repo.update(
        id,
        name: 'Journey',
        mainActivityType: 'harvest',
        apiaryIds: const ['a1', 'a2'],
        defaultAttributes: const {},
      );
      await pumpEventQueue();

      expect(emissions.last, 2);
    });
  });

  /// Pins `draftForSave`'s column map to the INSERT next to it, so the
  /// save-time parity check (#597) cannot drift into validating a shape
  /// nothing writes.
  group('draftForSave mirrors the write (#597)', () {
    test('every drafted column is written by create()', () async {
      await repo.create(
        name: 'Colheita de Primavera',
        mainActivityType: 'harvest',
        apiaryIds: const [],
        defaultAttributes: const {'lot_batch': 'L-2026-01'},
      );

      final draft = JourneysRepository.draftForSave(
        name: 'Colheita de Primavera',
        mainActivityType: 'harvest',
        defaultAttributes: const {'lot_batch': 'L-2026-01'},
      );

      final row = store.rows.single;
      expect(draft.op, 'put');
      for (final column in draft.data!.keys) {
        expect(
          row.containsKey(column),
          isTrue,
          reason: 'drafted column $column is not written by create()',
        );
      }
      expect(row['name'], draft.data!['name']);
      expect(row['main_activity_type'], draft.data!['main_activity_type']);
      expect(row['status'], draft.data!['status']);
      // `default_attributes` is deliberately the one column whose VALUE
      // differs: the row stores JSON-encoded TEXT, while the draft (like the
      // wire op) carries the decoded object.
      expect(row['default_attributes'], '{"lot_batch":"L-2026-01"}');
      expect(draft.data!['default_attributes'], const {
        'lot_batch': 'L-2026-01',
      });
    });

    test('an edit drafts a patch, matching the op an UPDATE queues', () {
      final draft = JourneysRepository.draftForSave(
        id: 'j1',
        name: 'Colheita',
        mainActivityType: 'harvest',
      );
      expect(draft.op, 'patch');
      expect(draft.id, 'j1');
    });

    test('the journey form binds only real drafted columns', () {
      // Without this, a column renamed in draftForSave but not in the form's
      // allow-list would silently turn the check off for that field — a
      // fail-open drift nothing else would catch.
      final drafted = JourneysRepository.draftForSave(
        name: 'x',
        mainActivityType: 'harvest',
      ).data!.keys.toSet();
      expect(journeyFormSyncCheckedColumns.difference(drafted), isEmpty);
    });

    test('no defaults are drafted as ABSENT, mirroring what a put uploads', () {
      // `powersync_diff` drops null columns from a `put` (#603), so an empty
      // bag reaches the wire as an absent field, not as an explicit `null` —
      // and the draft has to look like the op, not like the local row.
      // Either form validates today (#603 made the null literal acceptable
      // too, via `absentWhen: "jsonNull"`), so this pins fidelity to the wire
      // rather than guarding against a rejection.
      final draft = JourneysRepository.draftForSave(
        name: 'Colheita',
        mainActivityType: 'harvest',
      );
      expect(draft.data!.containsKey('default_attributes'), isFalse);
    });
  });
}
