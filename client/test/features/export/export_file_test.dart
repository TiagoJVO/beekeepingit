import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:beekeepingit_client/features/export/export_csv.dart';
import 'package:beekeepingit_client/features/export/export_file.dart';
import 'package:flutter_test/flutter_test.dart';

import 'export_fixtures.dart';

/// A CSV reader of the test's own: every row, every cell.
List<List<String>> parseCsv(String text, String delimiter) {
  final rows = <List<String>>[];
  var row = <String>[];
  final cell = StringBuffer();
  var quoted = false;
  for (var i = 0; i < text.length; i++) {
    final c = text[i];
    if (quoted) {
      if (c != '"') {
        cell.write(c);
      } else if (i + 1 < text.length && text[i + 1] == '"') {
        cell.write('"');
        i++;
      } else {
        quoted = false;
      }
    } else if (c == '"') {
      quoted = true;
    } else if (c == delimiter) {
      row.add(cell.toString());
      cell.clear();
    } else if (text.startsWith('\r\n', i)) {
      rows.add(row..add(cell.toString()));
      row = [];
      cell.clear();
      i++;
    } else {
      cell.write(c);
    }
  }
  return rows..add(row..add(cell.toString()));
}

/// The documented way back: one leading quote comes off.
String unguard(String cell) => cell.startsWith("'") ? cell.substring(1) : cell;

final _data = ServerExport(
  apiaries: Uint8List.fromList(utf8.encode(apiariesBody)),
  activities: Uint8List.fromList(utf8.encode(activitiesBody)),
  journeys: Uint8List.fromList(utf8.encode(journeysBody)),
);

ExportFile _build(ExportFormat format, {bool portuguese = false}) =>
    buildExport(
      format: format,
      data: _data,
      organization: organization,
      portuguese: portuguese,
      now: DateTime(2026, 3, 5, 23, 30),
    );

Map<String, List<int>> _unzip(ExportFile file) => {
  for (final f in ZipDecoder().decodeBytes(file.bytes)) f.name: f.content,
};

/// The rows of one table as header → cell.
List<Map<String, String>> _table(
  Map<String, List<int>> files,
  String name, {
  String delimiter = ',',
}) {
  final bytes = files[name]!;
  expect(bytes.take(3), [0xEF, 0xBB, 0xBF], reason: '$name has no BOM');
  final rows = parseCsv(utf8.decode(bytes.sublist(3)), delimiter);
  return [for (final row in rows.skip(1)) Map.fromIterables(rows.first, row)];
}

void main() {
  test('the CSV writer: raw bytes, both languages', () {
    final rows = [
      <Object?>[-8.6, 'a;b', 'c,d', null, 'x\ny'],
      <Object?>[3, '=1+1', "'q", '"', 'r\r'],
    ];
    String written(bool portuguese) {
      final bytes = csvBytes(
        ['a', 'b', 'c', 'd', 'e'],
        rows,
        portuguese: portuguese,
      );
      expect(bytes.take(3), [0xEF, 0xBB, 0xBF]);
      return utf8.decode(bytes.sublist(3));
    }

    expect(
      written(false),
      'a,b,c,d,e\r\n'
      '-8.6,a;b,"c,d",,"x\ny"\r\n'
      "3,'=1+1,''q,\"\"\"\",\"r\r\"",
    );
    expect(
      written(true),
      'a;b;c;d;e\r\n'
      '-8,6;"a;b";c,d;;"x\ny"\r\n'
      "3;'=1+1;''q;\"\"\"\";\"r\r\"",
    );
  });

  test('every formula start is guarded, and comes back', () {
    for (final text in ['=a', '+a', '-a', '@a', '\ta', '\ra', "'a"]) {
      final bytes = csvBytes(
        ['h'],
        [
          [text],
        ],
        portuguese: false,
      );
      final cell = parseCsv(utf8.decode(bytes.sublist(3)), ',')[1].single;
      expect(cell, "'$text");
      expect(unguard(cell), text);
    }
  });

  test('the zip is named after the day and holds the chosen format', () {
    final csv = _build(ExportFormat.csv);
    expect(csv.name, 'beekeepingit-export-2026-03-05.zip');
    expect(
      _unzip(csv).keys,
      unorderedEquals([
        'organization.csv',
        'apiaries.csv',
        'activities.csv',
        'journeys.csv',
        'stock_declarations.csv',
      ]),
    );
    expect(
      _unzip(_build(ExportFormat.json)).keys,
      unorderedEquals([
        'organization.json',
        'apiaries.json',
        'activities.json',
        'journeys.json',
      ]),
    );
  });

  test('JSON holds the bytes of the server untouched', () {
    final files = _unzip(_build(ExportFormat.json, portuguese: true));
    expect(files['apiaries.json'], _data.apiaries);
    expect(files['activities.json'], _data.activities);
    expect(files['journeys.json'], _data.journeys);
    expect(jsonDecode(utf8.decode(files['organization.json']!)), {
      'format_version': 1,
      'name': '=Melargil, Lda',
      'registration_number': 'PT-1',
    });
  });

  for (final portuguese in [false, true]) {
    test('CSV gives back every value (${portuguese ? 'PT' : 'EN'})', () {
      final delimiter = portuguese ? ';' : ',';
      final point = portuguese ? ',' : '.';
      final files = _unzip(_build(ExportFormat.csv, portuguese: portuguese));
      List<Map<String, String>> table(String name) =>
          _table(files, '$name.csv', delimiter: delimiter);

      final org = table('organization').single;
      expect(unguard(org['name']!), organization.name);
      expect(org['registration_number'], 'PT-1');

      final apiaries = table('apiaries');
      expect(apiaries, hasLength(2));
      expect(apiaries[0]['name'], oddText);
      expect(unguard(apiaries[0]['notes']!), "'quoted");
      expect(apiaries[0]['latitude'], '41${point}125');
      expect(apiaries[0]['longitude'], '-8${point}6');
      expect(apiaries[0]['hive'], '3');
      expect(apiaries[0]['super'], '0');
      expect(apiaries[0]['swarm'], '');
      expect(jsonDecode(apiaries[0]['counters']!), {'hive': 3, 'super': 0});
      expect(apiaries[0]['registration_number'], '');
      expect(apiaries[0]['registration_number_in_use'], 'PT-1');
      expect(apiaries[1]['registration_number_in_use'], 'PT-2');
      expect(unguard(apiaries[1]['name']!), '+Gone');
      expect(apiaries[1]['deleted_at'], '2026-07-16T10:00:00Z');

      final activities = table('activities');
      expect(activities, hasLength(2));
      expect(activities[0]['lot_batch'], 'L-2026/07;A');
      expect(activities[0]['honey_supers'], '4');
      expect(activities[0]['honey_kg'], '12${point}5');
      expect(unguard(activities[0]['notes']!), '-note');
      expect(activities[0]['apiary_name'], oddText);
      expect(unguard(activities[0]['journey_name']!), '\tTabbed');
      expect(activities[1]['journey_name'], '');
      expect(jsonDecode(activities[1]['attributes']!), {
        'old_key': [1.5, null],
      });

      final journeys = table('journeys');
      expect(jsonDecode(journeys.single['apiary_ids']!), ['a1']);
      expect(jsonDecode(journeys.single['default_attributes']!), {
        'honey_kg': 1.5,
      });

      final declarations = table('stock_declarations');
      expect(unguard(declarations.single['notes']!), '@memo');
      expect(declarations.single['total_hive_count'], '3');
      expect(jsonDecode(declarations.single['breakdown']!), [
        {'apiary_id': 'a1', 'hive_count': 3},
      ]);

      // Everything an activity refers to is in the export.
      for (final a in activities) {
        expect(apiaries.map((x) => x['id']), contains(a['apiary_id']));
        if (a['journey_id']!.isNotEmpty) {
          expect(journeys.map((x) => x['id']), contains(a['journey_id']));
        }
      }
    });
  }

  test('a body that is not an export gives no file', () {
    for (final body in ['<html>sign in</html>', '{}', '{"format_version":2}']) {
      final data = ServerExport(
        apiaries: Uint8List.fromList(utf8.encode(body)),
        activities: _data.activities,
        journeys: _data.journeys,
      );
      for (final format in ExportFormat.values) {
        expect(
          () => buildExport(
            format: format,
            data: data,
            organization: organization,
            portuguese: false,
            now: DateTime(2026),
          ),
          throwsFormatException,
        );
      }
    }
  });
}
