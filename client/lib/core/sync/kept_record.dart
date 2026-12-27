/// What the needs-fix list keeps of a record the server no longer has, or never
/// had (#990, FR-OF-2, D-12).
library;

import 'powersync_schema.dart';

/// The table of each entity type whose record can be kept and created again.
const keptRecordTables = <String, String>{
  apiaryEntityType: apiariesTable,
  stockDeclarationEntityType: stockDeclarationsTable,
  activityEntityType: activitiesTable,
  journeyEntityType: journeysTable,
  todoEntityType: todosTable,
};

/// The payload key marking a dead-letter entry that holds the whole record.
const wholeRecordKey = 'whole_record';

/// The payload key of a kept apiary's counters, stored apart from its row:
/// `[{id, counter_type, value}]`.
const keptCountersKey = 'counters';

/// The columns that say which record an entry is about, or when: nothing a
/// person typed.
Set<String> identityColumns(String entityType) => {
  'created_at',
  'updated_at',
  'organization_id',
  if (entityType == apiaryCounterEntityType) ...['apiary_id', 'counter_type'],
};

/// Whether this field issue says the record itself is not there to edit.
bool isRecordGone(String field, String code) =>
    field == 'id' && (code == 'not_found' || code == 'deleted');

/// The local columns of [table], `id` aside.
Iterable<String> keptColumns(String table) => appSchema.tables
    .firstWhere((t) => t.name == table)
    .columns
    .map((c) => c.name);
