/// Puts the organization's export into one zip (#69, #294, FR-IE-1).
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';

import '../activities/activity_attributes.dart';
import '../apiaries/counter_types.dart';
import '../organization/organization_repository.dart';
import '../organization/registration_number.dart';
import 'export_csv.dart';

enum ExportFormat { csv, json }

/// The bodies of the three `GET /v1/*/export` answers, as they arrived.
class ServerExport {
  const ServerExport({
    required this.apiaries,
    required this.activities,
    required this.journeys,
  });

  final Uint8List apiaries;
  final Uint8List activities;
  final Uint8List journeys;
}

class ExportFile {
  const ExportFile({required this.name, required this.bytes});

  final String name;
  final Uint8List bytes;
}

typedef _Record = Map<String, dynamic>;

/// The records of [list] in a body of format 1, or a [FormatException]: a page
/// that answers 200 in the server's place must not end up in the file.
List<_Record> _records(Object? body, String list) {
  if (body case {'format_version': 1}) {
    final records = (body as _Record)[list];
    if (records is List && records.every((r) => r is _Record)) {
      return records.cast<_Record>();
    }
  }
  throw FormatException('not an export of $list');
}

/// Throws a [FormatException] when a body is not an export.
ExportFile buildExport({
  required ExportFormat format,
  required ServerExport data,
  required Organization organization,
  required bool portuguese,
  required DateTime now,
}) {
  Object? decode(Uint8List bytes) => jsonDecode(utf8.decode(bytes));
  final apiariesBody = decode(data.apiaries);
  final apiaries = _records(apiariesBody, 'apiaries');
  final declarations = _records(apiariesBody, 'stock_declarations');
  final activities = _records(decode(data.activities), 'activities');
  final journeys = _records(decode(data.journeys), 'journeys');

  final files = switch (format) {
    ExportFormat.json => {
      'organization.json': utf8.encode(
        jsonEncode({
          'format_version': 1,
          'name': organization.name,
          'registration_number': organization.registrationNumber,
        }),
      ),
      'apiaries.json': data.apiaries,
      'activities.json': data.activities,
      'journeys.json': data.journeys,
    },
    ExportFormat.csv => {
      'organization.csv': csvBytes(
        ['name', 'registration_number'],
        [
          [organization.name, organization.registrationNumber],
        ],
        portuguese: portuguese,
      ),
      'apiaries.csv': _apiariesCsv(apiaries, organization, portuguese),
      'activities.csv': _activitiesCsv(
        activities,
        apiaries,
        journeys,
        portuguese,
      ),
      'journeys.csv': _plainCsv(journeys, const [
        'id',
        'name',
        'main_activity_type',
        'status',
        'default_attributes',
        'apiary_ids',
        'created_at',
        'updated_at',
        'deleted_at',
      ], portuguese),
      'stock_declarations.csv': _plainCsv(declarations, const [
        'id',
        'registration_number',
        'declared_on',
        'total_hive_count',
        'breakdown',
        'notes',
        'created_at',
        'updated_at',
      ], portuguese),
    },
  };

  final archive = Archive();
  for (final MapEntry(key: name, value: bytes) in files.entries) {
    archive.addFile(ArchiveFile.bytes(name, bytes));
  }
  String two(int n) => '$n'.padLeft(2, '0');
  return ExportFile(
    name:
        'beekeepingit-export-${now.year}-${two(now.month)}-${two(now.day)}.zip',
    bytes: ZipEncoder().encodeBytes(archive),
  );
}

/// A table whose columns are the record's own fields.
Uint8List _plainCsv(
  List<_Record> records,
  List<String> columns,
  bool portuguese,
) => csvBytes(columns, [
  for (final r in records) [for (final column in columns) r[column]],
], portuguese: portuguese);

Uint8List _apiariesCsv(
  List<_Record> apiaries,
  Organization organization,
  bool portuguese,
) => csvBytes(
  [
    'id',
    'name',
    'latitude',
    'longitude',
    'place_label',
    'notes',
    'registration_number',
    'registration_number_in_use',
    ...knownCounterTypes,
    'counters',
    'created_at',
    'updated_at',
    'deleted_at',
  ],
  [
    for (final a in apiaries)
      [
        a['id'],
        a['name'],
        // GeoJSON order: longitude first.
        (a['location'] as _Record?)?['coordinates']?[1],
        (a['location'] as _Record?)?['coordinates']?[0],
        a['place_label'],
        a['notes'],
        a['registration_number'],
        effectiveRegistrationNumber(
          apiaryOverride: a['registration_number'] as String?,
          organizationDefault: organization.registrationNumber,
        ),
        for (final type in knownCounterTypes)
          (a['counters'] as _Record?)?[type],
        a['counters'],
        a['created_at'],
        a['updated_at'],
        a['deleted_at'],
      ],
  ],
  portuguese: portuguese,
);

Uint8List _activitiesCsv(
  List<_Record> activities,
  List<_Record> apiaries,
  List<_Record> journeys,
  bool portuguese,
) {
  final apiaryNames = {for (final a in apiaries) a['id']: a['name']};
  final journeyNames = {for (final j in journeys) j['id']: j['name']};
  return csvBytes(
    [
      'id',
      'apiary_id',
      'apiary_name',
      'journey_id',
      'journey_name',
      'type',
      'occurred_at',
      ...knownActivityAttributeKeys,
      'attributes',
      'created_at',
      'updated_at',
    ],
    [
      for (final a in activities)
        [
          a['id'],
          a['apiary_id'],
          apiaryNames[a['apiary_id']],
          a['journey_id'],
          journeyNames[a['journey_id']],
          a['type'],
          a['occurred_at'],
          for (final key in knownActivityAttributeKeys)
            (a['attributes'] as _Record?)?[key],
          a['attributes'],
          a['created_at'],
          a['updated_at'],
        ],
    ],
    portuguese: portuguese,
  );
}
