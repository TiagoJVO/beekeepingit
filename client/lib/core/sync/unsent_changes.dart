import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'local_store.dart';
import 'powersync_schema.dart';
import 'powersync_service.dart';

/// What exists on this device only: queued for upload, or refused by the server.
class UnsentChanges {
  const UnsentChanges({this.queued = 0, this.refused = 0});

  final int queued;
  final int refused;

  int get total => queued + refused;

  @override
  bool operator ==(Object other) =>
      other is UnsentChanges &&
      other.queued == queued &&
      other.refused == refused;

  @override
  int get hashCode => Object.hash(queued, refused);
}

/// Read from the upload queue and the refused list themselves. Throws when the
/// store cannot be read: that is not the same as nothing unsent.
Future<UnsentChanges> readUnsentChanges(LocalStoreEngine store) async {
  Future<int> count(String table) async {
    final row = await store.getOptional('SELECT count(*) AS n FROM $table');
    return row!['n']! as int;
  }

  return UnsentChanges(
    queued: await count('ps_crud'),
    refused: await count(rejectedOpsTable),
  );
}

/// A store that hangs neither opens nor fails.
const _readTimeout = Duration(seconds: 10);

/// Reads [readUnsentChanges] now, from the open store.
final unsentChangesReaderProvider = Provider<Future<UnsentChanges> Function()>(
  (ref) =>
      () => ref
          .read(localStoreProvider.future)
          .then(readUnsentChanges)
          .timeout(_readTimeout),
);
