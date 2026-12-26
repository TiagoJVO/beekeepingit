import 'dart:convert';
import 'dart:io';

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

  group('create again, offline', () {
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
