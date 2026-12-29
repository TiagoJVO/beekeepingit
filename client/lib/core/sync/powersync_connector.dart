import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:meta/meta.dart';
import 'package:powersync/powersync.dart';
import 'package:uuid/uuid.dart';

import '../config/app_config.dart';
import '../diagnostics/log.dart';
import '../validation/sync_op_validator.dart';
import 'kept_record.dart';
import 'local_store.dart';
import 'local_store_owner.dart';
import 'lww_delete.dart';
import 'powersync_local_store.dart';
import 'powersync_schema.dart';
import 'sync_events.dart';
import 'sync_op_draft.dart';

/// Names the organization an upload was made for (sync.openapi.yaml, #1124).
const expectedOrganizationHeader = 'X-Expected-Organization';

/// Bridges PowerSync to the BeekeepingIT backend (walking-skeleton.md §4.4):
///   - fetchCredentials → GET /v1/sync/token (the short-TTL sync token).
///   - uploadData       → POST /v1/sync/batch (the single write-back seam).
/// Both authenticate with the caller's OIDC access token.
class BeekeepingitConnector extends PowerSyncBackendConnector {
  BeekeepingitConnector({
    required this.getAccessToken,
    required this.hasMembership,
    this.checkStore,
    this.sessionOrganization,
    this.onOrganizationMismatch,
    http.Client? client,
  }) : _http = client ?? http.Client();

  final Future<String?> Function() getAccessToken;

  /// Whether the caller currently has an active organization membership
  /// (`hasOrganizationProvider`, i.e. `GET /v1/organizations/me` resolved to an
  /// org) — the precondition [fetchCredentials] refuses to issue a request
  /// without (#622; see its doc for why).
  ///
  /// **Synchronous by design.** Adding an `await` to the credential path would
  /// widen the window PowerSync spends holding a half-started connection, for
  /// an answer that is already resolved state on the client. It is a closure
  /// rather than a bool so it reads the *current* value at each credential
  /// fetch — a membership gained mid-session must take effect without
  /// rebuilding the connector.
  final bool Function() hasMembership;

  /// Throws when the store is no longer of the organization it was opened for
  /// (#1014). Asked before each upload and before its result is written: the
  /// upload then stays queued and nothing changes on the device.
  final void Function()? checkStore;

  /// The organization the local store was opened for, or null while unknown.
  /// Uploads name it, and a sync token for another one is not used (#1124).
  final String? Function()? sessionOrganization;

  /// Called when the store, the server or a sync token says the organization is
  /// another one than the store's.
  final void Function()? onOrganizationMismatch;
  final http.Client _http;
  static const _uuid = Uuid();

  /// Emits one event per op the server reports as `superseded` (sync.md
  /// §4.2/§8 — this offline edit lost a last-write-wins conflict). The shell
  /// listens to this to show a non-blocking "your change was overwritten"
  /// notification (#58's AC); nothing here decides *how* it's surfaced.
  final _superseded = StreamController<SupersededChange>.broadcast();
  Stream<SupersededChange> get supersededChanges => _superseded.stream;

  /// Emits one event per op in a push the server **permanently rejected** (a
  /// validation-class `4xx`; sync.md §8's `rejected` state, D-12). The op is
  /// also retained in the local `sync_rejected_ops` dead-letter
  /// (powersync_schema.dart) so it's recoverable — this stream is only the
  /// *notification* the shell (EPIC-06 #7) turns into a "needs fixing" notice.
  final _rejected = StreamController<RejectedChange>.broadcast();
  Stream<RejectedChange> get rejectedChanges => _rejected.stream;

  /// Legacy per-delete-op device timestamps — the pre-#276 in-memory fallback
  /// (see [lwwTimestampFor]'s doc), now reached only when an op carries no
  /// *usable* durable metadata: a delete queued by an app version predating
  /// #276 and still in the queue after the upgrade, or (defensively) a
  /// metadata value that failed validation. Kept captured-once-per-op and
  /// cleared as that op leaves the queue ([_clearResolved]/[_retainRejected])
  /// so it never outlives its op.
  ///
  /// **Removable** once no pre-#276 client can still have a delete queued —
  /// i.e. one release cycle after this ships, since PowerSync drains the queue
  /// on the first successful upload after the upgrade. Until then it is the
  /// only thing standing between such an op and a `null` comparator.
  final _deleteTimestamps = <String, String>{};

  void dispose() {
    _superseded.close();
    _rejected.close();
    _http.close();
  }

  /// Mints the short-TTL PowerSync token, or returns `null` to stay
  /// disconnected — the same "no credentials, no connection, no request"
  /// contract for both of its preconditions:
  ///
  /// - **no session** — logged out; there is no access token to authenticate
  ///   with in the first place;
  /// - **no membership** (#622, FR-OF-3, FR-ONB-2/D-3) — the sync token is
  ///   **org-scoped**, so `GET /v1/sync/token` answers a caller with no
  ///   organization `403` *by construction*. The request cannot succeed, so it
  ///   is not worth sending: issuing it anyway made PowerSync's `connect()` and
  ///   its internal retry loop fire ~8 consecutive 403s — a console error each
  ///   — at every user sitting on the create-organization step of onboarding.
  ///   [hasMembership] is checked BEFORE the token fetch for the same reason
  ///   the parity check in [uploadData] runs before its own: the cheapest place
  ///   to stop a doomed request is before any of its work starts.
  ///
  /// Neither is an error: the connector is re-asked for credentials on the next
  /// connect attempt, and `powersync_service.dart` re-arms the gate the moment
  /// a membership arrives, so sync starts without a reload.
  ///
  /// **[uploadData] is deliberately NOT gated the same way** — the asymmetry is
  /// the point. Declining here costs nothing (a connection that could not
  /// authenticate is simply not opened), whereas declining an upload would have
  /// to decide what happens to writes the beekeeper already made offline. A
  /// `403` there classifies as `retry`, so the batch stays queued and is pushed
  /// once membership is (re-)established — never dropped, never dead-lettered
  /// (FR-OF-2, D-12).
  @override
  Future<PowerSyncCredentials?> fetchCredentials() async {
    if (!hasMembership()) return null; // no org yet → stay disconnected
    final token = await getAccessToken();
    if (token == null) return null; // logged out → stay disconnected

    final resp = await _http.get(
      Uri.parse(AppConfig.syncTokenUrl),
      headers: {'Authorization': 'Bearer $token', 'Accept': 'application/json'},
    );
    if (resp.statusCode != 200) {
      throw http.ClientException(
        'sync token request failed: ${resp.statusCode}',
      );
    }
    final json = jsonDecode(resp.body) as Map<String, dynamic>;
    final syncToken = json['token'] as String;
    final organization = sessionOrganization?.call();
    if (organization != null &&
        syncTokenOrganization(syncToken) != organization) {
      // Another organization's records must not fill this store (#1124).
      onOrganizationMismatch?.call();
      return null;
    }
    return PowerSyncCredentials(
      endpoint: AppConfig.powerSyncUrl,
      token: syncToken,
    );
  }

  @override
  Future<void> uploadData(PowerSyncDatabase database) async {
    // Read once, so the header and the checks are about one organization.
    final organization = sessionOrganization?.call();
    final tx = await database.getNextCrudTransaction();
    if (tx == null) return;
    _checkStore();

    final ops = <Map<String, dynamic>>[
      for (final e in tx.crud) await _toOp(database, e),
    ];
    await _completeRefusedCreates(PowerSyncLocalStore(database), ops);
    await _addHeldChildren(PowerSyncLocalStore(database), ops);

    // No client builds such a transaction today (D-12); one that does must not
    // hold back, or overwrite, what another service accepts (#1014).
    if (ops.map(_serviceFor).toSet().length > 1) {
      await _uploadInRounds(
        ops,
        PowerSyncLocalStore(database),
        () => tx.complete(),
        organization,
      );
      return;
    }

    // Validation parity (FR-OF-2, D-12, sync.md §9): re-check the queued edits
    // against the shared description of the server's own rules BEFORE spending
    // a push on them. Deliberately runs before the token fetch and before any
    // HTTP — it needs no network, so a problem is caught with the device
    // offline rather than coming back as a post-hoc rejection.
    final parityErrors = validateSyncOps(ops);
    if (parityErrors.isNotEmpty) {
      _checkStore();
      await handleLocalValidationFailure(
        ops: ops,
        errors: parityErrors,
        store: PowerSyncLocalStore(database),
        complete: () => tx.complete(),
      );
      return;
    }

    final resp = await _push(ops, organization);
    if (resp == null) return; // will retry once authenticated
    _checkStore();

    await handleUploadResponse(
      status: resp.statusCode,
      body: resp.body,
      ops: ops,
      store: PowerSyncLocalStore(database),
      complete: () => tx.complete(),
    );
  }

  void _checkStore() {
    try {
      checkStore?.call();
    } on StoreOrganizationChanged {
      onOrganizationMismatch?.call();
      rethrow;
    }
  }

  /// Posts [ops], or null while there is no session. Throws, keeping the upload
  /// queued, when the server says they were made for another organization.
  Future<http.Response?> _push(
    List<Map<String, dynamic>> ops,
    String? organization,
  ) async {
    final token = await getAccessToken();
    if (token == null) return null;
    _checkStore();
    final response = await _http.post(
      Uri.parse(AppConfig.syncBatchUrl),
      headers: {
        'Authorization': 'Bearer $token',
        'Content-Type': 'application/json',
        expectedOrganizationHeader: ?organization,
      },
      body: jsonEncode({'ops': ops}),
    );
    if (_isOrganizationMismatch(response)) {
      onOrganizationMismatch?.call();
      throw http.ClientException('sync batch refused: organization.mismatch');
    }
    return response;
  }

  bool _isOrganizationMismatch(http.Response response) {
    if (response.statusCode != 409) return false;
    try {
      final body = jsonDecode(response.body);
      return body is Map && body['code'] == 'organization.mismatch';
    } on FormatException {
      return false;
    }
  }

  /// The service that owns an op, as services/sync's coordinator routes it.
  String _serviceFor(Map<String, dynamic> op) => switch (op['entity_type']) {
    activityEntityType => 'activities',
    journeyEntityType || journeyPlanItemEntityType => 'journeys',
    todoEntityType => 'todos',
    _ => 'apiaries',
  };

  /// Uploads a transaction that spans services. A refusal keeps only the ops it
  /// names, and the rest go again until the server takes them or none are left:
  /// applying twice is safe, and what hangs from a refused record is refused in
  /// the next round. The refusals are written last, so a failure on the way
  /// keeps the whole transaction queued and nothing on the device changed.
  Future<void> _uploadInRounds(
    List<Map<String, dynamic>> ops,
    LocalStoreEngine store,
    Future<void> Function() complete,
    String? organization,
  ) async {
    var pending = ops;
    final refusals = <(List<Map<String, dynamic>>, RejectedProblem)>[];
    while (pending.isNotEmpty) {
      final errors = validateSyncOps(pending);
      RejectedProblem problem;
      if (errors.isNotEmpty) {
        problem = localValidationProblem(errors);
      } else {
        final resp = await _push(pending, organization);
        if (resp == null) return;
        _checkStore();
        final outcome = classifyUploadOutcome(resp.statusCode, resp.body);
        if (outcome.disposition == UploadDisposition.retry) {
          throw http.ClientException('sync batch failed: ${resp.statusCode}');
        }
        if (outcome.disposition == UploadDisposition.completed) {
          _notifySuperseded(resp.body);
          await _clearResolved(store, pending);
          break;
        }
        problem = outcome.problem!;
      }
      final named = {
        for (final e in problem.fieldErrors)
          if (e.opIndex case final i? when i < pending.length) i,
      }.toList()..sort();
      if (named.isEmpty) {
        refusals.add((pending, problem));
        break;
      }
      refusals.add((
        [for (final i in named) pending[i]],
        RejectedProblem(
          code: problem.code,
          detail: problem.detail,
          fieldErrors: [
            for (final e in problem.fieldErrors)
              if (named.indexOf(e.opIndex ?? -1) case final i when i >= 0)
                RejectedFieldError(
                  opIndex: i,
                  field: e.field,
                  code: e.code,
                  message: e.message,
                ),
          ],
        ),
      ));
      pending = [
        for (var i = 0; i < pending.length; i++)
          if (!named.contains(i)) pending[i],
      ];
    }
    _checkStore();
    for (final (refused, problem) in refusals) {
      await _retainRejected(store, refused, problem);
    }
    await complete();
  }

  /// Decides what to do with the batch-apply response and acts on it —
  /// extracted from [uploadData] so the whole decision is unit-testable
  /// **without a real PowerSync database** (the same reason `_toOp`'s pure
  /// helpers are split out): a test drives it with a fake [LocalStoreEngine]
  /// and a [complete] closure, no `getNextCrudTransaction()` needed.
  ///
  /// - **`200`** — the push applied. Notify any `superseded` LWW losses
  ///   (§4.2/§8) and clear any dead-letter rows for the entities in this batch
  ///   (**clear-on-success**: a corrected re-save uploads a fresh op for the
  ///   same record, which resolves its earlier rejection), then `complete()`.
  /// - **`400`/`422`** — a validation-class rejection the identical bytes can't
  ///   heal on retry. **Retain** every op of the (atomic, all-or-nothing)
  ///   rejected push in the local dead-letter, **surface** each via
  ///   [rejectedChanges], then `complete()` so the queue advances — the op is
  ///   recoverable, not dropped, and the queue doesn't wedge (D-12, sync.md §8).
  /// - **anything else** (other `4xx`, `5xx`, network) — transient: `throw` to
  ///   leave the push queued for PowerSync's idempotent forward-retry
  ///   (sync.md §6.2). This deliberately no longer discards a recoverable
  ///   `401`/`403` the way the walking-skeleton's blanket `4xx` drop did.
  @visibleForTesting
  Future<void> handleUploadResponse({
    required int status,
    required String body,
    required List<Map<String, dynamic>> ops,
    required LocalStoreEngine store,
    required Future<void> Function() complete,
  }) async {
    final outcome = classifyUploadOutcome(status, body);
    switch (outcome.disposition) {
      case UploadDisposition.completed:
        _notifySuperseded(body);
        await _clearResolved(store, ops);
        await complete();
      case UploadDisposition.retain:
        await _retainRejected(store, ops, outcome.problem!);
        await complete();
      case UploadDisposition.retry:
        throw http.ClientException('sync batch failed: $status');
    }
  }

  /// Handles a push the client's own **validation-parity** pass rejected
  /// (FR-OF-2, D-12, sync.md §9) — the pre-push twin of the `422` branch of
  /// [handleUploadResponse], and deliberately the *same* landing place: the
  /// offending edit goes into the local `sync_rejected_ops` dead-letter, is
  /// surfaced through [rejectedChanges] into the existing needs-fix flow, and
  /// the CRUD transaction is `complete()`d so the queue advances instead of
  /// wedging on an op that can never succeed as-is (the FIFO
  /// `getNextCrudTransaction` would otherwise block every later write behind
  /// it).
  ///
  /// The whole (atomic) transaction is retained, not just the offending ops —
  /// exactly as for a server rejection, and for the same reason: a push is
  /// all-or-nothing, so a valid op batched with an invalid one would otherwise
  /// be lost.
  ///
  /// The synthesized problem carries [localValidationFailedCode] rather than
  /// the server's `validation.failed`, so the needs-fix UI can tell the user
  /// their change *couldn't be sent yet* rather than that a server rejected it,
  /// and so a client-predicted rejection stays distinguishable from a real one.
  ///
  /// `@visibleForTesting` and taking [store]/[complete] as parameters, matching
  /// [handleUploadResponse]: the whole decision is unit-testable with a fake
  /// [LocalStoreEngine] and no PowerSync database.
  @visibleForTesting
  Future<void> handleLocalValidationFailure({
    required List<Map<String, dynamic>> ops,
    required List<SyncOpFieldError> errors,
    required LocalStoreEngine store,
    required Future<void> Function() complete,
  }) async {
    await _retainRejected(store, ops, localValidationProblem(errors));
    await complete();
  }

  /// The server never got a refused create, so the next edit of that record
  /// goes out as a full `put`, built on what the dead-letter holds (#990).
  Future<void> _completeRefusedCreates(
    LocalStoreEngine store,
    List<Map<String, dynamic>> ops,
  ) async {
    for (var i = 0; i < ops.length; i++) {
      final op = ops[i];
      if (op['op'] != 'patch') continue;
      final held = await _retained(store, _dedupKeyFor(op));
      if (held?['op'] != 'put') continue;
      ops[i] = {
        ...op,
        'op': 'put',
        'data': {...?_dataOf(held), ...?_dataOf(op)},
      };
    }
  }

  /// Adds what is held under a new apiary or journey of this upload: a refused
  /// create took its counters or plan items with it, and nothing else sends
  /// them again (#1014). Only those refused for no fault of their own, and only
  /// as many as one upload takes; same service as the parent.
  Future<void> _addHeldChildren(
    LocalStoreEngine store,
    List<Map<String, dynamic>> ops,
  ) async {
    final queued = {for (final op in ops) _dedupKeyFor(op)};
    final parents = [
      for (final op in ops)
        if (op['op'] == 'put' &&
            (op['entity_type'] == apiaryEntityType ||
                op['entity_type'] == journeyEntityType))
          op,
    ];
    for (final parent in parents) {
      final isApiary = parent['entity_type'] == apiaryEntityType;
      final parentField = isApiary ? 'data.apiary_id' : 'data.journey_id';
      final rows = await store.getAll(
        'SELECT $dedupKeyColumn, payload, error_detail FROM $rejectedOpsTable '
        'WHERE entity_type = ?',
        [isApiary ? apiaryCounterEntityType : journeyPlanItemEntityType],
      );
      for (final row in rows) {
        if (ops.length >= _maxOps) return;
        final held =
            jsonDecode(row['payload'] as String) as Map<String, dynamic>;
        final data = _dataOf(held);
        if (held['op'] == 'delete' ||
            data?[isApiary ? 'apiary_id' : 'journey_id'] != parent['id'] ||
            queued.contains(row[dedupKeyColumn]) ||
            !_onlyMissingParent(row['error_detail'] as String?, parentField)) {
          continue;
        }
        final child = {
          for (final key in const [
            'op',
            'entity_type',
            'id',
            'data',
            'updated_at',
          ])
            key: held[key],
        };
        if (validateSyncOps([child]).isNotEmpty) continue;
        ops.add(child);
        queued.add(row[dedupKeyColumn] as String);
      }
    }
  }

  /// The server's limit on the ops of one upload.
  static const _maxOps = 500;

  /// Whether an entry's errors say at most that its parent was not there.
  bool _onlyMissingParent(String? detail, String parentField) {
    final errors =
        (jsonDecode(detail ?? '{}') as Map<String, dynamic>)['errors']
            as List<dynamic>?;
    return (errors ?? const []).every(
      (e) =>
          (e as Map<String, dynamic>)['field'] == parentField &&
          e['code'] == 'not_found',
    );
  }

  /// The op the dead-letter already holds under [dedupKey], or null.
  Future<Map<String, dynamic>?> _retained(
    LocalStoreEngine store,
    String dedupKey,
  ) async {
    final row = await store.getOptional(
      'SELECT payload FROM $rejectedOpsTable WHERE $dedupKeyColumn = ?',
      [dedupKey],
    );
    if (row == null) return null;
    return jsonDecode(row['payload'] as String) as Map<String, dynamic>;
  }

  Map<String, dynamic>? _dataOf(Map<String, dynamic>? op) =>
      op?['data'] as Map<String, dynamic>?;

  /// What to keep of a rejected [op]: merged with the entry already held, so no
  /// text is lost, and with the whole local row when the server has no record
  /// to edit ([gone]). The row is still there: PowerSync applies no checkpoint
  /// while the upload queue holds this op.
  Future<Map<String, dynamic>> _keptOp(
    LocalStoreEngine store,
    Map<String, dynamic> op, {
    required bool gone,
  }) async {
    if (op['op'] == 'delete') return op;
    final held = await _retained(store, _dedupKeyFor(op));
    final entityType = op['entity_type'] as String;
    final table = keptRecordTables[entityType];
    Map<String, dynamic>? record;
    if (gone && table != null) {
      final row = await store.getOptional('SELECT * FROM $table WHERE id = ?', [
        op['id'],
      ]);
      if (row != null) {
        record = decodeJsonColumns(table, {
          for (final column in keptColumns(table))
            if (row[column] != null) column: row[column],
        });
      }
    }
    var counters = held?[keptCountersKey];
    if (record != null && entityType == apiaryEntityType) {
      // Newest last, so it wins where two rows of one type coexist.
      final rows = await store.getAll(
        'SELECT id, counter_type, value, updated_at FROM $apiaryCountersTable '
        'WHERE apiary_id = ? ORDER BY updated_at',
        [op['id']],
      );
      if (rows.isNotEmpty) {
        counters = {
          for (final row in rows) row['counter_type']: {...row},
        }.values.toList();
      }
    }
    if (held == null && record == null) return op;
    final older = {...?record, ...?_dataOf(held)};
    // A put is the whole record: of what is older only what it never carries
    // stays, or text the person cleared would come back (#1014).
    if (op['op'] == 'put') {
      older.removeWhere(
        (column, _) => column != 'organization_id' && column != 'created_at',
      );
    }
    return {
      ...op,
      'op': held?['op'] == 'put' ? 'put' : op['op'],
      // What is held wins over the row, which the server may have reverted;
      // the change being refused wins over both.
      'data': {...older, ...?_dataOf(op)},
      if (record != null || held?[wholeRecordKey] == true) wholeRecordKey: true,
      keptCountersKey: ?counters,
    };
  }

  /// Writes one dead-letter row per op of a rejected push and emits a
  /// [RejectedChange] for each. One live entry per server identity
  /// ([dedupKeyColumn]): re-rejecting a record merges into it ([_keptOp]) — PowerSync's local schema has no unique constraints, matching
  /// `apiaries_repository`'s counter-upsert shape. Every op of the atomic push
  /// is retained (not just the field-flagged ones): the whole push rolled back
  /// server-side, so a valid op batched with an invalid one would otherwise be
  /// lost when the transaction completes.
  Future<void> _retainRejected(
    LocalStoreEngine store,
    List<Map<String, dynamic>> ops,
    RejectedProblem problem,
  ) async {
    for (var i = 0; i < ops.length; i++) {
      final op = ops[i];
      final entityType = op['entity_type'] as String;
      final dedupKey = _dedupKeyFor(op);
      final fixApiaryId = _fixApiaryIdFor(op);
      final errors = problem.fieldErrors.where((f) => f.opIndex == i).toList();
      final kept = await _keptOp(
        store,
        op,
        gone: errors.any((f) => isRecordGone(f.field, f.code)),
      );
      final detail = jsonEncode({
        'detail': problem.detail,
        'errors': [
          for (final e in errors)
            {'field': e.field, 'code': e.code, 'message': e.message},
        ],
      });
      // The server's raw validation text stays in the row only: the needs-fix
      // UI shows a localized message (#426), and the text can hold a record.
      appLog(
        'offline write rejected: entity=$entityType code=${problem.code}',
        name: 'sync',
      );
      await store.execute(
        'DELETE FROM $rejectedOpsTable WHERE $dedupKeyColumn = ?',
        [dedupKey],
      );
      await store.execute(
        'INSERT INTO $rejectedOpsTable '
        '(id, entity_type, $dedupKeyColumn, fix_apiary_id, op, payload, '
        'error_code, error_detail, rejected_at) '
        'VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)',
        [
          _uuid.v4(),
          entityType,
          dedupKey,
          fixApiaryId,
          kept['op'] as String,
          jsonEncode(kept),
          problem.code,
          detail,
          _nowIso(),
        ],
      );
      _rejected.add(
        RejectedChange(
          entityType: entityType,
          entityId: fixApiaryId,
          errorCode: problem.code,
        ),
      );
      // The op leaves the upload queue here (handleUploadResponse calls
      // complete() right after) — drop its cached delete timestamp, if any,
      // so the cache never outlives the op it was captured for.
      _deleteTimestamps.remove(op['id'] as String);
    }
  }

  /// Clear-on-success: a corrected re-save resolves its earlier rejection
  /// without the user having to dismiss it. A `patch` takes out of the entry
  /// only the fields it carried, so other refused text stays (#990).
  Future<void> _clearResolved(
    LocalStoreEngine store,
    List<Map<String, dynamic>> ops,
  ) async {
    for (final op in ops) {
      if (!await _keepUncarried(store, op)) {
        await store.execute(
          'DELETE FROM $rejectedOpsTable WHERE $dedupKeyColumn = ?',
          [_dedupKeyFor(op)],
        );
      }
      // Same cleanup as _retainRejected — the op left the queue successfully.
      _deleteTimestamps.remove(op['id'] as String);
    }
  }

  /// Trims the held entry to what an uploaded `patch` did not carry. False
  /// when nothing of it is left to keep.
  Future<bool> _keepUncarried(
    LocalStoreEngine store,
    Map<String, dynamic> op,
  ) async {
    final carried = _dataOf(op);
    if (op['op'] != 'patch' || carried == null) return false;
    final dedupKey = _dedupKeyFor(op);
    final held = await _retained(store, dedupKey);
    if (held == null || held['op'] == 'delete') return false;
    final rest = {...?_dataOf(held)}
      ..removeWhere((column, _) => carried.containsKey(column));
    final identity = identityColumns(op['entity_type'] as String);
    if (rest.keys.every(identity.contains)) return false;
    final row = await store.getOptional(
      'SELECT error_detail FROM $rejectedOpsTable WHERE $dedupKeyColumn = ?',
      [dedupKey],
    );
    final detail = jsonDecode(
      row?['error_detail'] as String? ?? '{}',
    ) as Map<String, dynamic>;
    detail['errors'] = [
      for (final e in (detail['errors'] as List<dynamic>?) ?? const [])
        if (!carried.containsKey(
          ((e as Map<String, dynamic>)['field'] as String)
              .split('.')
              .elementAtOrNull(1),
        ))
          e,
    ];
    await store.execute(
      'UPDATE $rejectedOpsTable SET payload = ?, error_detail = ? '
      'WHERE $dedupKeyColumn = ?',
      [
        jsonEncode({...held, 'data': rest}),
        jsonEncode(detail),
        dedupKey,
      ],
    );
    return true;
  }

  String _nowIso() => DateTime.now().toUtc().toIso8601String();

  Future<Map<String, dynamic>> _toOp(
    PowerSyncDatabase database,
    CrudEntry e,
  ) async {
    var data = e.opData;
    // apiary_counter identity enrichment (#256): a local counter-value
    // UPDATE queues a `patch` whose opData carries only the CHANGED columns
    // (value, updated_at) — but the server identifies a counter by
    // (apiary_id, counter_type), never by the client row id (two devices'
    // rows for the same counter collapse into one server row, so ids don't
    // correlate — services/apiaries/api/sync.go's applyCounterOp). Re-attach
    // the identity columns from the local row so every counter op is
    // self-describing. If the local row is somehow gone by upload time (a
    // pathological purge/race), the op goes out as-is and the server's
    // validation rejects it with field-level detail — surfaced through the
    // existing 4xx handling above, never a silent wrong-row write.
    if (e.table == apiaryCountersTable &&
        data != null &&
        (data['apiary_id'] == null || data['counter_type'] == null)) {
      final row = await database.getOptional(
        'SELECT apiary_id, counter_type FROM $apiaryCountersTable WHERE id = ?',
        [e.id],
      );
      if (row != null) {
        data = {
          ...data,
          'apiary_id': data['apiary_id'] ?? row['apiary_id'],
          'counter_type': data['counter_type'] ?? row['counter_type'],
        };
      }
    }
    // Some syncable tables store JSON columns as JSON-encoded TEXT locally
    // (the repositories' jsonEncode; PowerSync's local schema has no JSON
    // column type, powersync_schema.dart) — e.g. activities `attributes` (#39)
    // and journeys `default_attributes` (#385). Left as-is, the queued opData
    // carries them as JSON *strings*, but each owning service's
    // sync-apply/validate contract expects a nested JSON object — so an
    // offline-created row was rejected on upload with "<column> must be a JSON
    // object" (found by live E2E testing: activities in M3, journeys in M4).
    // Decode every such column back to an object here so the wire op matches
    // the server contract; [jsonColumnsByTable] is the single source of truth,
    // so the next JSON column can't regress the same way.
    data = decodeJsonColumns(e.table, data);
    // Device edit time is the LWW comparator (sync.md §4.3) — see
    // [lwwTimestampFor]'s doc for why a DELETE reads its timestamp off the
    // op's durable metadata rather than a bare `DateTime.now()` fallback.
    final updatedAt = lwwTimestampFor(
      e.id,
      data,
      _deleteTimestamps,
      metadata: e.metadata,
    );
    // The envelope is shaped by [SyncOpDraft], not spelled out here, so the
    // save-time check a form runs (#597) is looking at the same op shape this
    // push sends. The payloads can still differ on an edit — this one is
    // PowerSync's column diff, the form's is the whole row it is about to
    // write — but only ever in the safe direction; [SyncOpDraft]'s own doc
    // explains why.
    return SyncOpDraft(
      op: _opName(e.op),
      entityType: entityTypeForTable(e.table),
      id: e.id,
      data: data,
      updatedAt: updatedAt,
    ).toWireOp();
  }

  String _opName(UpdateType op) => switch (op) {
    UpdateType.put => 'put',
    UpdateType.patch => 'patch',
    UpdateType.delete => 'delete',
  };

  /// The dead-letter row's **server identity** key (powersync_schema.dart's
  /// [rejectedOpsTable] doc): an `apiary_counter` op is keyed by
  /// `(apiary_id, counter_type)` — its stable server identity — because its
  /// local row id changes across a reject→fix cycle; every other op is keyed by
  /// its own id (the apiary id). Reads the enriched op payload `_toOp` built,
  /// so a counter op's `apiary_id`/`counter_type` are present.
  String _dedupKeyFor(Map<String, dynamic> op) {
    if (op['entity_type'] == apiaryCounterEntityType) {
      final data = op['data'] as Map<String, dynamic>?;
      return '${data?['apiary_id']}:${data?['counter_type']}';
    }
    return op['id'] as String;
  }

  /// The apiary the needs-fix "Fix" action deep-links to: the owning apiary id
  /// for an `apiary_counter` op, else the op's own (apiary) id. Falls back to
  /// the op id if a counter op somehow reached upload without its `apiary_id`
  /// enriched (the pathological purge/race `_toOp` documents).
  String _fixApiaryIdFor(Map<String, dynamic> op) {
    if (op['entity_type'] == apiaryCounterEntityType) {
      final data = op['data'] as Map<String, dynamic>?;
      return (data?['apiary_id'] as String?) ?? (op['id'] as String);
    }
    return op['id'] as String;
  }

  // Best-effort: a malformed/unexpected body must never fail the upload
  // itself (the transaction already completed server-side), so parse errors
  // are swallowed here rather than propagated.
  void _notifySuperseded(String body) {
    for (final change in parseSupersededChanges(body)) {
      _superseded.add(change);
    }
  }
}

/// The device-time LWW comparator a queued CRUD entry's wire op carries in
/// `updated_at` (sync.md §4.3), resolved from the first source that has one:
///
/// 1. **PUT/PATCH** carry it in [data]'s own `updated_at` — read straight
///    through, the row's real edit time.
/// 2. **DELETE** has no payload at all (`CrudEntry.opData` is null for a
///    delete, per the `powersync` package's own doc), so it carries its
///    device time in the op's [metadata] instead — captured at **delete-time**
///    by `lww_delete.dart`'s `deleteWithLwwStamp` and persisted with the
///    queued op by PowerSync (`Table.trackMetadata`, powersync_schema.dart).
/// 3. **[deleteTimestampCache]** — the legacy in-memory fallback, kept only
///    for a delete that was already queued by an app version predating #276
///    (no metadata) and is still in the queue after the upgrade. Keyed by the
///    CRUD entry's own id (a client-generated UUID, so it's stable and unique
///    across tables), captured once and reused across that op's retries.
///
/// **The drift this prevents (#276, FR-OF-1):** a delete's comparator must be
/// the moment the user deleted, not the moment the op happened to upload. An
/// upload-time `DateTime.now()` gets later on every retry of the *same* queued
/// op — so a delete that sat offline could spuriously "win" a last-write-wins
/// conflict against a genuinely newer concurrent edit purely from retry
/// timing. Capturing at upload time and caching in memory (the earlier fix)
/// held that still only while the app stayed open; capturing at **delete
/// time** into durable op metadata holds it still across an app restart with
/// the delete still queued, which is the case the cache could never cover.
///
/// [metadata] is validated, not trusted (`lwwTimestampFromDeleteMetadata`): an
/// unparseable value falls through to the cache rather than being POSTed as a
/// timestamp the server would compare as garbage.
///
/// `@visibleForTesting` and taking [deleteTimestampCache] as a parameter (not
/// reaching for connector state) so the resolution order is unit-testable with
/// a plain `Map`, no PowerSync database needed.
@visibleForTesting
String lwwTimestampFor(
  String entryId,
  Map<String, dynamic>? data,
  Map<String, String> deleteTimestampCache, {
  String? metadata,
}) {
  final fromPayload = data?['updated_at'] as String?;
  if (fromPayload != null) return fromPayload;
  final fromMetadata = lwwTimestampFromDeleteMetadata(metadata);
  if (fromMetadata != null) return fromMetadata;
  return deleteTimestampCache.putIfAbsent(
    entryId,
    () => DateTime.now().toUtc().toIso8601String(),
  );
}

/// Maps a queued CRUD entry's source table to its wire entity_type (#256:
/// the queue now carries two tables' writes — [apiariesTable] rows and
/// [apiaryCountersTable] rows — where before #256 everything was an apiary;
/// #39 added a THIRD, [activitiesTable]; #45 a FOURTH/FIFTH,
/// [journeysTable]/[journeyPlanItemsTable]; and #50 a SIXTH, [todosTable] —
/// each routed by services/sync/api/coordinator.go's groupOpsByOwner to its
/// OWN owning service (activities, journeys, todos — not apiaries) —
/// getting this mapping wrong would silently misroute an offline-created
/// row to apiaries, which doesn't own that table and would reject it). Any
/// unrecognized table defaults to the apiary entity type, preserving the
/// previous hardcoded behavior for safety; a genuinely new syncable table
/// must add its own mapping here alongside its schema entry
/// (powersync_schema.dart). Top-level + `@visibleForTesting` so the
/// dispatch is unit-testable without a real PowerSync database.
@visibleForTesting
String entityTypeForTable(String table) => switch (table) {
  apiaryCountersTable => apiaryCounterEntityType,
  stockDeclarationsTable => stockDeclarationEntityType,
  activitiesTable => activityEntityType,
  journeysTable => journeyEntityType,
  journeyPlanItemsTable => journeyPlanItemEntityType,
  todosTable => todoEntityType,
  _ => apiaryEntityType,
};

/// The syncable tables whose columns are stored as JSON-encoded TEXT locally
/// (PowerSync's local schema has no JSON column type, powersync_schema.dart)
/// but whose sync-apply/validate contract expects a nested JSON *object* on
/// the wire, mapped to the columns [decodeJsonColumns] must decode back.
///
/// - [activitiesTable] `attributes` — #39 (EPIC-03): the client's `jsonEncode`
///   (activities_repository.dart) vs `activityData.Attributes`
///   (services/activities/api/sync.go, matching the REST shape in write.go).
/// - [journeysTable] `default_attributes` — #385 (D-21): the client's
///   `jsonEncode` (journeys_repository.dart) vs `validateDefaultAttributes`
///   (services/journeys/api/types.go, which `json.Unmarshal`s into a
///   `map[string]any` and rejects a JSON string with "default_attributes must
///   be a JSON object").
/// - [stockDeclarationsTable] `breakdown` — #298 (FR-AP-10): the per-apiary
///   snapshot taken when a declaration is recorded. A JSON ARRAY rather than an
///   object, which this seam handles unchanged (`jsonDecode` returns either),
///   and which the owning service accepts as `json.RawMessage` after validating
///   it is a bounded array of objects (services/apiaries/api/declarations.go).
///
/// Listing every JSON column in one place is the single seam the connector
/// decodes through, so a newly-added JSON column can't silently regress the
/// same "uploaded as a string, rejected 422" bug.
const jsonColumnsByTable = <String, List<String>>{
  activitiesTable: ['attributes'],
  journeysTable: ['default_attributes'],
  stockDeclarationsTable: ['breakdown'],
};

/// Normalizes a syncable op's JSON columns back to nested JSON objects before
/// it goes on the wire (#39/#385), driven by [jsonColumnsByTable]. The client
/// stores these columns as JSON-encoded TEXT (the repositories' `jsonEncode` —
/// PowerSync's local schema has no JSON column type, powersync_schema.dart), so
/// a queued CRUD op carries them as Strings, while each owning service's
/// sync-apply/validate contract expects an *object* — uploaded as a string the
/// op was rejected with "`<column>` must be a JSON object" (found by live E2E
/// testing: activities in M3, journeys in M4).
///
/// Only rewrites a listed column when its value is actually a String, so it is
/// a safe no-op for: every unlisted table (apiaries/counters/todos), a `delete`
/// op (null [data]), a `patch` that didn't touch the column (simply absent from
/// opData), a NULL column (empty defaults — the local NULL-means-no-defaults
/// convention is preserved), and an already-decoded Map. A `put` (full row) and
/// a `patch` that changed the column both carry the String and get decoded.
/// Top-level + `@visibleForTesting` so the rewrite is unit-testable without a
/// real PowerSync database, matching this file's other pure seams
/// ([entityTypeForTable]/[lwwTimestampFor]).
@visibleForTesting
Map<String, dynamic>? decodeJsonColumns(
  String table,
  Map<String, dynamic>? data,
) {
  final columns = jsonColumnsByTable[table];
  if (columns == null || data == null) return data;
  var result = data;
  for (final column in columns) {
    final value = result[column];
    if (value is! String) continue;
    result = {...result, column: jsonDecode(value)};
  }
  return result;
}

/// Parses the apply endpoint's `{"results": [{"id","op","result"}]}` body
/// (services/apiaries/api/sync.go's `ApplyResponse`) and returns one
/// [SupersededChange] per op the server reports as `superseded` (sync.md
/// §4.2/§8 — an offline edit that lost a last-write-wins conflict). A pure
/// function (no I/O) so it's unit-testable without a real HTTP call or
/// PowerSync database; returns an empty list for a malformed/unexpected body
/// rather than throwing, matching [BeekeepingitConnector.uploadData]'s
/// best-effort handling of this response.
///
/// entityType approximation (#256): the per-op result carries no entity_type
/// of its own, so a superseded `apiary_counter` op is also labeled with the
/// apiary entity type here. Today that distinction is invisible — the only
/// consumer (app_shell.dart's listener on supersededNotificationProvider)
/// shows one generic "your change was overwritten" toast regardless of
/// entity — so no extra response plumbing is warranted yet; when a
/// notify-and-fix UI needs per-entity fidelity (EPIC-06), add entity_type to
/// the server's OpResult (additive) and read it here.
@visibleForTesting
List<SupersededChange> parseSupersededChanges(String body) {
  try {
    final json = jsonDecode(body) as Map<String, dynamic>;
    final results = json['results'] as List<dynamic>?;
    if (results == null) return const [];
    return [
      for (final r in results)
        if ((r as Map<String, dynamic>)['result'] == 'superseded')
          SupersededChange(
            entityType: apiaryEntityType,
            entityId: r['id'] as String,
          ),
    ];
  } catch (_) {
    return const [];
  }
}

/// What [BeekeepingitConnector.handleUploadResponse] should do with a batch
/// response: [completed] (applied — clear + complete), [retain] (a
/// validation-class rejection — dead-letter + surface + complete), or [retry]
/// (transient — leave queued).
enum UploadDisposition { completed, retain, retry }

/// The classified batch-upload outcome: a [disposition] plus, for [retain]
/// only, the parsed [RejectedProblem].
@immutable
class UploadOutcome {
  const UploadOutcome(this.disposition, [this.problem]);

  final UploadDisposition disposition;

  /// The parsed rejection detail — non-null iff [disposition] is
  /// [UploadDisposition.retain].
  final RejectedProblem? problem;
}

/// Classifies a batch-apply HTTP response into an [UploadOutcome]. Pure (no
/// I/O) and `@visibleForTesting` so the whole 4xx decision — the crux of the
/// data-loss fix — is unit-testable without a PowerSync database:
///
/// - `200` → [UploadDisposition.completed].
/// - `400`/`422` → [UploadDisposition.retain]: a validation-class client error
///   the identical bytes can't heal on retry (RFC 9457 `422` from the sync
///   coordinator's validate step, or a `400` malformed op). The offline edit is
///   retained + surfaced, not dropped (D-12, sync.md §8).
/// - **everything else** (other `4xx`, `5xx`, network) → [UploadDisposition.retry]:
///   transient — left queued for idempotent forward-retry (sync.md §6.2). A
///   `401`/`403` heals once a fresh token/permission arrives, so — unlike the
///   walking-skeleton's blanket-`4xx` drop — it is never discarded here.
@visibleForTesting
UploadOutcome classifyUploadOutcome(int status, String body) {
  if (status == 200) return const UploadOutcome(UploadDisposition.completed);
  if (status == 422 || status == 400) {
    return UploadOutcome(UploadDisposition.retain, parseRejectedProblem(body));
  }
  return const UploadOutcome(UploadDisposition.retry);
}

/// The parsed RFC 9457 problem body of a rejected push (services/servicetemplate/
/// problem's `Problem` shape): the machine [code], human [detail], and
/// per-field [fieldErrors].
@immutable
class RejectedProblem {
  const RejectedProblem({
    required this.code,
    required this.detail,
    required this.fieldErrors,
  });

  final String code;
  final String detail;
  final List<RejectedFieldError> fieldErrors;
}

/// One RFC 9457 field error, with the batch op it refers to resolved from the
/// server's `ops[<i>].<field>` field path ([opIndex] = `i`, [field] = the rest).
/// [opIndex] is null for a non-op-scoped field the client can't attribute.
@immutable
class RejectedFieldError {
  const RejectedFieldError({
    required this.opIndex,
    required this.field,
    required this.code,
    required this.message,
  });

  final int? opIndex;
  final String field;
  final String code;
  final String message;
}

/// Builds the [RejectedProblem] a **client-side** validation-parity failure
/// records, from the errors [validateSyncOps] produced — the same shape the
/// server's `422` body parses into ([parseRejectedProblem]), so one dead-letter
/// writer ([BeekeepingitConnector._retainRejected]) and one needs-fix read model
/// (`sync_rejected_repository.dart`) serve both origins.
///
/// The `detail` is deliberately a short, stable English diagnostic, never
/// rendered to the beekeeper (#426) — the needs-fix screen shows a localized
/// message keyed off [localValidationFailedCode] instead.
///
/// Pure and `@visibleForTesting`, matching this file's other seams.
@visibleForTesting
RejectedProblem localValidationProblem(List<SyncOpFieldError> errors) {
  return RejectedProblem(
    code: localValidationFailedCode,
    detail: 'client-side validation parity check rejected this push',
    fieldErrors: [
      for (final e in errors)
        RejectedFieldError(
          opIndex: e.opIndex,
          field: e.field,
          code: e.code,
          message: e.message,
        ),
    ],
  );
}

/// Parses a `422`/`400` problem+json body into a [RejectedProblem]. Pure and
/// `@visibleForTesting`. Best-effort like [parseSupersededChanges]: a
/// malformed/unexpected body yields an **empty-detail** problem rather than
/// throwing — the op is still retained and surfaced (needs fixing), never lost
/// to a parse error.
@visibleForTesting
RejectedProblem parseRejectedProblem(String body) {
  try {
    final json = jsonDecode(body) as Map<String, dynamic>;
    final rawErrors = json['errors'] as List<dynamic>?;
    return RejectedProblem(
      code: (json['code'] as String?) ?? '',
      detail: (json['detail'] as String?) ?? (json['title'] as String?) ?? '',
      fieldErrors: [
        for (final e in rawErrors ?? const [])
          if (e is Map<String, dynamic>) _rejectedFieldError(e),
      ],
    );
  } catch (_) {
    return const RejectedProblem(code: '', detail: '', fieldErrors: []);
  }
}

final _opFieldPrefix = RegExp(r'^ops\[(\d+)\]\.?(.*)$');

RejectedFieldError _rejectedFieldError(Map<String, dynamic> e) {
  final field = (e['field'] as String?) ?? '';
  final match = _opFieldPrefix.firstMatch(field);
  return RejectedFieldError(
    opIndex: match == null ? null : int.parse(match.group(1)!),
    field: match == null ? field : match.group(2)!,
    code: (e['code'] as String?) ?? '',
    message: (e['message'] as String?) ?? '',
  );
}
