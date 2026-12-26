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

/// Whether this field issue says the record itself is not there to edit.
bool isRecordGone(String field, String code) =>
    field == 'id' && (code == 'not_found' || code == 'deleted');

/// The local columns of [table], `id` aside.
Iterable<String> keptColumns(String table) => appSchema.tables
    .firstWhere((t) => t.name == table)
    .columns
    .map((c) => c.name);
