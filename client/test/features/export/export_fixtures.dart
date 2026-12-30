import 'dart:convert';

import 'package:beekeepingit_client/features/organization/organization_repository.dart';

const oddText = 'Serra d\'Água "Norte"; =1,5\nsegunda\r\nterceira\rquarta 🐝';

final organization = Organization(
  id: 'org-1',
  name: '=Melargil, Lda',
  address: 'not exported',
  registrationNumber: 'PT-1',
  createdBy: 'u1',
  role: 'user',
  createdAt: DateTime.utc(2026),
  updatedAt: DateTime.utc(2026),
);

const _at = '2026-07-16T10:00:00Z';

Map<String, dynamic> _apiary(
  String id,
  String name, {
  String? notes,
  String? number,
  Map<String, int> counters = const {},
  String? deletedAt,
}) => {
  'id': id,
  'name': name,
  'location': {
    'type': 'Point',
    'coordinates': [-8.6, 41.125],
  },
  'place_label': null,
  'notes': notes,
  'registration_number': number,
  'counters': counters,
  'created_at': _at,
  'updated_at': _at,
  'deleted_at': deletedAt,
};

Map<String, dynamic> _activity(
  String id,
  String apiary,
  String? journey,
  String type,
  Map<String, dynamic> attributes,
) => {
  'id': id,
  'apiary_id': apiary,
  'journey_id': journey,
  'type': type,
  'occurred_at': '2026-07-16',
  'attributes': attributes,
  'created_at': _at,
  'updated_at': _at,
};

final apiariesBody = jsonEncode({
  'format_version': 1,
  'apiaries': [
    _apiary(
      'a1',
      oddText,
      notes: "'quoted",
      number: '',
      counters: {'hive': 3, 'super': 0},
    ),
    _apiary('a2', '+Gone', number: 'PT-2', deletedAt: _at),
  ],
  'stock_declarations': [
    {
      'id': 's1',
      'registration_number': 'PT-1',
      'declared_on': '2026-09-12',
      'total_hive_count': 3,
      'breakdown': [
        {'apiary_id': 'a1', 'hive_count': 3},
      ],
      'notes': '@memo',
      'created_at': _at,
      'updated_at': _at,
    },
  ],
});

final activitiesBody = jsonEncode({
  'format_version': 1,
  'activities': [
    _activity('c1', 'a1', 'j1', 'harvest', {
      'honey_supers': 4,
      'honey_kg': 12.5,
      'lot_batch': 'L-2026/07;A',
      'notes': '-note',
    }),
    _activity('c2', 'a2', null, 'generic', {
      'old_key': [1.5, null],
    }),
  ],
});

final journeysBody = jsonEncode({
  'format_version': 1,
  'journeys': [
    {
      'id': 'j1',
      'name': '\tTabbed',
      'main_activity_type': 'harvest',
      'status': 'open',
      'default_attributes': {'honey_kg': 1.5},
      'apiary_ids': ['a1'],
      'created_at': _at,
      'updated_at': _at,
      'deleted_at': null,
    },
  ],
});
