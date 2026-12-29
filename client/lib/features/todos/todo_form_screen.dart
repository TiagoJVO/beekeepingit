import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/diagnostics/log.dart';
import '../../core/l10n/locale_formatting.dart';
import '../../core/sync/retry_load.dart';
import '../../core/widgets/app_toast.dart';
import '../../core/widgets/character_limit.dart';
import '../../core/widgets/field_action_button.dart';
import '../../core/widgets/field_error.dart';
import '../../core/widgets/load_error_view.dart';
import '../../core/widgets/tap_target.dart';
import '../../core/widgets/unsaved_changes.dart';
import '../../l10n/gen/app_localizations.dart';
import '../../theming/brand_dimens.dart';
import '../../theming/brand_icons.dart';
import '../../theming/brand_widgets.dart';
import '../sync/save_time_validation.dart';
import 'todo_apiary_picker_field.dart';
import 'todo_assignee_picker_field.dart';
import 'todo_priority.dart';
import 'todos_repository.dart';

/// The columns [TodoFormScreen] binds to a field of its own, and can therefore
/// put a save-time parity error against (#597).
///
/// `due_date`, `assignee_id` and `apiary_id` are deliberately absent: their
/// controls (a date picker and two id pickers) cannot produce a value the
/// shared description rejects, and they have no error slot to render one in —
/// so those columns stay the pre-push pass's and the server's business, as
/// before. Every name here must be a real column of
/// [TodosRepository.draftForSave] — pinned by a test, because a column renamed
/// there but not here would silently turn the check off for that field rather
/// than fail anything.
const todoFormSyncCheckedColumns = {'title', 'description', 'priority'};

/// Create a todo (#293, FR-TD-1), or — when [todoId] is given — view/edit/
/// complete/reopen/delete an existing one. Every field the issue's own AC
/// names (title, description, due date, priority, assignee, apiary
/// association) is editable here — mirrors add_activity_screen.dart's/
/// journey_form_screen.dart's own single-screen create/edit pattern
/// ([isEdit]) rather than two separate widgets, so the validation/save logic
/// has exactly one implementation for both flows.
///
/// Distinct from #52's quick-create (minimal fields, a bottom sheet) and
/// #53's list (read-only rows): this is the "Tarefas · Form" screen from the
/// prototype where ALL of a todo's fields are viewed and edited.
///
/// Offline-first (FR-OF-1): every write goes through [TodosRepository] —
/// queued for the write-back seam like every other local-first write in
/// this app — never a direct REST call (this repository's own doc comment).
/// [update] always resubmits every field as a FULL patch, matching
/// [TodosRepository.update]'s own established convention: an omitted due
/// date/assignee/apiary means "clear it".
class TodoFormScreen extends ConsumerStatefulWidget {
  const TodoFormScreen({this.todoId, this.initialApiaryId, super.key});

  /// Null for create; the todo being viewed/edited/completed/deleted for
  /// edit.
  final String? todoId;

  /// Pre-selects the apiary picker in CREATE mode only (#389) — preserves
  /// the create-from-apiary-detail flow that used to go through #52's
  /// quick-create sheet's own read-only apiary chip. Meaningless (ignored)
  /// when [todoId] is set: [_loadExistingInner] overwrites `_apiaryId` from
  /// the loaded todo's own `apiaryId` regardless.
  final String? initialApiaryId;

  bool get isEdit => todoId != null;

  @override
  ConsumerState<TodoFormScreen> createState() => _TodoFormScreenState();
}

class _TodoFormScreenState extends ConsumerState<TodoFormScreen>
    with UnsavedChangesMixin {
  final _formKey = GlobalKey<FormState>();
  final _titleLimit = CharacterLimitFormatter(500);
  final _descriptionLimit = CharacterLimitFormatter(10000);
  final _titleController = TextEditingController();
  final _descriptionController = TextEditingController();

  String _priority = todoPriorityMedium;
  DateTime? _dueDate;
  String? _assigneeId;
  String? _apiaryId;
  // Local status/completedAt mirror (#293) — this form loads the existing
  // todo ONCE via `getById` (like add_activity_screen.dart/
  // journey_form_screen.dart's own `_loadExisting`, not a live watch), so the
  // complete/reopen toggle updates THIS local copy directly on success
  // (mirrors journey_form_screen.dart's own `_close()`), rather than relying
  // on a provider that was never watching for live changes in the first
  // place.
  String _status = 'open';
  bool _busy = false;

  /// Set when the record to edit could not be shown. There is then no form:
  /// saving an empty one would write blanks over the record (#1077).
  Object? _loadError;
  bool _notOnDevice = false;

  /// Whatever the save-time validation-parity check found last time [_save]
  /// ran (#597, FR-OF-2, D-12): the same evaluator and the same shared
  /// description the pre-push pass uses, run here so a rule the server would
  /// break on is reported **in this form, with the todo still open** rather
  /// than as a needs-fix card after the next push. Read by the field
  /// validators below, so a failure lands in the same place as this form's own
  /// errors and is announced the same way.
  SaveTimeFieldErrors _syncErrors = const SaveTimeFieldErrors.none();

  @override
  void initState() {
    super.initState();
    if (widget.isEdit) {
      _loadExisting();
    } else {
      // A prefill, not a user edit (#389) — assigned directly (no
      // `setState`/`markUnsavedChanges`) since this runs before the first
      // build, mirroring `_loadExistingInner`'s own "don't arm the
      // unsaved-changes guard for data that came from outside the user's
      // own input" rule.
      _apiaryId = widget.initialApiaryId;
    }
  }

  @override
  void dispose() {
    _titleController.dispose();
    _descriptionController.dispose();
    super.dispose();
  }

  /// Loads the existing todo and pre-fills every field (#293 AC: "view and
  /// edit every field") — mirrors add_activity_screen.dart's own
  /// `_loadExisting`, including its error handling and its "l10n/messenger
  /// only read inside the catch block" rule.
  // Wrapped in [loadWithoutMarkingDirty] (#345) so pre-filling the fields
  // doesn't arm the unsaved-changes guard.
  Future<void> _loadExisting() => loadWithoutMarkingDirty(_loadExistingInner);

  Future<void> _loadExistingInner() async {
    setState(() {
      _busy = true;
      _loadError = null;
      _notOnDevice = false;
    });
    try {
      final repo = await ref.read(todosRepositoryProvider.future);
      final existing = await repo.getById(widget.todoId!);
      if (!mounted) return;
      if (existing == null) {
        _notOnDevice = true;
      } else {
        _titleController.text = existing.title;
        _descriptionController.text = existing.description ?? '';
        _priority = existing.priority;
        _dueDate = existing.dueDate == null
            ? null
            : DateTime.tryParse(existing.dueDate!);
        _assigneeId = existing.assigneeId;
        _apiaryId = existing.apiaryId;
        _status = existing.status;
      }
    } catch (e, st) {
      appLog('todo load failed', name: 'todos', error: e, stackTrace: st);
      if (!mounted) return;
      _loadError = e;
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// Due dates can legitimately be in the FUTURE (#293 AC) — unlike
  /// add_activity_screen.dart's own `_pickDate` (occurredAt, capped at
  /// today+1), this deliberately does NOT cap `lastDate` at today.
  Future<void> _pickDueDate() async {
    final picked = await showDatePicker(
      context: context,
      initialDate: _dueDate ?? DateTime.now(),
      firstDate: DateTime(2000),
      lastDate: DateTime(2100),
    );
    if (picked != null) {
      setState(() => _dueDate = picked);
      // The date lives outside the Form's field tree — arm the guard directly
      // (#345).
      markUnsavedChanges();
    }
  }

  void _clearDueDate() {
    setState(() => _dueDate = null);
    markUnsavedChanges();
  }

  /// Saves via [TodosRepository.create] (add) or [TodosRepository.update]
  /// (#293, edit) depending on [isEdit] — a FULL resubmit of all six fields,
  /// matching the repository's own established convention (an omitted due
  /// date/assignee/apiary means "clear"). Navigates to the saved todo's
  /// detail on success (create -> the new todo; edit -> the same todo, so
  /// the user sees their saved changes).
  Future<void> _save() async {
    final l10n = AppLocalizations.of(context);
    final title = _titleController.text.trim();
    final description = _descriptionController.text.trim();
    final dueDate = _dueDate == null ? null : _isoDate(_dueDate!);
    // Run the save-time parity check BEFORE Form.validate(), so the field
    // validators below can read the result and report it inline (#597).
    setState(() {
      _syncErrors = SaveTimeFieldErrors.check(
        TodosRepository.draftForSave(
          id: widget.todoId,
          title: title,
          priority: _priority,
          description: description.isEmpty ? null : description,
          dueDate: dueDate,
          assigneeId: _assigneeId,
          apiaryId: _apiaryId,
        ),
        columns: todoFormSyncCheckedColumns,
      );
    });
    if (!_formKey.currentState!.validate()) return;
    final messenger = ScaffoldMessenger.of(context);
    holdExit();
    setState(() => _busy = true);
    try {
      final repo = await ref.read(todosRepositoryProvider.future);
      String savedId;
      if (widget.isEdit) {
        savedId = widget.todoId!;
        await repo.update(
          savedId,
          title: title,
          priority: _priority,
          description: description.isEmpty ? null : description,
          dueDate: dueDate,
          assigneeId: _assigneeId,
          apiaryId: _apiaryId,
        );
      } else {
        savedId = await repo.create(
          title: title,
          priority: _priority,
          description: description.isEmpty ? null : description,
          dueDate: dueDate,
          assigneeId: _assigneeId,
          apiaryId: _apiaryId,
        );
      }
      // Before any `mounted` check: it is the only news of the result when
      // the form was left while saving (#1004).
      showAppToast(messenger, l10n.todoSaveSuccess);
      leaveAfterWrite(() => context.go('/todos/$savedId'));
    } catch (e, st) {
      appLog('todo save failed', name: 'todos', error: e, stackTrace: st);
      releaseExit();
      showAppToast(messenger, l10n.todoSaveError);
      if (!mounted) return;
      setState(() => _busy = false);
    }
  }

  /// Toggles complete/reopen IN PLACE (#293 AC) — a narrow status-only write
  /// via [TodosRepository.complete]/[TodosRepository.reopen] (never a full
  /// [TodosRepository.update] resubmit), updating this form's own local
  /// [_status] mirror directly on success rather than navigating away.
  Future<void> _toggleComplete() async {
    final l10n = AppLocalizations.of(context);
    final messenger = ScaffoldMessenger.of(context);
    final wasDone = _status == 'done';
    setState(() => _busy = true);
    try {
      final repo = await ref.read(todosRepositoryProvider.future);
      if (wasDone) {
        await repo.reopen(widget.todoId!);
      } else {
        await repo.complete(widget.todoId!);
      }
      if (!mounted) return;
      setState(() => _status = wasDone ? 'open' : 'done');
      showAppToast(
        messenger,
        wasDone ? l10n.todoReopenSuccess : l10n.todoCompleteSuccess,
      );
    } catch (e, st) {
      appLog('todo reopen failed', name: 'todos', error: e, stackTrace: st);
      if (!mounted) return;
      showAppToast(
        messenger,
        wasDone ? l10n.todoReopenError : l10n.todoCompleteError,
      );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// Delete confirmation (#293 AC: "delete the todo from the form") —
  /// mirrors add_activity_screen.dart's [DeleteActivityConfirmDialog]/
  /// `_confirmDelete` exactly, including the post-await `mounted` re-check.
  Future<void> _confirmDelete() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (_) => const DeleteTodoConfirmDialog(),
    );
    if (!mounted) return;
    if (confirmed != true) return;
    await _delete();
  }

  Future<void> _delete() async {
    final l10n = AppLocalizations.of(context);
    final messenger = ScaffoldMessenger.of(context);
    holdExit();
    setState(() => _busy = true);
    try {
      final repo = await ref.read(todosRepositoryProvider.future);
      await repo.delete(widget.todoId!);
      showAppToast(messenger, l10n.todoDeleteSuccess);
      leaveAfterWrite(() => context.go('/todos'));
    } catch (e, st) {
      appLog('todo delete failed', name: 'todos', error: e, stackTrace: st);
      releaseExit();
      showAppToast(messenger, l10n.todoDeleteError);
      if (!mounted) return;
      setState(() => _busy = false);
    }
  }

  String _isoDate(DateTime d) =>
      '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final isDone = _status == 'done';

    if (_loadError != null || _notOnDevice) {
      return LoadErrorView(
        message: _notOnDevice ? l10n.errorNotOnDevice : l10n.todoLoadError,
        error: _loadError,
        onRetry: () {
          retryLoad(ref, [todosRepositoryProvider]);
          _loadExisting();
        },
      );
    }
    if (_busy && widget.isEdit && _titleController.text.isEmpty) {
      return const Center(child: CircularProgressIndicator());
    }

    // Still a `Center`, not the `Align(topCenter)` #630/#769 gave the
    // scroll-view screens: the Column below is mainAxisSize.max around an
    // Expanded field area, so it already fills the body height and the
    // vertical alignment never gets to apply — swapping it would render
    // identically (FR-UX-1, #769).
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(
          maxWidth: BrandDimens.maxWidthContent,
        ),
        // The fields scroll, the actions stay pinned — the structure
        // apiary_form_screen.dart adopted for #341 and
        // journey_quick_create_sheet.dart already used (#357). With the
        // actions as the last children of the scroll view, reaching Save on
        // a short viewport meant a swipe that the assignee and apiary
        // pickers' bounded inner lists silently swallow whenever the drag
        // starts over them. Outside the scrollable they are in the same
        // place at every scroll offset, picker state, viewport height and
        // text scale (FR-UX-1, FR-AX-1, D-18).
        //
        // No `BrandDimens.scrollBottomInset` here any more: that inset
        // clears a floating action button, and the shell hides its FAB on a
        // pushed route like this form (`_ShellFab`'s `canGoBack`) — the
        // pinned bar below is what the scroll view now has to clear, and it
        // does so by sitting outside it.
        //
        // LayoutBuilder caps that bar at half the body. Edit mode stacks
        // three field actions (~220px); on a body shorter than that — a
        // handset in landscape, or a large text scale — an uncapped bar
        // would take the whole Column, leave the fields 0px, overflow, and
        // paint the destructive Delete clipped below the 44x44 floor
        // (D-18). Capped, the bar scrolls internally instead and Save
        // stays whole at the top of it. At any ordinary height the cap is
        // slack and the layout is exactly the reference's.
        child: LayoutBuilder(
          builder: (context, constraints) => Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.fromLTRB(
                    BrandDimens.gutterForm,
                    BrandDimens.gutterForm,
                    BrandDimens.gutterForm,
                    8,
                  ),
                  child: AnnouncedForm(
                    formKey: _formKey,
                    // Any field edit arms the unsaved-changes guard (#345); the
                    // pickers/date below (outside the field tree) call it directly.
                    // It also drops the last save attempt's parity verdict (#597):
                    // the title field autovalidates on interaction, so a stale
                    // message would otherwise sit under a value the user has already
                    // corrected until they press Save again.
                    onChanged: () {
                      markUnsavedChanges();
                      if (_syncErrors.isNotEmpty) {
                        setState(
                          () => _syncErrors = const SaveTimeFieldErrors.none(),
                        );
                      }
                    },
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        LabeledField(
                          label: l10n.todoTitleLabel,
                          child: TextFormField(
                            key: const Key('todo-title-field'),
                            controller: _titleController,
                            maxLength: 500,
                            maxLengthEnforcement: MaxLengthEnforcement.none,
                            inputFormatters: [_titleLimit],
                            buildCounter: characterCounter(_titleController),
                            autovalidateMode:
                                AutovalidateMode.onUserInteraction,
                            // The form's own "required" rule first, then whatever
                            // the shared sync description says about this column
                            // (#597), which also covers a
                            // value that did not come from typing.
                            validator: (v) => (v == null || v.trim().isEmpty)
                                ? l10n.todoTitleRequired
                                : _syncErrors.messageFor(l10n, 'title'),
                          ),
                        ),
                        const SizedBox(height: BrandDimens.gapField),
                        LabeledField(
                          label: l10n.todoDescriptionLabel,
                          child: TextFormField(
                            key: const Key('todo-description-field'),
                            controller: _descriptionController,
                            minLines: 3,
                            maxLines: 6,
                            maxLength: 10000,
                            maxLengthEnforcement: MaxLengthEnforcement.none,
                            inputFormatters: [_descriptionLimit],
                            buildCounter: characterCounter(
                              _descriptionController,
                            ),
                            textInputAction: TextInputAction.newline,
                            validator: (_) =>
                                _syncErrors.messageFor(l10n, 'description'),
                          ),
                        ),
                        const SizedBox(height: BrandDimens.gapField),
                        _dueDateField(l10n),
                        const SizedBox(height: BrandDimens.gapField),
                        LabeledField(
                          label: l10n.todoPriorityFieldLabel,
                          child: DropdownButtonFormField<String>(
                            key: const Key('todo-priority-field'),
                            initialValue: _priority,
                            isExpanded: true,
                            items: [
                              for (final p in knownTodoPriorities)
                                DropdownMenuItem(
                                  value: p,
                                  child: Text(todoPriorityLabel(l10n, p) ?? p),
                                ),
                              // A stored priority this client version doesn't know
                              // (replicated from a newer server, D-20) still renders —
                              // mirrors add_activity_screen.dart's own `disease` field
                              // fix for the identical
                              // initialValue-must-be-in-items assertion risk.
                              if (!knownTodoPriorities.contains(_priority))
                                DropdownMenuItem(
                                  value: _priority,
                                  child: Text(
                                    todoPriorityLabel(l10n, _priority) ??
                                        _priority,
                                  ),
                                ),
                            ],
                            onChanged: (v) {
                              if (v != null) setState(() => _priority = v);
                            },
                            validator: (_) =>
                                _syncErrors.messageFor(l10n, 'priority'),
                          ),
                        ),
                        const SizedBox(height: BrandDimens.gapField),
                        TodoAssigneePickerField(
                          selectedAssigneeId: _assigneeId,
                          onChanged: (v) {
                            setState(() => _assigneeId = v);
                            markUnsavedChanges();
                          },
                        ),
                        const SizedBox(height: BrandDimens.gapField),
                        TodoApiaryPickerField(
                          selectedApiaryId: _apiaryId,
                          onChanged: (v) {
                            setState(() => _apiaryId = v);
                            markUnsavedChanges();
                          },
                        ),
                      ],
                    ),
                  ),
                ),
              ),
              // Pinned action bar. SafeArea (bottom only — the top belongs to the
              // scroll view) keeps it clear of the home indicator / browser
              // chrome. The complete/reopen toggle and Delete are pinned alongside
              // Save rather than left trailing the scrollable: the same swipe the
              // pickers swallow would strand them too, and Delete is already
              // protected against a gloved mis-tap by [DeleteTodoConfirmDialog].
              // All three keep the shared field-action sizing (at least 56px
              // tall, well over the 44x44 floor — D-18, FR-UX-1) and their
              // own semantics labels.
              ConstrainedBox(
                constraints: BoxConstraints(
                  maxHeight: constraints.maxHeight / 2,
                ),
                child: SingleChildScrollView(
                  child: SafeArea(
                    top: false,
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(
                        BrandDimens.gutterForm,
                        BrandDimens.gapField / 2,
                        BrandDimens.gutterForm,
                        BrandDimens.gapField,
                      ),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          PrimaryActionButton(
                            key: const Key('todo-save-button'),
                            label: l10n.saveButton,
                            busy: _busy,
                            onPressed: _save,
                          ),
                          if (widget.isEdit) ...[
                            const SizedBox(height: 12),
                            SecondaryActionButton(
                              key: const Key('todo-complete-toggle-button'),
                              label: isDone
                                  ? l10n.todoReopenAction
                                  : l10n.todoCompleteAction,
                              icon: isDone
                                  ? Icons.replay
                                  : Icons.check_circle_outline,
                              busy: _busy,
                              onPressed: _toggleComplete,
                            ),
                            const SizedBox(height: 12),
                            SecondaryActionButton(
                              key: const Key('todo-delete-button'),
                              label: l10n.deleteTodo,
                              icon: BrandIcons.delete,
                              destructive: true,
                              busy: _busy,
                              onPressed: _confirmDelete,
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _dueDateField(AppLocalizations l10n) {
    final dueText = _dueDate == null
        ? l10n.todoDueDateUnset
        : LocaleFormatting.of(context).date(_dueDate!);
    return LabeledField(
      label: l10n.todoDueDateFieldLabel,
      child: InkWell(
        key: const Key('todo-due-date-field'),
        onTap: _pickDueDate,
        child: InputDecorator(
          decoration: InputDecoration(
            suffixIcon: _dueDate == null
                ? null
                : IconButton(
                    key: const Key('todo-due-date-clear-button'),
                    tooltip: l10n.todoDueDateClearAction,
                    constraints: const BoxConstraints(
                      minWidth: kMinTapTarget,
                      minHeight: kMinTapTarget,
                    ),
                    icon: const Icon(BrandIcons.close),
                    onPressed: _clearDueDate,
                  ),
          ),
          child: Text(dueText),
        ),
      ),
    );
  }
}

/// Confirmation dialog shown before deleting a todo (#293 AC: "delete the
/// todo from the form") — mirrors add_activity_screen.dart's
/// [DeleteActivityConfirmDialog]/journey_form_screen.dart's
/// [DeleteJourneyConfirmDialog] exactly (danger styling via the theme's
/// error color, [kMinTapTarget] tap targets, cancel/dismiss is always a
/// no-op). Pulled out as its own public widget for the same testability
/// reason those two are.
class DeleteTodoConfirmDialog extends StatelessWidget {
  const DeleteTodoConfirmDialog({super.key});

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    return AlertDialog(
      key: const Key('todo-delete-confirm-dialog'),
      icon: Icon(BrandIcons.warning, color: theme.colorScheme.error),
      title: Text(l10n.deleteTodoConfirmTitle),
      content: Text(l10n.deleteTodoConfirmMessage),
      actions: [
        TextButton(
          key: const Key('todo-delete-confirm-cancel'),
          style: TextButton.styleFrom(
            minimumSize: const Size(kMinTapTarget, kMinTapTarget),
          ),
          onPressed: () => Navigator.of(context).pop(false),
          child: Text(l10n.deleteTodoCancelAction),
        ),
        TextButton(
          key: const Key('todo-delete-confirm-delete'),
          style: TextButton.styleFrom(
            foregroundColor: theme.colorScheme.error,
            minimumSize: const Size(kMinTapTarget, kMinTapTarget),
          ),
          onPressed: () => Navigator.of(context).pop(true),
          child: Text(l10n.deleteTodoConfirmAction),
        ),
      ],
    );
  }
}
