import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/sync/retry_load.dart';
import '../../core/widgets/load_error_view.dart';
import '../../core/widgets/option_row.dart';
import '../../l10n/gen/app_localizations.dart';
import '../../theming/brand_dimens.dart';
import '../../theming/brand_icons.dart';
import '../../theming/brand_theme.dart';
import '../../theming/brand_widgets.dart';
import '../members/member_display.dart';
import '../members/members_repository.dart';

/// The todo assignee picker (#293, FR-TD-1) — a single-select list of the
/// caller's org roster ([memberNamesProvider], `user_id -> display name`,
/// members_repository.dart's own online-fetch + session-cache, empty
/// offline/pre-first-fetch), same `Semantics(button/selected/label)` row
/// shape as [TodoApiaryPickerField] (todo_apiary_picker_field.dart), plus an
/// explicit "Unassigned" clear row (#293 AC: "set, change, or clear").
///
/// Two edge cases this widget deliberately handles rather than just
/// rendering whatever the roster happens to contain:
///
/// - An EMPTY roster (offline, or the org roster hasn't loaded yet) still
///   shows the "Unassigned" row — an existing assignee can always be
///   cleared offline, even though no OTHER member can be picked until the
///   roster is available.
/// - A currently-selected [selectedAssigneeId] that ISN'T (yet, or anymore)
///   in [memberNamesProvider]'s map still renders its own row, labeled with
///   a short id fragment (mirrors todo_display.dart's `todoAssigneeLabel`
///   fallback) rather than disappearing from the list — so the picker never
///   silently shows a blank/missing selection for a real, already-set
///   assignee.
class TodoAssigneePickerField extends ConsumerWidget {
  const TodoAssigneePickerField({
    required this.selectedAssigneeId,
    required this.onChanged,
    super.key,
  });

  /// Null when the todo is unassigned (FR-TD-1's own default).
  final String? selectedAssigneeId;
  final ValueChanged<String?> onChanged;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final memberNamesAsync = ref.watch(memberNamesProvider);

    return LabeledField(
      label: l10n.todoAssigneeFieldLabel,
      // A GROUP, not one control: a roster of selectable rows that each
      // announce their own member name (#629).
      labelsChild: false,
      child: memberNamesAsync.when(
        skipLoadingOnRefresh: !memberNamesAsync.hasError,
        loading: () => const Padding(
          padding: EdgeInsets.all(16),
          child: Center(child: CircularProgressIndicator()),
        ),
        // Says so, and keeps the list: "Unassigned" and the current assignee
        // still work.
        error: (error, _) => Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            LoadErrorView(
              compact: true,
              message: l10n.todoAssigneeLoadError,
              error: error,
              onRetry: () => retryLoad(ref, [memberNamesProvider]),
            ),
            const SizedBox(height: 8),
            _RosterList(
              l10n: l10n,
              theme: theme,
              memberNames: const {},
              loadFailed: true,
              selectedAssigneeId: selectedAssigneeId,
              onChanged: onChanged,
            ),
          ],
        ),
        data: (memberNames) => _RosterList(
          l10n: l10n,
          theme: theme,
          memberNames: memberNames,
          selectedAssigneeId: selectedAssigneeId,
          onChanged: onChanged,
        ),
      ),
    );
  }
}

class _RosterList extends StatelessWidget {
  const _RosterList({
    required this.l10n,
    required this.theme,
    required this.memberNames,
    required this.selectedAssigneeId,
    required this.onChanged,
    this.loadFailed = false,
  });

  final bool loadFailed;
  final AppLocalizations l10n;
  final ThemeData theme;
  final Map<String, String> memberNames;
  final String? selectedAssigneeId;
  final ValueChanged<String?> onChanged;

  @override
  Widget build(BuildContext context) {
    // Every roster name is sanitized before it becomes a row label (#582,
    // NFR-SEC-1) — this is the one place the map's values are rendered
    // directly rather than through `todoAssigneeLabel`, so it needs the same
    // filter (member_display.dart's `sanitizedMemberName`). A name left with
    // nothing readable takes the same short-id label a missing one does,
    // rather than vanishing from the picker and becoming unassignable.
    final entries = <String, String>{
      for (final entry in memberNames.entries)
        entry.key:
            sanitizedMemberName(entry.value) ??
            l10n.todoAssigneeUnknown(shortMemberId(entry.key)),
    };
    final selected = selectedAssigneeId;
    if (selected != null &&
        selected.isNotEmpty &&
        !entries.containsKey(selected)) {
      entries[selected] = l10n.todoAssigneeUnknown(shortMemberId(selected));
    }

    final brand = context.brand;
    return Container(
      key: const Key('todo-assignee-list'),
      constraints: const BoxConstraints(maxHeight: 280),
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        color: brand.cardColor,
        border: Border.all(color: brand.cardBorder),
        borderRadius: BrandDimens.borderCard,
      ),
      child: ListView(
        shrinkWrap: true,
        children: [
          OptionRow(
            key: const Key('todo-assignee-option-none'),
            label: l10n.todoAssigneeUnassigned,
            mode: OptionRowMode.singleSelect,
            selected: selected == null || selected.isEmpty,
            onTap: () => onChanged(null),
          ),
          if (entries.isEmpty && !loadFailed)
            EmptyState(
              key: const Key('todo-assignee-empty'),
              message: l10n.todoAssigneeNoneAvailable,
              icon: BrandIcons.member,
              compact: true,
            )
          else
            for (final entry in entries.entries) ...[
              Divider(height: 1, color: brand.cardBorder),
              OptionRow(
                key: Key('todo-assignee-option-${entry.key}'),
                label: entry.value,
                mode: OptionRowMode.singleSelect,
                selected: selected == entry.key,
                onTap: () => onChanged(entry.key),
              ),
            ],
        ],
      ),
    );
  }
}
