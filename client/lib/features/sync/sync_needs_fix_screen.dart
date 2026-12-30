import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/l10n/locale_formatting.dart';

import '../../core/sync/powersync_schema.dart';
import '../../core/sync/retry_load.dart';
import '../../core/validation/sync_op_validator.dart';
import '../../core/widgets/app_toast.dart';
import '../../core/widgets/content_column.dart';
import '../../core/widgets/field_action_button.dart';
import '../../core/widgets/load_error_view.dart';
import '../../l10n/gen/app_localizations.dart';
import '../../theming/brand_dimens.dart';
import '../../theming/brand_icons.dart';
import '../../theming/brand_widgets.dart';
import '../activities/activities_repository.dart';
import '../activities/activity_display.dart';
import '../activities/activity_types.dart';
import '../apiaries/counter_types.dart';
import '../journeys/journey_status.dart';
import '../members/members_repository.dart';
import '../todos/todo_priority.dart';
import 'sync_rejected_repository.dart';
import 'sync_rejection_messages.dart';

/// The **needs-fix list** (sync.md §8 notify-and-fix, D-12, EPIC-06 #7): the
/// offline writes the server permanently rejected, retained in the local
/// dead-letter (powersync_connector.dart) so the user can recover them rather
/// than lose them. Each row shows what was rejected and why, with **Fix**
/// (deep-link to the offending apiary's edit screen — correct and re-save
/// queues a fresh, valid op) and **Dismiss** (give up on that edit). A fixed
/// entry clears itself when the corrected re-save uploads (the connector's
/// clear-on-success); Dismiss is for edits the user decides to abandon.
///
/// An edit of a record the server does not have or has deleted offers **Create
/// again** instead of Fix (#990).
///
/// Mirrors `apiaries_list_screen.dart`'s AsyncValue-driven list + empty state.
///
/// **Fix routing (#379):** apiary rejections deep-link to the apiary edit
/// screen and apiary_counter ones to the apiary's detail (#644); journey/todo rejections deep-link to their
/// OWN edit screen (`op.fixApiaryId` doubles as their own id for every
/// non-counter entity type — see `RejectedOp.fixApiaryId`'s doc);
/// journey_plan_item has no edit screen of its own, so it routes to the
/// owning journey's detail screen (`op.journeyId`, read from the rejected
/// op's payload) with a `/journeys` fallback if that's unavailable; activity
/// opens its edit screen on the apiary it belongs to, and offers no Fix when
/// that is unknown. A refused new record that has left the device is opened
/// from what the list holds (#1014) — see [_navigateToFix].
class SyncNeedsFixScreen extends ConsumerWidget {
  const SyncNeedsFixScreen({this.backLocation = '/account', super.key});

  /// Where Back goes: Account, or the leaving screen that sent the person here.
  final String backLocation;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    final rejected = ref.watch(syncRejectedOpsProvider);

    return Scaffold(
      appBar: AppBar(
        leading: IconButton(
          key: const Key('needs-fix-back-button'),
          icon: const Icon(Icons.arrow_back),
          // The a11y label the other back buttons carry and this one was
          // missing (#639, FR-AX-1): an icon-only control needs an
          // accessible name.
          tooltip: MaterialLocalizations.of(context).backButtonTooltip,
          onPressed: () => context.go(backLocation),
        ),
        title: ScreenTitle(l10n.syncNeedsFixTitle),
      ),
      // ContentColumn (#650): caps the list at BrandDimens.maxWidthList on a
      // wide desktop viewport rather than stretching it across the window.
      body: ContentColumn(
        child: rejected.when(
          skipLoadingOnRefresh: !rejected.hasError,
          loading: () => const Center(child: CircularProgressIndicator()),
          error: (err, _) => LoadErrorView(
            message: l10n.syncNeedsFixLoadError,
            error: err,
            onRetry: () => retryLoad(ref, [
              syncRejectedRepositoryProvider,
              syncRejectedOpsProvider,
              syncNeedsFixCountProvider,
            ]),
          ),
          data: (ops) {
            if (ops.isEmpty) {
              return EmptyState(
                key: const Key('needs-fix-empty'),
                message: l10n.syncNeedsFixEmpty,
                icon: BrandIcons.synced,
              );
            }
            return ListView.separated(
              // This screen raises no toast of its own, and it still
              // reserves the band (#773): a `ScaffoldMessenger`
              // re-presents its queue in whatever `Scaffold` is up, so the
              // toast raised on the account screen this list is reached
              // from is still there when the list replaces it — and what
              // it would cover is a rejected write, the one thing here the
              // user has to act on. Outside the shell, so the band carries
              // the home-indicator inset too.
              padding: EdgeInsets.fromLTRB(
                0,
                8,
                0,
                BrandDimens.scrollBottomInsetOf(context),
              ),
              itemCount: ops.length,
              separatorBuilder: (_, _) => const SizedBox(height: 4),
              itemBuilder: (context, i) => _RejectedTile(
                key: ValueKey(ops[i].id),
                op: ops[i],
                refusedParent: _refusedParent(ops[i], ops),
              ),
            );
          },
        ),
      ),
    );
  }
}

/// The refused create a counter or a plan item hangs from, while the list
/// holds it: that one is fixed first (#990).
RejectedOp? _refusedParent(RejectedOp op, List<RejectedOp> ops) {
  final (type, id) = switch (op.entityType) {
    apiaryCounterEntityType => (apiaryEntityType, op.fixApiaryId),
    journeyPlanItemEntityType => (journeyEntityType, op.journeyId),
    _ => (null, null),
  };
  return ops
      .where(
        (o) => o.entityType == type && o.fixApiaryId == id && o.op == 'put',
      )
      .firstOrNull;
}

/// The kept columns shown as they are, or as a date.
const _shownColumns = [
  'name',
  'title',
  'description',
  'notes',
  'place_label',
  'registration_number',
  'hive_count',
  'value',
  'declared_on',
  'total_hive_count',
  'occurred_at',
  'due_date',
  'completed_at',
];

const _dateColumns = {'declared_on', 'occurred_at', 'due_date', 'completed_at'};

/// The kept values, so the person can tell what is at stake. A raw id or wire
/// value is never shown.
List<String> _keptLines(
  BuildContext context,
  RejectedOp op,
  String? assigneeName,
) {
  final l10n = AppLocalizations.of(context);
  final record = op.record;
  final lines = <String>[];
  void line(String? label, String? value) {
    if (label == null || value == null || value.isEmpty) return;
    lines.add(l10n.syncNeedsFixFieldProblem(label, value));
  }

  String? text(String column) {
    final value = '${record[column] ?? ''}';
    return value.isEmpty ? null : value;
  }

  for (final column in _shownColumns) {
    var value = text(column);
    final date = value == null || !_dateColumns.contains(column)
        ? null
        : DateTime.tryParse(value);
    if (date != null) value = LocaleFormatting.of(context).date(date);
    line(syncFieldLabel(l10n, column), value);
  }

  final unknown = l10n.syncNeedsFixValueUnknown;
  String? named(String column, String? Function(String value) label) {
    final value = text(column);
    return value == null ? null : label(value) ?? unknown;
  }

  line(
    syncFieldLabel(l10n, 'status'),
    named(
      'status',
      (v) => op.entityType == journeyEntityType
          ? journeyStatusLabel(l10n, v)
          : switch (v) {
              'open' => l10n.todoFilterStatusOpen,
              'done' => l10n.todoFilterStatusDone,
              _ => null,
            },
    ),
  );
  line(
    syncFieldLabel(l10n, 'priority'),
    named('priority', (v) => todoPriorityLabel(l10n, v)),
  );
  for (final column in const ['type', 'main_activity_type']) {
    line(
      syncFieldLabel(l10n, column),
      named(column, (v) => activityTypeLabel(l10n, v)),
    );
  }
  line(
    syncFieldLabel(l10n, 'apiary_id'),
    named('apiary_id', (_) => op.apiaryName),
  );
  line(
    syncFieldLabel(l10n, 'journey_id'),
    named('journey_id', (_) => op.journeyName),
  );
  line(
    syncFieldLabel(l10n, 'assignee_id'),
    named('assignee_id', (_) => assigneeName),
  );
  final lat = text('location_lat');
  final lon = text('location_lon');
  if (lat != null || lon != null) {
    line(syncFieldLabel(l10n, 'location'), '${lat ?? '-'}, ${lon ?? '-'}');
  }
  for (final counter in op.counters) {
    line(
      counter['counter_type'] == counterTypeHive
          ? syncFieldLabel(l10n, 'hive_count')
          : counterTypeLabel(l10n, '${counter['counter_type']}'),
      '${counter['value']}',
    );
  }

  // An activity's own details, or a journey's defaults for one.
  final (bag, type) = switch (op.entityType) {
    activityEntityType => (record['attributes'], op.activityType),
    journeyEntityType => (
      record['default_attributes'],
      text('main_activity_type'),
    ),
    _ => (null, null),
  };
  if (bag is Map<String, dynamic>) {
    // Without a type (changed columns only), any type's labels will do.
    final rows = <({String label, String value})>{};
    for (final t
        in type != null
            ? [type]
            : const [
                activityTypeHarvest,
                activityTypeFeeding,
                activityTypeTreatment,
                activityTypeGeneric,
              ]) {
      try {
        rows.addAll(
          activityDetailRows(
            l10n,
            Activity(
              id: op.recordId,
              apiaryId: '',
              type: t,
              occurredAt: '',
              attributes: bag,
            ),
          ),
        );
      } on TypeError {
        // A value of an unexpected type: the other lines still show.
      }
    }
    for (final row in rows) {
      line(row.label, row.value);
    }
  }
  return lines;
}

class _RejectedTile extends ConsumerStatefulWidget {
  const _RejectedTile({required this.op, this.refusedParent, super.key});

  final RejectedOp op;
  final RejectedOp? refusedParent;

  @override
  ConsumerState<_RejectedTile> createState() => _RejectedTileState();
}

class _RejectedTileState extends ConsumerState<_RejectedTile> {
  /// Guards against a double-tap firing [_dismiss] twice while the first
  /// call is still in flight (#380) — this row isn't built from the shared
  /// [PrimaryActionButton]/[SecondaryActionButton] family (a plain
  /// [TextButton], to keep this compact dismiss/fix row layout), so it needs
  /// its own local in-flight guard rather than inheriting theirs.
  bool _dismissing = false;
  bool _creating = false;

  @override
  Widget build(BuildContext context) {
    final op = widget.op;
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);

    final entityLabel = switch (op.entityType) {
      apiaryCounterEntityType => l10n.syncNeedsFixCounterLabel,
      stockDeclarationEntityType => l10n.syncNeedsFixDeclarationLabel,
      activityEntityType => l10n.syncNeedsFixActivityLabel,
      journeyEntityType => l10n.syncNeedsFixJourneyLabel,
      journeyPlanItemEntityType => l10n.syncNeedsFixJourneyPlanLabel,
      todoEntityType => l10n.syncNeedsFixTodoLabel,
      // apiaryEntityType, and the fallback for anything unrecognized.
      _ => l10n.syncNeedsFixApiaryLabel,
    };
    // An activity has no name of its own — only a wire type enum, which must
    // be localized before it is shown or the row reads "Activity change ·
    // harvest" (and identically so in Portuguese). An unknown/newer type
    // yields null and the row falls back to the plain entity label (#443).
    final recordName = op.entityType == activityEntityType
        ? (op.activityType == null
              ? null
              : activityTypeLabel(l10n, op.activityType!))
        : op.displayName;
    final counterName = op.counterType == null
        ? null
        : counterTypeLabel(l10n, op.counterType!);
    final title = counterName != null
        ? l10n.syncNeedsFixNamedCounterLabel(counterName)
        : recordName == null
        ? entityLabel
        : l10n.syncNeedsFixTitleWithName(entityLabel, recordName);
    // #426: never surface the server's raw validation text to the beekeeper.
    // It is English-only (breaks EN/PT i18n) and can embed internal DB
    // field/column names — a rejected journey once rendered
    // "default_attributes must be a JSON object", leaking the column name.
    // The raw text is therefore not even carried on RejectedOp; it stays in
    // the dead-letter row and the connector's log, for diagnostics only.
    // #443: the machine-readable half of the same detail — the `(field, code)`
    // pairs — IS safe, so it is mapped to app-owned EN/PT copy here, giving
    // back the specific guidance #426's blanket generic message threw away.
    // Anything unmapped still degrades to that generic message.
    //
    // #584: a rejection the client's own validation-parity pass predicted
    // BEFORE pushing (sync.md §9) reaches this the same way — the connector
    // synthesizes the identical `(field, code)` pairs — so it gets the same
    // specific guidance for free. Only the nothing-mapped wording differs:
    // that change was never sent, so "was rejected" would be wrong, and
    // `fallback` (the seam #443 left for this) says so instead.
    final parent = widget.refusedParent;
    final messages = parent != null
        ? [
            parent.entityType == journeyEntityType
                ? l10n.syncNeedsFixParentJourneyFirst
                : l10n.syncNeedsFixParentApiaryFirst,
          ]
        : localizedRejectionMessages(
            l10n,
            op.fieldIssues,
            fallback: op.errorCode == localValidationFailedCode
                ? l10n.syncNeedsFixLocalProblem
                : null,
          );
    final assigneeId = op.record['assignee_id'];
    final kept = _keptLines(
      context,
      op,
      assigneeId is String && assigneeId.isNotEmpty
          ? (ref.watch(memberNamesProvider).value ?? const {})[assigneeId]
          : null,
    );
    final notRecreated = !op.canCreateAgain
        ? null
        : switch (op.entityType) {
            apiaryEntityType => l10n.syncNeedsFixApiaryNotRecreated,
            journeyEntityType => l10n.syncNeedsFixJourneyNotRecreated,
            _ => null,
          };
    // Nothing is left to open for a record, or a parent, the server has not;
    // for an activity without its apiary; or for a new declaration that has
    // left the device, which the log cannot show.
    final canFix =
        parent != null ||
        !(op.isGone || op.parentDeleted) &&
            switch (op.entityType) {
              activityEntityType => op.activityApiaryId != null,
              stockDeclarationEntityType => !op.leftDevice,
              _ => true,
            };

    return Semantics(
      // Group the row as one container so a screen reader announces a
      // boundary between rows: this tile now emits several text nodes (title
      // + one per problem) plus two buttons whose labels ("Dismiss", "Fix")
      // are identical on every row, and without a container they all run
      // together into one flat list (WCAG 2.2 AA). `container` groups without
      // merging, so both buttons stay individually focusable and actionable.
      container: true,
      child: Card(
        key: Key('needs-fix-${op.id}'),
        margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 8, 8),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(
                    BrandIcons.rejected,
                    color: theme.colorScheme.error,
                    size: 22,
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(title, style: theme.textTheme.titleSmall),
                        const SizedBox(height: 2),
                        // One line per mapped field problem (localizedRejection
                        // Messages caps and de-duplicates them, and is never
                        // empty). Separate Text widgets rather than one joined
                        // string so each problem is its own semantics node for
                        // a screen reader (WCAG 2.2 AA).
                        for (final (i, message) in messages.indexed)
                          Padding(
                            padding: EdgeInsets.only(top: i == 0 ? 0 : 2),
                            child: Text(
                              message,
                              style: theme.textTheme.bodyMedium,
                            ),
                          ),
                        // One text, so one stop for a screen reader.
                        if (kept.isNotEmpty)
                          Padding(
                            padding: const EdgeInsets.only(top: 8),
                            child: SelectableText(
                              kept.join('\n'),
                              style: theme.textTheme.bodySmall,
                            ),
                          ),
                        if (notRecreated != null)
                          Padding(
                            padding: const EdgeInsets.only(top: 8),
                            child: Text(
                              notRecreated,
                              style: theme.textTheme.bodySmall,
                            ),
                          ),
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 4),
              // [OverflowBar], not a [Row]: at the 200% text scale the field
              // UX supports (FR-AX-1) "Dismiss" + "Fix" no longer fit side by
              // side on a 375pt phone, and a Row answers that by clipping the
              // Fix action behind an overflow stripe. The bar stacks them
              // instead, which is what a two-action group is supposed to do
              // when the text outgrows the row (#773).
              OverflowBar(
                alignment: MainAxisAlignment.end,
                spacing: 4,
                overflowAlignment: OverflowBarAlignment.end,
                overflowSpacing: 4,
                children: [
                  TextButton(
                    key: Key('needs-fix-dismiss-${op.id}'),
                    onPressed: _dismissing ? null : _dismiss,
                    child: Text(l10n.syncNeedsFixDismissAction),
                  ),
                  if (op.canCreateAgain)
                    SecondaryActionButton(
                      key: Key('needs-fix-create-again-${op.id}'),
                      fullWidth: false,
                      onPressed: _creating ? null : _createAgain,
                      icon: BrandIcons.create,
                      label: l10n.syncNeedsFixCreateAgainAction,
                    ),
                  if (canFix)
                    SecondaryActionButton(
                      key: Key('needs-fix-fix-${op.id}'),
                      fullWidth: false,
                      onPressed: () => _navigateToFix(context, parent ?? op),
                      icon: BrandIcons.edit,
                      label: l10n.syncNeedsFixFixAction,
                    ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _createAgain() async {
    if (_creating) return;
    setState(() => _creating = true);
    // Taken now: the card goes with the entry.
    final messenger = ScaffoldMessenger.of(context);
    final done = AppLocalizations.of(context).syncNeedsFixCreatedAgain;
    try {
      final repo = await ref.read(syncRejectedRepositoryProvider.future);
      await repo.createAgain(widget.op);
      showAppToast(messenger, done);
    } finally {
      if (mounted) setState(() => _creating = false);
    }
  }

  /// Asks before deleting the only copy of what the person typed.
  Future<bool> _confirmDismiss() async {
    final l10n = AppLocalizations.of(context);
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(l10n.syncNeedsFixDismissTitle),
        content: Text(l10n.syncNeedsFixDismissBody),
        actions: [
          TextButton(
            key: const Key('needs-fix-dismiss-cancel'),
            onPressed: () => Navigator.of(context).pop(false),
            child: Text(l10n.syncNeedsFixDismissCancelAction),
          ),
          TextButton(
            key: const Key('needs-fix-dismiss-confirm'),
            onPressed: () => Navigator.of(context).pop(true),
            child: Text(l10n.syncNeedsFixDismissAction),
          ),
        ],
      ),
    );
    return confirmed ?? false;
  }

  Future<void> _dismiss() async {
    if (_dismissing) return;
    if (widget.op.isOnlyCopy && !await _confirmDismiss()) return;
    if (!mounted) return;
    setState(() => _dismissing = true);
    try {
      final repo = await ref.read(syncRejectedRepositoryProvider.future);
      await repo.dismiss(widget.op.id);
    } finally {
      if (mounted) setState(() => _dismissing = false);
    }
  }
}

/// Where the "Fix" action sends each entity type (#379's fix plan item 5 —
/// see [SyncNeedsFixScreen]'s own class doc for the full rationale). Extracted
/// as a top-level function (not a method) so the routing decision itself is
/// easy to reason about independent of the tile's widget state.
///
/// The stock-declaration log is told it was opened from here (`from=needs-fix`),
/// so its Back returns to this list (#819). The other targets do not return
/// here: they open inside the shell, which has navigation and the needs-fix
/// badge, and their forms go to their own tab after saving.
void _navigateToFix(BuildContext context, RejectedOp op) {
  switch (op.entityType) {
    case journeyEntityType:
      // fixApiaryId doubles as the journey's own id for this entity type
      // (RejectedOp.fixApiaryId's doc).
      context.goNamed('journeyEdit', pathParameters: {'id': op.fixApiaryId});
    case journeyPlanItemEntityType:
      final journeyId = op.journeyId;
      if (journeyId == null) {
        // No edit screen of its own, and the owning journey id wasn't
        // available (a pre-existing dead-letter row, or a malformed
        // payload) — land on the Journeys tab rather than a dead end.
        context.go('/journeys');
      } else {
        context.goNamed('journeyDetail', pathParameters: {'id': journeyId});
      }
    case stockDeclarationEntityType:
      // A declaration has no per-record edit screen: the stock-declaration
      // log IS its editor, so "Fix" lands there and the beekeeper re-records
      // or deletes it. fixApiaryId is meaningless for this entity type (a
      // declaration is scoped to a registration number, not to an apiary).
      context.go('/stock-declarations?from=needs-fix');
    case todoEntityType:
      // fixApiaryId doubles as the todo's own id for this entity type too.
      context.goNamed('todoEdit', pathParameters: {'id': op.fixApiaryId});
    case activityEntityType:
      context.goNamed(
        'activityEdit',
        pathParameters: {
          'id': op.activityApiaryId!,
          'activityId': op.fixApiaryId,
        },
      );
    case apiaryCounterEntityType:
      // Counters are edited on the apiary's detail, not on its form (#644).
      context.goNamed('apiaryDetail', pathParameters: {'id': op.fixApiaryId});
    default:
      context.goNamed('apiaryEdit', pathParameters: {'id': op.fixApiaryId});
  }
}
