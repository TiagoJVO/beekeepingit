import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:uuid/uuid.dart';

import '../../core/sync/kept_record.dart';
import '../../core/sync/local_store.dart';
import '../../core/sync/lww_delete.dart';
import '../../core/sync/powersync_local_store.dart';
import '../../core/sync/powersync_schema.dart';
import '../../core/sync/powersync_service.dart';
import '../../core/sync/retry_load.dart';
import '../../core/sync/sync_op_draft.dart';
import '../organization/organization_repository.dart';

/// A local todo row (#50, FR-TD-1, FR-TEN-2, D-20, D-23): the client mirror
/// of one `todos.todos` row replicated down by the org-scoped PowerSync Sync
/// Rule.
///
/// [organizationId] is nullable — NOT because the server column is optional
/// (it isn't, FR-TEN-2), but because [TodosRepository.create] deliberately
/// never writes it locally (mirrors activities_repository.dart's own
/// [organizationId] doc): a freshly-created, not-yet-uploaded row has it
/// NULL until the write round-trips through sync. [assigneeId] and
/// [apiaryId] (#51, FR-TD-1: "may be associated with a specific apiary, or
/// left as a general, org-level todo") are the opposite case — they ARE
/// written locally, since the user genuinely picks who to assign / which
/// apiary this relates to.
class Todo {
  const Todo({
    required this.id,
    required this.title,
    required this.priority,
    required this.status,
    this.description,
    this.dueDate,
    this.completedAt,
    this.assigneeId,
    this.apiaryId,
    this.organizationId,
  });

  final String id;
  final String title;
  final String? description;

  /// Plain `YYYY-MM-DD` (no time-of-day), matching the server's `DATE`
  /// column, or null — a todo may legitimately have none (FR-TD-1).
  final String? dueDate;
  final String priority;
  final String status;

  /// ISO-8601 device timestamp, or null when the todo isn't completed.
  final String? completedAt;
  final String? assigneeId;

  /// The apiary this todo relates to, or null for a general, org-level todo
  /// (#51, FR-TD-1). A stale [apiaryId] (its apiary was later deleted
  /// server-side — apiaries tombstones via `deleted_at`, never hard-deletes)
  /// is tolerated by callers at read time: no crash, no broken data, just
  /// treat it as "apiary unavailable" — there is no active
  /// reconciliation that clears this column when its apiary is deleted (see
  /// services/todos/README.md's "apiary association" section).
  final String? apiaryId;
  final String? organizationId;

  bool get isDone => status == 'done';
}

/// Writes todos against the local store (#50, FR-TD-1, FR-OF-1), mirroring
/// activities_repository.dart's local-first convention: every write is
/// queued for the write-back seam (walking-skeleton.md §4.4 — for todos
/// specifically, services/sync/api/coordinator.go's entity_type routing to
/// the todos service, services/todos/api/sync.go) rather than calling a REST
/// write endpoint directly.
///
/// `organization_id` is deliberately NOT written here — exactly like
/// activities_repository's own omission — it is derived SERVER-SIDE from the
/// authenticated caller's token on write-back (FR-TEN-2), never from
/// client-supplied data. `assignee_id`/`apiary_id` (#51) are the opposite
/// case (D-23, FR-TD-1): they ARE written locally, since the user genuinely
/// picks who to assign / which apiary this relates to — the server still
/// re-verifies each one before accepting the write (assignee_id against
/// organizations, services/todos/api/members_client.go; apiary_id against
/// apiaries, services/todos/api/apiaries_client.go), so a spoofed/foreign
/// value is rejected server-side regardless of what this repository queues.
///
/// [update] always resubmits the COMPLETE current state (title/description/
/// due_date/priority/assignee_id/apiary_id) in one SQL UPDATE, matching
/// services/todos/api/sync.go's own "an edit patch always carries all of
/// these together" convention. [complete]/[reopen] are DELIBERATELY separate
/// UPDATEs touching only status/completed_at(/updated_at), so an offline
/// complete/reopen queues as its own narrow patch rather than resubmitting
/// the whole row — mirroring the server's own complete-via-patch design
/// (services/todos/README.md's "no bespoke wire op" section). An optional
/// field cleared via [update] (or left unset via [create]) is passed as `''`
/// rather than `null` to the underlying store: the server treats `''` and
/// "column absent from this op" identically as "no value"
/// (services/todos/api/common.go's textOf/dateOf/uuidOf convention), so a
/// caller passing `null` here has the exact same on-the-wire effect as `''`.
class TodosRepository {
  TodosRepository(this._store, {this.currentOrganizationId});

  /// The current organization, for reads of what the needs-fix list holds.
  final String? Function()? currentOrganizationId;

  final LocalStoreEngine _store;
  static const _uuid = Uuid();

  /// The wire op a [create] (when [id] is null) or an [update] would queue for
  /// these values — the input to the **save-time** validation-parity check
  /// (#597, FR-OF-2, D-12, sync.md §9).
  ///
  /// Lives here, next to the SQL, on purpose: the column names below are the
  /// ones [create]'s INSERT and [update]'s UPDATE write, including their
  /// `?? ''` coercion (the class doc explains why an absent optional is
  /// written as an empty string rather than SQL NULL; the shared description
  /// treats the two the same for exactly those fields, which it marks
  /// `absentWhen: "empty"`). A form calls this and never builds a
  /// column-to-value mapping of its own; the one place it does name columns is
  /// its allow-list of the columns it binds, which a test pins to the keys this
  /// builds.
  ///
  /// `status`/`completed_at` are absent because neither write path sets them —
  /// completion goes through [complete]/[reopen], never through a form save.
  static SyncOpDraft draftForSave({
    String? id,
    required String title,
    required String priority,
    String? description,
    String? dueDate,
    String? assigneeId,
    String? apiaryId,
  }) => SyncOpDraft(
    // An edit resubmits all six fields, so it queues a `patch` carrying every
    // column below; a create queues a `put`. Validating an edit as a `put`
    // would apply `required` rules the server applies to a `put` only (#378).
    op: id == null ? 'put' : 'patch',
    entityType: todoEntityType,
    id: id ?? draftPlaceholderId,
    data: {
      'title': title,
      'description': description ?? '',
      'due_date': dueDate ?? '',
      'priority': priority,
      'assignee_id': assigneeId ?? '',
      'apiary_id': apiaryId ?? '',
    },
    updatedAt: draftUpdatedAt(),
  );

  /// Creates a todo. [priority] must already be one of the known values
  /// (`low`/`medium`/`high`, mirroring services/todos/api/types.go's own
  /// vocabulary, D-20). Every new todo starts `status='open'` with no
  /// `completed_at` (D-23's default) and, absent [assigneeId], unassigned;
  /// absent [apiaryId] (#51), it's a general, org-level todo (FR-TD-1).
  Future<String> create({
    required String title,
    required String priority,
    String? description,
    String? dueDate,
    String? assigneeId,
    String? apiaryId,
  }) async {
    final id = _uuid.v4();
    final now = _nowIso();
    await _store.execute(
      'INSERT INTO $todosTable '
      '(id, title, description, due_date, priority, status, completed_at, '
      'assignee_id, apiary_id, created_at, updated_at) '
      'VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)',
      [
        id,
        title,
        description ?? '',
        dueDate ?? '',
        priority,
        'open',
        '',
        assigneeId ?? '',
        apiaryId ?? '',
        now,
        now,
      ],
    );
    return id;
  }

  /// One-shot read of a todo by id, or null if it doesn't (or no longer)
  /// exist — mirrors [ActivitiesRepository.getById].
  Future<Todo?> getById(String id) async {
    final row = await _store.getOptional(
      'SELECT id, organization_id, title, description, due_date, priority, '
      'status, completed_at, assignee_id, apiary_id FROM $todosTable '
      'WHERE id = ?',
      [id],
    );
    if (row != null) return _fromRow(row);
    // A refused create that has left the device (#1014).
    final held = (await heldCreates(
      _store.getAll,
      todoEntityType,
      organizationId: currentOrganizationId?.call(),
    ))[id];
    return held == null
        ? null
        : _fromRow({
            'title': '',
            'priority': 'medium',
            'status': 'open',
            ...keptRow(id, held),
          });
  }

  /// Live single-row watch for one todo by id — mirrors
  /// [ActivitiesRepository.watchById]'s per-id pattern.
  Stream<Todo?> watchById(String id) {
    return _store
        .watch(
          'SELECT id, organization_id, title, description, due_date, '
          'priority, status, completed_at, assignee_id, apiary_id '
          'FROM $todosTable WHERE id = ?',
          [id],
        )
        .map((rows) => rows.isEmpty ? null : _fromRow(rows.first));
  }

  /// Updates an existing todo's title/description/due_date/priority/
  /// assignee_id/apiary_id — a FULL resubmit in one SQL UPDATE (this class's
  /// own doc comment), matching the server's own PATCH semantics. Never
  /// touches status/completed_at — [complete]/[reopen] own that transition
  /// exclusively. The association (#51) can be set, changed or cleared the
  /// same way [assigneeId] already is: pass the desired [apiaryId], a
  /// different one, or omit it to clear.
  Future<void> update(
    String id, {
    required String title,
    required String priority,
    String? description,
    String? dueDate,
    String? assigneeId,
    String? apiaryId,
  }) async {
    if (await saveHeldCreate(
      _store,
      entityType: todoEntityType,
      id: id,
      values: {
        'title': title,
        'description': description ?? '',
        'due_date': dueDate ?? '',
        'priority': priority,
        'assignee_id': assigneeId ?? '',
        'apiary_id': apiaryId ?? '',
      },
    )) {
      return;
    }
    await _store.execute(
      'UPDATE $todosTable SET title = ?, description = ?, due_date = ?, '
      'priority = ?, assignee_id = ?, apiary_id = ?, updated_at = ? '
      'WHERE id = ?',
      [
        title,
        description ?? '',
        dueDate ?? '',
        priority,
        assigneeId ?? '',
        apiaryId ?? '',
        _nowIso(),
        id,
      ],
    );
  }

  /// Marks the todo done (FR-TD-1). A narrow UPDATE touching only
  /// status/completed_at(/updated_at) — queued offline as a status-only
  /// patch (this class's own doc comment), never resubmitting title/
  /// description/due_date/priority/assignee_id/apiary_id.
  Future<void> complete(String id) {
    final now = _nowIso();
    return _store.execute(
      'UPDATE $todosTable SET status = ?, completed_at = ?, updated_at = ? '
      'WHERE id = ?',
      ['done', now, now, id],
    );
  }

  /// Reopens a done todo (FR-TD-1): clears `completed_at`, sets status back
  /// to open. Same narrow-UPDATE shape as [complete].
  Future<void> reopen(String id) {
    final now = _nowIso();
    return _store.execute(
      'UPDATE $todosTable SET status = ?, completed_at = ?, updated_at = ? '
      'WHERE id = ?',
      ['open', '', now, id],
    );
  }

  /// Deletes the todo row (FR-TD-1). A local delete — PowerSync's CRUD
  /// queue observes it as a `delete` op regardless (mirrors
  /// [ActivitiesRepository.delete]'s own doc comment), routed to the todos
  /// service's sync-apply endpoint, where it is applied as a server-side
  /// tombstone. Issued through [deleteWithLwwStamp] (#276) so the op's LWW
  /// comparator is the delete moment, not the upload moment.
  Future<void> delete(String id) => deleteWithLwwStamp(_store, todosTable, id);

  /// Every todo across the caller's org (#53, FR-TD-1), newest-created-first
  /// — the main Todos tab's data source. Tenancy (FR-TEN-2) is primarily
  /// enforced by the org-scoped PowerSync Sync Rule (#50's `todos.todos`
  /// bucket) that only ever replicates the caller's own org's rows to this
  /// device — this repository has no other org's data to leak in the first
  /// place.
  ///
  /// The `organization_id = ? OR organization_id IS NULL` clause is a
  /// second, defense-in-depth layer — mirrors
  /// [ActivitiesRepository.watchAll]'s own doc comment on this exact
  /// convention: it must tolerate a just-created, not-yet-round-tripped
  /// local row (whose `organization_id` is NULL until sync — [create] never
  /// sets it, see the [Todo] class doc) while still excluding any row that
  /// DOES carry a foreign `organization_id`, which the Sync Rule should
  /// already guarantee never happens.
  ///
  /// [organizationId] is the caller's own org id (organization_repository.
  /// dart's `organizationProvider`). A null value (no organization loaded
  /// yet — the onboarding gate should make this unreachable in practice)
  /// yields an empty stream rather than an unscoped query.
  ///
  /// Sorted newest-created-first as this method's own deterministic
  /// baseline order — the Todos tab's own filter/sort UI (todo_filters.dart's
  /// `sortTodos`) is what actually orders the rendered list by due date/
  /// priority/status (#53 AC), so this ordering is never user-visible on its
  /// own.
  Stream<List<Todo>> watchAll({required String? organizationId}) {
    if (organizationId == null) return Stream.value(const []);
    return _store
        .watch(
          'SELECT id, organization_id, title, description, due_date, '
          'priority, status, completed_at, assignee_id, apiary_id '
          'FROM $todosTable '
          'WHERE organization_id = ? OR organization_id IS NULL '
          'ORDER BY created_at DESC',
          [organizationId],
        )
        .map((rows) => rows.map(_fromRow).toList());
  }

  Todo _fromRow(Map<String, Object?> r) => Todo(
    id: r['id'] as String,
    organizationId: r['organization_id'] as String?,
    title: r['title'] as String,
    description: _optional(r['description'] as String?),
    dueDate: _optional(r['due_date'] as String?),
    priority: r['priority'] as String,
    status: r['status'] as String,
    completedAt: _optional(r['completed_at'] as String?),
    assigneeId: _optional(r['assignee_id'] as String?),
    apiaryId: _optional(r['apiary_id'] as String?),
  );

  /// `''` and `null` both mean "no value" (this class's own convention,
  /// mirroring the server's own textOf/dateOf/uuidOf "" sentinel) — surfaced
  /// to callers as a genuine `null` rather than an empty string.
  String? _optional(String? v) => (v == null || v.isEmpty) ? null : v;

  String _nowIso() => DateTime.now().toUtc().toIso8601String();
}

final todosRepositoryProvider = FutureProvider<TodosRepository>((ref) async {
  final session = await ref.watch(powerSyncProvider.future);
  return TodosRepository(
    PowerSyncLocalStore(session.db),
    currentOrganizationId: () => ref.read(organizationProvider).value?.id,
  );
}, retry: noRetry);

/// Live single todo by id — mirrors [activityByIdProvider]'s family +
/// autoDispose pattern (activities_repository.dart).
final todoByIdProvider = StreamProvider.autoDispose.family<Todo?, String>((
  ref,
  todoId,
) async* {
  final repo = await ref.watch(todosRepositoryProvider.future);
  yield* repo.watchById(todoId);
}, retry: localReadRetry);

/// Every todo across the org (#53), live from local SQLite (offline-first)
/// — depends on [organizationProvider] so it naturally re-scopes if the org
/// context ever changes, and stays an empty list (never an error) while the
/// org is still loading. Mirrors [activitiesStreamProvider]'s identical
/// shape (activities_repository.dart).
final todosStreamProvider = StreamProvider.autoDispose<List<Todo>>((
  ref,
) async* {
  final repo = await ref.watch(todosRepositoryProvider.future);
  final org = await ref.watch(organizationProvider.future);
  yield* repo.watchAll(organizationId: org?.id);
}, retry: localReadRetry);

/// Count of open (not done) todos associated with one apiary — derived from
/// [todosStreamProvider] so it stays live/offline-first for free (#388, the
/// map's per-apiary info sheet), rather than a bespoke SQL query. Cheap
/// enough as a plain derivation: the org's whole todos list is already
/// in memory for the Todos tab, and this just filters/counts it per apiary.
final openTodoCountForApiaryProvider = Provider.autoDispose
    .family<AsyncValue<int>, String>((ref, apiaryId) {
      return ref
          .watch(todosStreamProvider)
          .whenData(
            (todos) =>
                todos.where((t) => t.apiaryId == apiaryId && !t.isDone).length,
          );
    });
