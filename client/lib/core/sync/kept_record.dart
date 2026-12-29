/// What the needs-fix list keeps of a record the server no longer has, or never
/// had (#990, FR-OF-2, D-12).
library;

import 'dart:convert';

import 'local_store.dart';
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

/// Writes [values] as the row [id] of [table]. REPLACE: the refused row may
/// still be there until the next checkpoint.
Future<void> insertKeptRow(
  LocalWrite write,
  String table,
  String id,
  Map<String, dynamic> values,
) {
  final columns = [
    for (final column in keptColumns(table))
      if (values[column] != null) column,
  ];
  return write(
    'INSERT OR REPLACE INTO $table (id, ${columns.join(', ')}) '
    'VALUES (?${', ?' * columns.length})',
    [id, for (final column in columns) _columnValue(values[column])],
  );
}

/// A kept value as its local column holds it: JSON as text.
Object? _columnValue(Object? value) => switch (value) {
  final Map<Object?, Object?> map => jsonEncode(map),
  final List<Object?> list => jsonEncode(list),
  _ => value,
};

/// Kept values read as the local row [id].
Map<String, Object?> keptRow(String id, Map<String, dynamic> data) => {
  for (final MapEntry(:key, :value) in data.entries) key: _columnValue(value),
  'id': id,
};

/// Whether kept values may be shown in [organizationId]: a new record carries
/// no organization until the server has it.
bool _ofOrganization(Map<String, dynamic> data, String? organizationId) =>
    organizationId == null ||
    data['organization_id'] == null ||
    data['organization_id'] == organizationId;

/// The values of the held refused creates of [entityType] (#1014), by record
/// id. The server never got them, so the local row may be gone.
Future<Map<String, Map<String, dynamic>>> heldCreates(
  LocalRead read,
  String entityType, {
  String? organizationId,
}) async {
  final rows = await read(
    'SELECT payload FROM $rejectedOpsTable WHERE entity_type = ? AND op = ?',
    [entityType, 'put'],
  );
  final held = <String, Map<String, dynamic>>{};
  for (final row in rows) {
    final payload =
        jsonDecode(row['payload'] as String? ?? '{}') as Map<String, dynamic>;
    final id = payload['id'];
    final data = payload['data'];
    if (id is String &&
        data is Map<String, dynamic> &&
        _ofOrganization(data, organizationId)) {
      held[id] = data;
    }
  }
  return held;
}

/// Runs [body] as one local transaction, when the store can.
Future<void> atomically(
  LocalStoreEngine store,
  Future<void> Function(LocalWrite write, LocalRead read) body,
) => store is AtomicLocalStore
    ? store.transaction(body)
    : body(store.execute, store.getAll);

/// Saves an edit of a refused create whose local row is gone, as a new create
/// built on what is held, in one transaction: the check is made again at save
/// time. False when the row is there, or nothing is held: the ordinary update
/// then applies.
Future<bool> saveHeldCreate(
  LocalStoreEngine store, {
  required String entityType,
  required String id,
  required Map<String, dynamic> values,
}) async {
  var saved = false;
  await atomically(store, (write, read) async {
    saved = await insertHeldCreate(
      write,
      read,
      entityType: entityType,
      id: id,
      values: values,
    );
  });
  return saved;
}

/// [saveHeldCreate] inside a transaction the caller holds.
Future<bool> insertHeldCreate(
  LocalWrite write,
  LocalRead read, {
  required String entityType,
  required String id,
  required Map<String, dynamic> values,
}) async {
  final table = keptRecordTables[entityType]!;
  final rows = await read('SELECT id FROM $table WHERE id = ?', [id]);
  if (rows.isNotEmpty) return false;
  final held = (await heldCreates(read, entityType))[id];
  if (held == null) return false;
  await insertKeptRow(write, table, id, {
    ...held,
    ...values,
    'updated_at': DateTime.now().toUtc().toIso8601String(),
  });
  return true;
}
