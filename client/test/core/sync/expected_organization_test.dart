import 'dart:convert';
import 'dart:io';

import 'package:beekeepingit_client/core/sync/local_store_owner.dart';
import 'package:beekeepingit_client/core/sync/powersync_connector.dart';
import 'package:beekeepingit_client/core/sync/powersync_schema.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:powersync/powersync.dart';

/// An upload names the organization the local store belongs to, so the server
/// can refuse changes made for another one (#1124, FR-TEN-2, FR-OF-1), on a
/// real [PowerSyncDatabase] that never connects.
const _apiaryId = '22222222-2222-4222-8222-222222222222';
const _activityId = '33333333-3333-4333-8333-333333333333';

void main() {
  late Directory dir;
  late PowerSyncDatabase db;
  late List<http.Request> requests;
  late http.Response answer;
  // Taken first, one by request; then [answer].
  late List<http.Response> answers;
  late int mismatches;
  String? organization;
  Object? storeError;

  BeekeepingitConnector connector() => BeekeepingitConnector(
    getAccessToken: () async => 'token',
    hasMembership: () => true,
    sessionOrganization: () => organization,
    onOrganizationMismatch: () => mismatches++,
    checkStore: () {
      if (storeError case final error?) throw error;
    },
    client: MockClient((request) async {
      requests.add(request);
      return answers.isEmpty ? answer : answers.removeAt(0);
    }),
  );

  setUp(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    dir = await Directory.systemTemp.createTemp('beekeepingit-expected');
    db = PowerSyncDatabase(
      schema: appSchema,
      path: '${dir.path}${Platform.pathSeparator}test.db',
    );
    await db.initialize();
    requests = [];
    answers = [];
    answer = http.Response('{"results":[]}', 200);
    mismatches = 0;
    organization = 'org-a';
    storeError = null;
    await db.execute(
      'INSERT INTO $todosTable (id, title, priority, status, updated_at) '
      'VALUES (?, ?, ?, ?, ?)',
      [
        '11111111-1111-4111-8111-111111111111',
        'queued offline',
        'low',
        'open',
        '2026-07-14T09:00:00.000Z',
      ],
    );
  });

  tearDown(() async {
    await db.close();
    try {
      dir.deleteSync(recursive: true);
    } on FileSystemException {
      // Windows can hold the SQLite handle a moment longer.
    }
  });

  Future<int> queued() async =>
      (await db.getNextCrudTransaction())?.crud.length ?? 0;

  Future<int> refused() async =>
      (await db.getAll('SELECT id FROM $rejectedOpsTable')).length;

  test('the upload names the organization of the session', () async {
    await connector().uploadData(db);

    expect(requests.single.headers['X-Expected-Organization'], 'org-a');
    expect(await queued(), 0);
  });

  test('with no organization known yet it names none', () async {
    organization = null;

    await connector().uploadData(db);

    expect(
      requests.single.headers.keys,
      isNot(contains('X-Expected-Organization')),
    );
  });

  test('a 409 organization.mismatch keeps the change and asks for the '
      'organization', () async {
    answer = http.Response('{"code":"organization.mismatch"}', 409);

    await expectLater(
      connector().uploadData(db),
      throwsA(isA<http.ClientException>()),
    );

    expect(await queued(), 1);
    expect(await refused(), 0);
    expect(mismatches, 1);
  });

  for (final (status, code) in [
    (403, 'auth.forbidden'),
    (409, 'resource.conflict'),
  ]) {
    test('a $status $code keeps the change and does not ask', () async {
      answer = http.Response('{"code":"$code"}', status);

      await expectLater(connector().uploadData(db), throwsException);

      expect(await queued(), 1);
      expect(mismatches, 0);
    });
  }

  test('a store of another organization sends nothing and asks', () async {
    storeError = const StoreOrganizationChanged();

    await expectLater(
      connector().uploadData(db),
      throwsA(isA<StoreOrganizationChanged>()),
    );

    expect(requests, isEmpty);
    expect(mismatches, 1);
  });

  group('an upload that spans services, sent in rounds', () {
    setUp(() async {
      var queuedTx = await db.getNextCrudTransaction();
      while (queuedTx != null) {
        await queuedTx.complete();
        queuedTx = await db.getNextCrudTransaction();
      }
      await db.writeTransaction((tx) async {
        await tx.execute(
          'INSERT INTO $apiariesTable (id, name, location_lon, location_lat, '
          'updated_at) VALUES (?, ?, ?, ?, ?)',
          [_apiaryId, 'Serra', -8.6, 41.1, '2026-07-14T09:00:00.000Z'],
        );
        await tx.execute(
          'INSERT INTO $activitiesTable (id, apiary_id, type, occurred_at, '
          'updated_at) VALUES (?, ?, ?, ?, ?)',
          [
            _activityId,
            _apiaryId,
            'generic',
            '2026-07-14',
            '2026-07-14T09:00:00.000Z',
          ],
        );
      });
    });

    http.Response refusedActivity() => http.Response(
      jsonEncode({
        'code': 'validation.failed',
        'errors': [
          {'field': 'ops[1].data.type', 'code': 'invalid'},
        ],
      }),
      422,
    );

    test('every round names the organization', () async {
      answers = [refusedActivity(), http.Response('{"results":[]}', 200)];

      await connector().uploadData(db);

      expect(
        [for (final r in requests) r.headers['X-Expected-Organization']],
        ['org-a', 'org-a'],
      );
      expect(await queued(), 0);
      expect(await refused(), 1);
    });

    test(
      'a 409 in a later round writes nothing and keeps everything',
      () async {
        answers = [
          refusedActivity(),
          http.Response('{"code":"organization.mismatch"}', 409),
        ];

        await expectLater(
          connector().uploadData(db),
          throwsA(isA<http.ClientException>()),
        );

        expect(requests, hasLength(2));
        expect(await queued(), 2);
        expect(await refused(), 0);
        expect(mismatches, 1);
      },
    );
  });

  group('the sync token', () {
    String tokenFor(String organizationId) {
      String segment(Object o) =>
          base64Url.encode(utf8.encode(jsonEncode(o))).replaceAll('=', '');
      return '${segment({'alg': 'none'})}.'
          '${segment({'organization_id': organizationId})}.sig';
    }

    void issue(String token) =>
        answer = http.Response(jsonEncode({'token': token}), 200);

    test('for the organization of the store is used', () async {
      issue(tokenFor('org-a'));

      expect(await connector().fetchCredentials(), isNotNull);
      expect(mismatches, 0);
    });

    for (final (which, token) in [
      ('another organization', tokenFor('org-b')),
      ('no readable organization', 'opaque'),
    ]) {
      test('for $which is not used, and asks', () async {
        issue(token);

        expect(await connector().fetchCredentials(), isNull);
        expect(mismatches, 1);
      });
    }

    test('is used while the store has no organization yet', () async {
      organization = null;
      issue(tokenFor('org-b'));

      expect(await connector().fetchCredentials(), isNotNull);
      expect(mismatches, 0);
    });
  });
}
