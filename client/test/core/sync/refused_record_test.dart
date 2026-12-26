import 'dart:convert';
import 'dart:io';

import 'package:beekeepingit_client/core/sync/local_store.dart';
import 'package:beekeepingit_client/core/sync/powersync_connector.dart';
import 'package:beekeepingit_client/core/sync/powersync_local_store.dart';
import 'package:beekeepingit_client/core/sync/powersync_schema.dart';
import 'package:beekeepingit_client/features/sync/sync_rejected_repository.dart';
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
}

const _id = '11111111-1111-4111-8111-111111111111';
const _counterId = '22222222-2222-4222-8222-222222222222';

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
