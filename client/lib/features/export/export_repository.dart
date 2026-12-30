import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/api/api_client.dart';
import '../../core/sync/powersync_service.dart';
import '../../shell/sync_status.dart';
import 'export_file.dart';

/// Reads the organization's data from the server (#69, FR-IE-1, FR-TEN-2).
class ExportRepository {
  ExportRepository(this._api);

  final ApiClient _api;

  static const timeout = Duration(seconds: 60);

  /// All three or a throw. A caller moved to another organization meanwhile
  /// gets the server's 409 `organization.mismatch`.
  Future<ServerExport> fetch(String organizationId) async {
    Future<Uint8List> get(String resource) => _api.getBytes(
      '/$resource/export',
      headers: {'X-Expected-Organization': organizationId},
      timeout: timeout,
    );
    // Activities first: the apiaries and journeys read after them hold all
    // they refer to.
    final activities = await get('activities');
    final [apiaries, journeys] = await Future.wait([
      get('apiaries'),
      get('journeys'),
    ]);
    return ServerExport(
      apiaries: apiaries,
      activities: activities,
      journeys: journeys,
    );
  }
}

final exportRepositoryProvider = Provider<ExportRepository>(
  (ref) => ExportRepository(ref.watch(apiClientProvider)),
);

/// The changes still waiting to be sent, read from the upload queue itself.
final exportUnsentCountProvider = FutureProvider.autoDispose<int>((ref) async {
  ref.watch(syncStatusProvider); // Read again whenever syncing moves.
  final session = await ref.watch(powerSyncProvider.future);
  return (await session.db.getUploadQueueStats()).count;
});
