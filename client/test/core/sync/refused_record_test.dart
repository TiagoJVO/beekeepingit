import 'dart:convert';
import 'dart:io';

import 'package:beekeepingit_client/core/storage/local_prefs.dart';
import 'package:beekeepingit_client/core/sync/local_store.dart';
import 'package:beekeepingit_client/core/sync/local_store_owner.dart';
import 'package:beekeepingit_client/core/sync/powersync_connector.dart';
import 'package:beekeepingit_client/core/sync/powersync_local_store.dart';
import 'package:beekeepingit_client/core/sync/powersync_schema.dart';
import 'package:beekeepingit_client/features/activities/activities_repository.dart';
import 'package:beekeepingit_client/features/apiaries/apiaries_repository.dart';
import 'package:beekeepingit_client/features/journeys/journeys_repository.dart';
import 'package:beekeepingit_client/features/sync/sync_rejected_repository.dart';
import 'package:beekeepingit_client/features/todos/todos_repository.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:powersync/powersync.dart';

/// Refused edits of records the server does not have (#990, FR-OF-2, D-12),
/// on a real [PowerSyncDatabase] that never connects: the upload runs against
/// a fake server, and everything asserted is what stays on the device.
void main() {
  late Directory dir;
  late PowerSyncDatabase db;
  late PowerSyncLocalStore store;
  late SyncRejectedRepository repo;
  late List<List<Map<String, dynamic>>> pushed;
  late List<http.Response> answers;
  late BeekeepingitConnector connector;

  setUp(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    dir = await Directory.systemTemp.createTemp('beekeepingit-refused');
    db = PowerSyncDatabase(
      schema: appSchema,
      path: '${dir.path}${Platform.pathSeparator}test.db',
    );
    await db.initialize();
    store = PowerSyncLocalStore(db);
    repo = SyncRejectedRepository(store);
    pushed = [];
    answers = [];
    connector = BeekeepingitConnector(
      getAccessToken: () async => 'token',
      hasMembership: () => true,
      client: MockClient((request) async {
        final body = jsonDecode(request.body) as Map<String, dynamic>;
        pushed.add((body['ops'] as List).cast<Map<String, dynamic>>());
        return answers.removeAt(0);
      }),
    );
  });

  tearDown(() async {
    connector.dispose();
    await db.close();
    try {
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    } on FileSystemException {
      // Windows can hold the SQLite handle a moment longer.
    }
  });

  http.Response refused(String field, String code, {int op = 0}) =>
      http.Response(
        jsonEncode({
          'code': 'validation.failed',
          'errors': [
            {'field': 'ops[$op].$field', 'code': code},
          ],
        }),
        422,
      );

  Future<void> uploadAll() async {
    while (await db.getNextCrudTransaction() != null) {
      await connector.uploadData(db);
    }
  }

  Future<void> forgetQueue() async {
    var tx = await db.getNextCrudTransaction();
    while (tx != null) {
      await tx.complete();
      tx = await db.getNextCrudTransaction();
    }
  }

  /// An apiary the device already had: in the local store, nothing queued.
  Future<void> syncedApiary() async {
    await db.execute(
      'INSERT INTO $apiariesTable (id, name, notes, location_lon, '
      'location_lat, created_at, updated_at) VALUES (?, ?, ?, ?, ?, ?, ?)',
      [
        _id,
        'Serra',
        'by the dam',
        -8.6,
        41.1,
        '2026-07-14T09:00:00.000Z',
        '2026-07-14T09:00:00.000Z',
      ],
    );
    await forgetQueue();
  }

  Future<void> rename(String name) => db.execute(
    'UPDATE $apiariesTable SET name = ?, updated_at = ? WHERE id = ?',
    [name, '2026-07-14T10:00:00.000Z', _id],
  );

  Future<RejectedOp> entry() async => (await repo.watchAll().first).single;

  Future<List<Map<String, Object?>>> apiaries() =>
      db.getAll('SELECT id, name, notes, location_lon FROM $apiariesTable');

  for (final code in ['not_found', 'deleted']) {
    test('(id, $code): the whole record is kept, the queue moves on and '
        'nothing is sent again by itself', () async {
      await syncedApiary();
      await rename('Serra Norte');
      answers.add(refused('id', code));

      await uploadAll();

      final kept = await entry();
      expect(kept.wholeRecord, isTrue);
      expect(kept.record, containsPair('name', 'Serra Norte'));
      expect(kept.record, containsPair('notes', 'by the dam'));
      expect(kept.record, containsPair('location_lat', 41.1));
      expect(await db.getNextCrudTransaction(), isNull);
    });
  }

  test('two queued edits, both refused, still keep the whole record', () async {
    await syncedApiary();
    await rename('First');
    await rename('Second');
    answers.addAll([refused('id', 'not_found'), refused('id', 'not_found')]);

    await uploadAll();

    final kept = await entry();
    expect(pushed, hasLength(2));
    expect(kept.wholeRecord, isTrue);
    expect(kept.record, containsPair('name', 'Second'));
    expect(kept.record, containsPair('notes', 'by the dam'));
  });

  test('when the local row is already gone, what there is stays', () async {
    await syncedApiary();
    await rename('Serra Norte');
    await db.execute('DELETE FROM $apiariesTable WHERE id = ?', [_id]);
    answers.addAll([refused('id', 'not_found'), http.Response('{}', 500)]);
    await connector.uploadData(db);

    final kept = await entry();
    expect(kept.wholeRecord, isFalse);
    expect(kept.record, containsPair('name', 'Serra Norte'));
    expect(kept.record, isNot(contains('notes')));
  });

  group('after a refused create', () {
    Future<void> createRefused() async {
      await db.execute(
        'INSERT INTO $apiariesTable (id, name, notes, location_lon, '
        'location_lat, updated_at) VALUES (?, ?, ?, ?, ?, ?)',
        [_id, 'x' * 201, 'by the dam', -8.6, 41.1, '2026-07-14T09:00:00.000Z'],
      );
      await uploadAll(); // the parity check refuses it before any request
      expect(pushed, isEmpty);
    }

    test('the next edit goes out as a full put, even with the local row '
        'changed under it', () async {
      await createRefused();
      await db.execute(
        'UPDATE $apiariesTable SET name = ?, notes = NULL, updated_at = ? '
        'WHERE id = ?',
        ['Serra', '2026-07-14T10:00:00.000Z', _id],
      );
      answers.add(http.Response('{"results":[]}', 200));

      await uploadAll();

      final op = pushed.single.single;
      expect(op['op'], 'put');
      expect(op['data'], containsPair('name', 'Serra'));
      expect(op['data'], containsPair('location_lat', 41.1));
      expect((op['data'] as Map)['notes'], isNull);
      expect(await repo.watchAll().first, isEmpty);
    });

    test('a later refusal merges: still a put, nothing lost', () async {
      await createRefused();
      await db.execute(
        'UPDATE $apiariesTable SET place_label = ?, updated_at = ? '
        'WHERE id = ?',
        ['Montargil', '2026-07-14T10:00:00.000Z', _id],
      );

      await uploadAll();

      final kept = await entry();
      expect(kept.op, 'put');
      expect(kept.record, containsPair('notes', 'by the dam'));
      expect(kept.record, containsPair('place_label', 'Montargil'));
    });
  });

  group('refused text survives later edits', () {
    test('a later successful edit clears only the fields it carried', () async {
      await syncedApiary();
      await db.execute(
        'UPDATE $apiariesTable SET name = ?, notes = ?, updated_at = ? '
        'WHERE id = ?',
        ['New name', 'typed offline', '2026-07-14T10:00:00.000Z', _id],
      );
      answers.addAll([
        refused('data.notes', 'invalid'),
        http.Response('{"results":[]}', 200),
      ]);
      await uploadAll();
      await rename('Another name');

      await uploadAll();

      final kept = await entry();
      expect(kept.record, containsPair('notes', 'typed offline'));
      expect(kept.record, isNot(contains('name')));
    });

    test('the entry goes once a later edit carried all of it', () async {
      await syncedApiary();
      await rename('x' * 201);
      await uploadAll();
      await rename('Short');
      answers.add(http.Response('{"results":[]}', 200));

      await uploadAll();

      expect(await repo.watchAll().first, isEmpty);
    });

    test('kept values win over a row the server reverted', () async {
      await syncedApiary();
      await db.execute(
        'UPDATE $apiariesTable SET notes = ?, updated_at = ? WHERE id = ?',
        ['typed offline', '2026-07-14T10:00:00.000Z', _id],
      );
      answers.addAll([
        refused('data.notes', 'invalid'),
        refused('id', 'not_found'),
      ]);
      await uploadAll();
      await db.execute('UPDATE $apiariesTable SET notes = ?', ['by the dam']);
      await forgetQueue();
      await rename('Serra Norte');

      await uploadAll();

      final kept = await entry();
      expect(kept.record, containsPair('notes', 'typed offline'));
      expect(kept.record, containsPair('name', 'Serra Norte'));
      expect(kept.record, containsPair('location_lat', 41.1));
    });
  });

  group('create again, offline', () {
    Future<void> goneApiaryWithHives(String code) async {
      await syncedApiary();
      await db.execute(
        'INSERT INTO $apiaryCountersTable (id, apiary_id, counter_type, value, '
        'updated_at) VALUES (?, ?, ?, ?, ?)',
        [_counterId, _id, 'hive', 12, '2026-07-14T09:00:00.000Z'],
      );
      await forgetQueue();
      await rename('Serra Norte');
      answers.add(refused('id', code));
      await uploadAll();
    }

    for (final (code, sameId) in [('not_found', true), ('deleted', false)]) {
      test('after $code the counters go with the apiary, in one transaction, '
          'and the old row is not left behind', () async {
        await goneApiaryWithHives(code);
        expect((await entry()).counters.single['value'], 12);

        await repo.createAgain(await entry());

        final row = (await apiaries()).single;
        final tx = (await db.getNextCrudTransaction())!;
        final puts = tx.crud.where((e) => e.op == UpdateType.put).toList();
        expect(puts.map((e) => e.table), [apiariesTable, apiaryCountersTable]);
        expect(puts.last.opData, containsPair('apiary_id', row['id']));
        expect(puts.last.opData, containsPair('value', 12));
        expect(puts.last.id == _counterId, sameId);
        expect(tx.crud.where((e) => e.id == _id && !sameId).map((e) => e.op), [
          if (!sameId) UpdateType.delete,
        ]);
        await tx.complete();
        expect(await db.getNextCrudTransaction(), isNull);
      });
    }

    test('closed half-way, nothing is written and the entry stays', () async {
      await goneApiaryWithHives('deleted');
      final interrupted = SyncRejectedRepository(_ClosedHalfWay(store));

      await expectLater(
        interrupted.createAgain(await entry()),
        throwsStateError,
      );

      expect((await apiaries()).single['id'], _id);
      expect(await db.getNextCrudTransaction(), isNull);
      expect((await entry()).recordId, _id);
    });

    test('a newer hive count held in its own entry is the one sent', () async {
      await goneApiaryWithHives('not_found');
      await db.execute(
        'UPDATE $apiaryCountersTable SET value = ?, updated_at = ? '
        'WHERE id = ?',
        [20, '2026-07-14T11:00:00.000Z', _counterId],
      );
      answers.add(refused('data.apiary_id', 'not_found'));
      await uploadAll();

      final apiary = (await repo.watchAll().first).singleWhere(
        (o) => o.entityType == apiaryEntityType,
      );
      await repo.createAgain(apiary);

      final puts = (await db.getNextCrudTransaction())!.crud;
      expect(puts.last.opData, containsPair('value', 20));
      expect(await repo.watchAll().first, isEmpty);
    });

    test('a second tap makes no second record', () async {
      await goneApiaryWithHives('deleted');
      final op = await entry();

      await Future.wait([repo.createAgain(op), repo.createAgain(op)]);

      expect(await apiaries(), hasLength(1));
    });

    test('a record of another organization is never created again', () async {
      await syncedApiary();
      await db.execute('UPDATE $apiariesTable SET organization_id = ?', ['A']);
      await forgetQueue();
      await rename('Serra Norte');
      answers.add(refused('id', 'not_found'));
      await uploadAll();

      final inB = SyncRejectedRepository(store, organizationId: 'B');
      final op = (await inB.watchAll().first).single;
      expect(op.canCreateAgain, isFalse);
      await inB.createAgain(op);
      expect(await db.getNextCrudTransaction(), isNull);

      final inA = SyncRejectedRepository(store, organizationId: 'A');
      expect((await inA.watchAll().first).single.canCreateAgain, isTrue);
    });

    for (final (code, sameId) in [('not_found', true), ('deleted', false)]) {
      test('after $code it is a full put with ${sameId ? 'the same' : 'a new'} '
          'id, shown at once', () async {
        await syncedApiary();
        await rename('Serra Norte');
        answers.add(refused('id', code));
        await uploadAll();
        // What the next checkpoint does to a row the server does not have.
        if (!sameId) {
          await db.execute('DELETE FROM $apiariesTable');
          await forgetQueue();
        }

        await repo.createAgain(await entry());

        final row = (await apiaries()).single;
        expect(row['id'] == _id, sameId);
        expect(row['name'], 'Serra Norte');
        expect(row['notes'], 'by the dam');
        expect(await repo.watchAll().first, isEmpty);
        final queued = (await db.getNextCrudTransaction())!.crud.single;
        expect(queued.op, UpdateType.put);
        expect(queued.id, row['id']);
        expect(queued.opData, containsPair('location_lat', 41.1));
      });
    }

    test('a JSON column goes back as the text the app stores', () async {
      await db.execute(
        'INSERT INTO $activitiesTable (id, apiary_id, type, occurred_at, '
        'attributes, updated_at) VALUES (?, ?, ?, ?, ?, ?)',
        [_id, _id, 'harvest', '2026-07-14', '{"honey_kg":3}', '2026-07-14'],
      );
      await forgetQueue();
      await db.execute(
        'UPDATE $activitiesTable SET attributes = ?, updated_at = ? '
        'WHERE id = ?',
        ['{"honey_kg":4}', '2026-07-14T10:00:00.000Z', _id],
      );
      answers.add(refused('id', 'not_found'));
      await uploadAll();

      await repo.createAgain(await entry());

      final row = await db.get('SELECT attributes FROM $activitiesTable');
      expect(jsonDecode(row['attributes'] as String), {'honey_kg': 4});
    });
  });

  group('what hangs from a fixed new record (#1014)', () {
    const nameTooLong =
        'UPDATE $apiariesTable SET name = ?, updated_at = ? '
        'WHERE id = ?';

    test('an apiary goes out with its held counter, last, and both entries '
        'clear', () async {
      await db.writeTransaction((tx) async {
        await tx.execute(
          'INSERT INTO $apiariesTable (id, name, location_lon, location_lat, '
          'updated_at) VALUES (?, ?, ?, ?, ?)',
          [_id, 'x' * 201, -8.6, 41.1, '2026-07-14T09:00:00.000Z'],
        );
        await tx.execute(
          'INSERT INTO $apiaryCountersTable (id, apiary_id, counter_type, '
          'value, updated_at) VALUES (?, ?, ?, ?, ?)',
          [_counterId, _id, 'hive', 12, '2026-07-14T09:00:00.000Z'],
        );
      });
      await uploadAll();
      expect(await repo.watchAll().first, hasLength(2));
      await db.execute(nameTooLong, ['Serra', '2026-07-14T10:00:00.000Z', _id]);
      answers.add(http.Response('{"results":[]}', 200));

      await uploadAll();

      final ops = pushed.single;
      expect(ops.map((o) => o['entity_type']), ['apiary', 'apiary_counter']);
      expect(ops.last['data'], containsPair('value', 12));
      expect(ops.last['updated_at'], '2026-07-14T09:00:00.000Z');
      expect(ops.last.keys, ['op', 'entity_type', 'id', 'data', 'updated_at']);
      expect(await repo.watchAll().first, isEmpty);
    });

    test(
      'a bad plan item does not stop the fixed journey, and stays',
      () async {
        await db.writeTransaction((tx) async {
          await tx.execute(
            'INSERT INTO $journeysTable (id, name, main_activity_type, status, '
            'updated_at) VALUES (?, ?, ?, ?, ?)',
            [_id, 'x' * 201, 'harvest', 'open', '2026-07-14T09:00:00.000Z'],
          );
          for (final (item, apiary) in [(_counterId, _id), (_itemId, 'nope')]) {
            await tx.execute(
              'INSERT INTO $journeyPlanItemsTable (id, journey_id, apiary_id) '
              'VALUES (?, ?, ?)',
              [item, _id, apiary],
            );
          }
        });
        await uploadAll();
        await db.execute(
          'UPDATE $journeysTable SET name = ?, updated_at = ? WHERE id = ?',
          ['Spring', '2026-07-14T10:00:00.000Z', _id],
        );
        answers.add(http.Response('{"results":[]}', 200));

        await uploadAll();

        expect(pushed.single.map((o) => o['id']), [_id, _counterId]);
        expect((await entry()).recordId, _itemId);
      },
    );

    /// A dead-letter row, as a refused upload left it.
    Future<void> held(
      String id,
      Map<String, dynamic> data, {
      List<(String, String)> errors = const [],
    }) => db.execute(
      'INSERT INTO $rejectedOpsTable (id, entity_type, $dedupKeyColumn, '
      'fix_apiary_id, op, payload, error_detail) VALUES (uuid(), ?, ?, ?, ?, '
      '?, ?)',
      [
        apiaryCounterEntityType,
        '$_id:${data['counter_type']}',
        _id,
        'put',
        jsonEncode({
          'op': 'put',
          'entity_type': apiaryCounterEntityType,
          'id': id,
          'data': {'apiary_id': _id, ...data},
          'updated_at': '2026-07-14T09:00:00.000Z',
        }),
        jsonEncode({
          'errors': [
            for (final (field, code) in errors) {'field': field, 'code': code},
          ],
        }),
      ],
    );

    test('only a child refused for its parent is sent with it', () async {
      await held(
        _counterId,
        {'counter_type': 'hive', 'value': 3},
        errors: [('data.apiary_id', 'not_found')],
      );
      await held(
        _itemId,
        {'counter_type': 'nuc', 'value': 4},
        errors: [('data.value', 'too_large')],
      );
      await db.execute(
        'INSERT INTO $apiariesTable (id, name, location_lon, location_lat, '
        'updated_at) VALUES (?, ?, ?, ?, ?)',
        [_id, 'Serra', -8.6, 41.1, '2026-07-14T10:00:00.000Z'],
      );
      answers.add(http.Response('{"results":[]}', 200));

      await uploadAll();

      expect(pushed.single.map((o) => o['id']), [_id, _counterId]);
      expect((await entry()).recordId, _itemId);
    });

    test('the children sent with it keep the upload within 500 ops', () async {
      for (var i = 0; i < 502; i++) {
        final id = '00000000-0000-4000-8000-${'$i'.padLeft(12, '0')}';
        await held(id, {'counter_type': 't$i', 'value': 1});
      }
      await db.execute(
        'INSERT INTO $apiariesTable (id, name, location_lon, location_lat, '
        'updated_at) VALUES (?, ?, ?, ?, ?)',
        [_id, 'Serra', -8.6, 41.1, '2026-07-14T10:00:00.000Z'],
      );
      answers.add(http.Response('{"results":[]}', 200));

      await uploadAll();

      expect(pushed.single, hasLength(500));
      expect(await repo.watchAll().first, hasLength(3));
    });
  });

  group('one upload for several services (#1014)', () {
    /// An apiary and an activity on it, in one transaction.
    Future<void> apiaryAndActivity({String type = 'harvest'}) =>
        db.writeTransaction((tx) async {
          await tx.execute(
            'INSERT INTO $apiariesTable (id, name, location_lon, '
            'location_lat, updated_at) VALUES (?, ?, ?, ?, ?)',
            [_id, 'Serra', -8.6, 41.1, '2026-07-14T09:00:00.000Z'],
          );
          await tx.execute(
            'INSERT INTO $activitiesTable (id, apiary_id, type, occurred_at, '
            'updated_at) VALUES (?, ?, ?, ?, ?)',
            [_itemId, _id, type, '2026-07-14', '2026-07-14T09:00:00.000Z'],
          );
        });

    List<List<Object?>> sent() => [
      for (final ops in pushed) [for (final op in ops) op['id']],
    ];

    test('a refusal keeps only the ops it names; the rest go again', () async {
      await apiaryAndActivity();
      answers.addAll([
        refused('data.type', 'invalid', op: 1),
        http.Response('{"results":[]}', 200),
      ]);

      await uploadAll();

      expect(sent(), [
        [_id, _itemId],
        [_id],
      ]);
      expect((await entry()).recordId, _itemId);
      expect((await entry()).fieldIssues.single.field, 'data.type');
      expect(await db.getNextCrudTransaction(), isNull);
    });

    test(
      'what hangs from a refused record is refused in the next round',
      () async {
        await apiaryAndActivity();
        answers.addAll([
          refused('id', 'not_found'),
          refused('data.apiary_id', 'not_found'),
        ]);

        await uploadAll();

        expect(sent(), [
          [_id, _itemId],
          [_itemId],
        ]);
        final kept = await repo.watchAll().first;
        expect(
          {for (final k in kept) k.recordId: k.fieldIssues.single.field},
          {_id: 'id', _itemId: 'data.apiary_id'},
        );
        expect(await db.getNextCrudTransaction(), isNull);
      },
    );

    test('a refusal that names no op keeps everything', () async {
      await apiaryAndActivity();
      answers.add(refused('id', 'not_found', op: 7));

      await uploadAll();

      expect(pushed, hasLength(1));
      expect(await repo.watchAll().first, hasLength(2));
      expect(await db.getNextCrudTransaction(), isNull);
    });

    test('a failure in a later round keeps the whole upload queued and writes '
        'nothing', () async {
      await apiaryAndActivity();
      answers.addAll([
        refused('data.type', 'invalid', op: 1),
        http.Response('{}', 502),
      ]);

      await expectLater(connector.uploadData(db), throwsException);

      expect(await repo.watchAll().first, isEmpty);
      expect((await db.getNextCrudTransaction())!.crud, hasLength(2));
    });

    test('an op the app itself refuses leaves the others to go', () async {
      await apiaryAndActivity(type: '');
      answers.add(http.Response('{"results":[]}', 200));

      await uploadAll();

      expect(sent(), [
        [_id],
      ]);
      expect((await entry()).recordId, _itemId);
    });
  });

  group('a refused new record that has left the device (#1014)', () {
    /// What the next checkpoint does to a row the server does not have.
    Future<void> leaveDevice(String table) async {
      await db.execute('DELETE FROM $table');
      await forgetQueue();
    }

    Future<List<CrudEntry>> queued() async =>
        (await db.getNextCrudTransaction())?.crud ?? const [];

    Future<void> apiaryRefused() async {
      await db.execute(
        'INSERT INTO $apiariesTable (id, name, notes, location_lon, '
        'location_lat, updated_at) VALUES (?, ?, ?, ?, ?, ?)',
        [_id, 'Serra', 'by the dam', -8.6, 41.1, '2026-07-14T09:00:00.000Z'],
      );
      answers.add(refused('data.name', 'invalid'));
      await uploadAll();
      await leaveDevice(apiariesTable);
    }

    test('an apiary opens with what was kept, and saving puts it whole; a '
        'cleared field stays cleared after a second refusal', () async {
      await apiaryRefused();
      final apiaries = ApiariesRepository(store);

      final kept = await apiaries.getById(_id, organizationId: 'A');
      expect(kept!.name, 'Serra');
      expect(kept.notes, 'by the dam');

      await apiaries.update(
        _id,
        name: 'Serra Norte',
        notes: null,
        notesProvided: true,
      );

      final put = (await queued()).single;
      expect(put.op, UpdateType.put);
      expect(put.opData, containsPair('name', 'Serra Norte'));
      expect(put.opData, containsPair('location_lat', 41.1));
      expect(put.opData?['notes'], isNull);

      answers.add(refused('data.name', 'invalid'));
      await uploadAll();

      final held = await entry();
      expect(held.op, 'put');
      expect(held.record, containsPair('name', 'Serra Norte'));
      expect(held.record, isNot(contains('notes')));
    });

    test('nothing is opened for another organization', () async {
      await db.execute(
        'INSERT INTO $apiariesTable (id, organization_id, name, updated_at) '
        'VALUES (?, ?, ?, ?)',
        [_id, 'A', 'Serra', '2026-07-14T09:00:00.000Z'],
      );
      answers.add(refused('data.location_lon', 'required'));
      await uploadAll();
      await leaveDevice(apiariesTable);
      final apiaries = ApiariesRepository(store);

      expect(await apiaries.getById(_id, organizationId: 'B'), isNull);
      expect(await apiaries.getById(_id, organizationId: 'A'), isNotNull);
    });

    test('an activity is saved even when the form changed nothing', () async {
      await db.execute(
        'INSERT INTO $activitiesTable (id, apiary_id, type, occurred_at, '
        'attributes, updated_at) VALUES (?, ?, ?, ?, ?, ?)',
        [
          _itemId,
          _id,
          'harvest',
          '2026-07-14',
          '{"honey_kg":3}',
          '2026-07-14T09:00:00.000Z',
        ],
      );
      answers.add(refused('data.attributes', 'invalid'));
      await uploadAll();
      await leaveDevice(activitiesTable);
      final activities = ActivitiesRepository(store);

      final kept = (await activities.getById(_itemId))!;
      expect(kept.apiaryId, _id);
      expect(kept.attributes, {'honey_kg': 3});

      await activities.update(
        _itemId,
        type: kept.type,
        occurredAt: kept.occurredAt,
        attributes: kept.attributes,
        journeyId: kept.journeyId,
      );

      final put = (await queued()).single;
      expect(put.op, UpdateType.put);
      expect(put.opData, containsPair('apiary_id', _id));
      expect(put.opData, containsPair('attributes', '{"honey_kg":3}'));
    });

    test('a to-do keeps what the form does not show', () async {
      await db.execute(
        'INSERT INTO $todosTable (id, title, priority, status, updated_at) '
        'VALUES (?, ?, ?, ?, ?)',
        [_itemId, 'Feed', 'high', 'done', '2026-07-14T09:00:00.000Z'],
      );
      answers.add(refused('data.title', 'invalid'));
      await uploadAll();
      await leaveDevice(todosTable);
      final todos = TodosRepository(store);

      expect((await todos.getById(_itemId))!.title, 'Feed');
      await todos.update(_itemId, title: 'Feed them', priority: 'low');

      final put = (await queued()).single;
      expect(put.op, UpdateType.put);
      expect(put.opData, containsPair('title', 'Feed them'));
      expect(put.opData, containsPair('status', 'done'));
    });

    Future<void> journeyRefused() async {
      await db.writeTransaction((tx) async {
        await tx.execute(
          'INSERT INTO $journeysTable (id, name, main_activity_type, status, '
          'updated_at) VALUES (?, ?, ?, ?, ?)',
          [_id, 'Spring', 'harvest', 'open', '2026-07-14T09:00:00.000Z'],
        );
        for (final (item, apiary) in [(_counterId, _id), (_itemId, _itemId)]) {
          await tx.execute(
            'INSERT INTO $journeyPlanItemsTable (id, journey_id, apiary_id) '
            'VALUES (?, ?, ?)',
            [item, _id, apiary],
          );
        }
      });
      answers.add(refused('data.name', 'invalid'));
      await uploadAll();
    }

    test('a journey opens with its held plan, and saving replaces it in one '
        'transaction', () async {
      await journeyRefused();
      await leaveDevice(journeyPlanItemsTable);
      await leaveDevice(journeysTable);
      final journeys = JourneysRepository(store);

      final kept = (await journeys.getById(_id))!;
      expect(kept.name, 'Spring');
      expect(kept.apiaryIds, unorderedEquals([_id, _itemId]));

      await journeys.update(
        _id,
        name: 'Spring',
        mainActivityType: 'harvest',
        apiaryIds: [_itemId],
        defaultAttributes: const {},
      );

      final tx = (await db.getNextCrudTransaction())!;
      expect(tx.crud.map((e) => e.table), [
        journeysTable,
        journeyPlanItemsTable,
      ]);
      expect(tx.crud.map((e) => e.op), everyElement(UpdateType.put));
      expect(tx.crud.last.opData, containsPair('apiary_id', _itemId));
      await tx.complete();
      expect(await db.getNextCrudTransaction(), isNull);
      expect((await repo.watchAll().first).map((o) => o.entityType), [
        journeyEntityType,
      ]);
    });

    Future<List<String>> heldItems() async => [
      for (final o in await repo.watchAll().first)
        if (o.entityType == journeyPlanItemEntityType) o.recordId,
    ];

    Future<void> save(String name, List<String> apiaryIds) =>
        JourneysRepository(store).update(
          _id,
          name: name,
          mainActivityType: 'harvest',
          apiaryIds: apiaryIds,
          defaultAttributes: const {},
        );

    test('saved before the refused rows left the device, the journey goes out '
        'with its whole plan', () async {
      await journeyRefused();

      await save('Summer', [_id, _itemId]);
      answers.add(http.Response('{"results":[]}', 200));
      await uploadAll();

      expect(
        pushed.last.map((o) => o['id']),
        unorderedEquals([_id, _counterId, _itemId]),
      );
      expect(await repo.watchAll().first, isEmpty);
    });

    test('an apiary taken out of the plan before the rows left drops its held '
        'item', () async {
      await journeyRefused();

      await save('Summer', [_itemId]);
      answers.add(http.Response('{"results":[]}', 200));
      await uploadAll();

      final puts = pushed.last.where((o) => o['op'] == 'put');
      expect(puts.map((o) => o['id']), unorderedEquals([_id, _itemId]));
      expect(await repo.watchAll().first, isEmpty);
    });

    /// A journey the server has, with one plan item it then refuses.
    Future<void> itemRefused({String? rename}) async {
      await db.execute(
        'INSERT INTO $journeysTable (id, name, main_activity_type, status, '
        'updated_at) VALUES (?, ?, ?, ?, ?)',
        [_id, 'Spring', 'harvest', 'open', '2026-07-14T09:00:00.000Z'],
      );
      await forgetQueue();
      await db.writeTransaction((tx) async {
        if (rename != null) {
          await tx.execute(
            'UPDATE $journeysTable SET name = ?, updated_at = ? WHERE id = ?',
            [rename, '2026-07-14T10:00:00.000Z', _id],
          );
        }
        await tx.execute(
          'INSERT INTO $journeyPlanItemsTable (id, journey_id, apiary_id) '
          'VALUES (?, ?, ?)',
          [_counterId, _id, _itemId],
        );
      });
      answers.add(
        refused('data.apiary_id', 'not_found', op: rename == null ? 0 : 1),
      );
      await uploadAll();
    }

    for (final rename in [null, 'Summer']) {
      test('on a journey the server has, saving never drops a refused item '
          '(${rename == null ? 'alone' : 'with an edit'})', () async {
        await itemRefused(rename: rename);

        await save('Autumn', [_itemId]);
        answers.add(http.Response('{"results":[]}', 200));
        await uploadAll();

        expect(await heldItems(), [_counterId]);

        // Once its row has left, saving sends the apiary again.
        await leaveDevice(journeyPlanItemsTable);
        await save('Autumn', [_itemId]);
        answers.add(http.Response('{"results":[]}', 200));
        await uploadAll();

        expect(pushed.last.single['data'], containsPair('apiary_id', _itemId));
        expect(await heldItems(), isEmpty);
      });
    }

    test('a journey still on the device shows the held plan items that are '
        'not', () async {
      await journeyRefused();
      await leaveDevice(journeyPlanItemsTable);

      final kept = (await JourneysRepository(store).getById(_id))!;

      expect(kept.apiaryIds, unorderedEquals([_id, _itemId]));
    });
  });

  group('an upload only goes out for the organization the store was opened for '
      '(#1014, FR-TEN-1)', () {
    late _Prefs prefs;
    late Future<void> Function() meanwhile;

    /// A connector over a store opened with what [prefs] holds now.
    BeekeepingitConnector opened() {
      final filledFor = StoreOrganization(prefs);
      return BeekeepingitConnector(
        getAccessToken: () async => 'token',
        hasMembership: () => true,
        checkStore: filledFor.check,
        client: MockClient((request) async {
          final body = jsonDecode(request.body) as Map<String, dynamic>;
          pushed.add((body['ops'] as List).cast<Map<String, dynamic>>());
          await meanwhile();
          return answers.removeAt(0);
        }),
      );
    }

    void answered(String id) =>
        prefs.write(kOrganizationCacheKey, jsonEncode({'id': id}));

    setUp(() async {
      prefs = _Prefs();
      meanwhile = () async {};
      await syncedApiary();
    });

    test('a store opened before the marker uploads once it arrives, and stops '
        'for another organization', () async {
      final connector = opened();
      addTearDown(connector.dispose);
      answered('A');
      await rename('Before the marker');
      answers.add(http.Response('{"results":[]}', 200));
      await connector.uploadData(db);

      prefs.write(kLocalStoreOrgKey, 'A');
      await rename('With the marker');
      answers.add(http.Response('{"results":[]}', 200));
      await connector.uploadData(db);
      expect(pushed, hasLength(2));

      prefs.write(kLocalStoreOrgKey, 'B');
      await rename('Moved');
      await expectLater(
        connector.uploadData(db),
        throwsA(isA<StoreOrganizationChanged>()),
      );
      expect(pushed, hasLength(2));
      expect(await db.getNextCrudTransaction(), isNotNull);
    });

    test(
      'a move while an upload is out writes nothing from its answer',
      () async {
        prefs.write(kLocalStoreOrgKey, 'A');
        answered('A');
        final connector = opened();
        addTearDown(connector.dispose);
        await rename('Serra Norte');
        meanwhile = () async => answered('B');
        answers.add(refused('id', 'not_found'));

        await expectLater(
          connector.uploadData(db),
          throwsA(isA<StoreOrganizationChanged>()),
        );

        expect(await repo.watchAll().first, isEmpty);
        expect(await db.getNextCrudTransaction(), isNotNull);
      },
    );
  });

  test('after a put refused because the id is taken, the record is created '
      'again with a new one', () async {
    await db.writeTransaction((tx) async {
      await tx.execute(
        'INSERT INTO $apiariesTable (id, name, location_lon, location_lat, '
        'updated_at) VALUES (?, ?, ?, ?, ?)',
        [_id, 'Serra', -8.6, 41.1, '2026-07-14T09:00:00.000Z'],
      );
      await tx.execute(
        'INSERT INTO $apiaryCountersTable (id, apiary_id, counter_type, value, '
        'updated_at) VALUES (?, ?, ?, ?, ?)',
        [_counterId, _id, 'hive', 12, '2026-07-14T09:00:00.000Z'],
      );
    });
    answers.add(refused('id', 'not_found'));
    await uploadAll();

    await repo.createAgain(
      (await repo.watchAll().first).singleWhere(
        (o) => o.entityType == apiaryEntityType,
      ),
    );

    final row = (await apiaries()).single;
    expect(row['id'], isNot(_id));
    final queued = (await db.getNextCrudTransaction())!.crud;
    expect(queued.where((e) => e.id == _id).map((e) => e.op), [
      UpdateType.delete,
    ]);
    expect(queued.where((e) => e.id == _counterId), isEmpty);
    expect(queued.last.opData, containsPair('apiary_id', row['id']));
  });
}

const _id = '11111111-1111-4111-8111-111111111111';
const _counterId = '22222222-2222-4222-8222-222222222222';
const _itemId = '33333333-3333-4333-8333-333333333333';

class _Prefs implements LocalPrefs {
  final values = <String, String>{};

  @override
  String? read(String key) => values[key];

  @override
  void write(String key, String value) => values[key] = value;

  @override
  void remove(String key) => values.remove(key);
}

/// A store whose app is closed after the first write of a transaction.
class _ClosedHalfWay extends PowerSyncLocalStore {
  _ClosedHalfWay(this._inner) : super(_inner.database);

  final PowerSyncLocalStore _inner;

  @override
  Future<void> transaction(
    Future<void> Function(LocalWrite write, LocalRead read) body,
  ) => _inner.transaction((write, read) {
    var writes = 0;
    return body((sql, [args = const []]) async {
      if (++writes > 1) throw StateError('closed');
      await write(sql, args);
    }, read);
  });
}
