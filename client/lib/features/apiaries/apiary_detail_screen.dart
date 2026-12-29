import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/diagnostics/log.dart';
import '../../core/sync/powersync_schema.dart';
import '../../core/sync/retry_load.dart';
import '../../core/widgets/actions_speed_dial.dart';
import '../../core/widgets/app_toast.dart';
import '../../core/widgets/load_error_view.dart';
import '../../core/widgets/tap_target.dart';
import '../../core/widgets/unsaved_changes.dart';
import '../../features/activities/activities_repository.dart';
import '../../l10n/gen/app_localizations.dart';
import '../../routing/branch_local_navigation.dart';
import '../../theming/app_theme.dart';
import '../../theming/brand_dimens.dart';
import '../../theming/brand_icons.dart';
import '../../theming/brand_theme.dart';
import '../../theming/brand_widgets.dart';
import '../activities/activity_filters.dart';
import '../activities/activity_list_widgets.dart';
import '../history/history_section.dart';
import '../organization/organization_repository.dart';
import '../organization/registration_number.dart';
import '../sync/save_time_validation.dart';
import 'apiaries_repository.dart';
import 'counter_types.dart';

/// Read-focused apiary detail (FR-AP-7, #32): name, location, hive count and
/// notes (FR-AP-8, #196), matching the Melargil prototype's "Apiário
/// detalhe" screen shape — a dedicated view screen, distinct from the edit
/// form (apiary_form_screen.dart). Reachable from the list (list screen's
/// onTap) and, once the map screen lands (parallel #33 work), from there
/// too. Renders gracefully when optional fields (location, notes) are empty
/// (#32 AC). `location` now genuinely reflects the form-set coordinates
/// (#252 wires the form's write path through — this screen's own render
/// logic was already correct, it just had nothing to show before). The
/// optional free-text place label (#252, e.g. "Montargil") renders alongside
/// the coordinates when set. Editing happens via the FAB, which pushes the
/// existing form at `/apiaries/:id/edit`.
class ApiaryDetailScreen extends ConsumerWidget {
  const ApiaryDetailScreen({required this.apiaryId, super.key});

  final String apiaryId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    // A narrow per-id watch (HIGH finding) rather than the whole-org
    // apiariesStreamProvider: this screen only ever renders ONE apiary, so
    // watching the entire list just to firstWhere() it meant any write to
    // any OTHER apiary/counter in the org re-triggered this screen's full
    // rebuild+rescan. apiaryByIdProvider (apiaries_repository.dart) is a
    // family-keyed StreamProvider mirroring apiaryCountersProvider's
    // existing per-id pattern -- overridable in widget tests the same way.
    final apiaryAsync = ref.watch(apiaryByIdProvider(apiaryId));
    // Read directly (not just inside the `data:` branch below) so the
    // add-todo FAB can gate its own presence on the apiary actually having
    // loaded (#389 kept this gate as-is even though the full form's own
    // apiary picker no longer needs the NAME up front the way #52's
    // quick-create sheet's read-only chip did), without touching the other
    // two FABs' existing unconditional-render behavior.
    final apiary = apiaryAsync.value;

    return Scaffold(
      body: apiaryAsync.when(
        skipLoadingOnRefresh: !apiaryAsync.hasError,
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (err, _) => LoadErrorView(
          message: l10n.apiariesError,
          error: err,
          onRetry: () => retryLoad(ref, [
            apiariesRepositoryProvider,
            apiaryByIdProvider(apiaryId),
          ]),
        ),
        data: (apiary) {
          if (apiary == null) {
            // Deleted/not found (e.g. a stale deep link) — nothing sensible
            // to render; bounce back to the list rather than show a blank
            // detail page.
            // Where it bounces to follows branch_local_navigation.dart
            // (#666): an apiary opened from Home returns to Home.
            // Off-stage branches stay mounted, so only the live page
            // may bounce (see isLiveLocation).
            if (!isLiveLocation(context)) return const SizedBox.shrink();
            final gone = recordGoneLocation(
              from: branchLocationOf(context),
              ownerList: '/apiaries',
            );
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (context.mounted) context.go(gone);
            });
            return const SizedBox.shrink();
          }
          return _ApiaryDetailBody(apiary: apiary);
        },
      ),
      // A single "Actions" control (#347, FR-UX-1/FR-UX-2) that expands to the
      // actions valid for this apiary, replacing the previous stack of three
      // FABs. The options are built for the current scope: the add-todo option
      // only joins the list once the apiary has actually loaded — unlike
      // add-activity/edit, which only need [apiaryId].
      floatingActionButton: ActionsSpeedDial(
        actions: [
          // Contextual create-todo entry point (#52, FR-UX-2) — routes to
          // the full create form pre-selecting this apiary via
          // `?apiaryId=` (#389, replacing the old quick-create sheet, whose
          // read-only "For {name}" chip this apiary picker prefill now
          // supersedes).
          if (apiary != null)
            SpeedDialAction(
              key: const Key('apiary-detail-add-todo-button'),
              label: l10n.addTodo,
              icon: BrandIcons.create,
              onPressed: () => context.go('/todos/new?apiaryId=${apiary.id}'),
            ),
          // Add-activity entry point (#39, FR-AC-2): the natural place to log
          // an activity is right where the apiary itself already is. Only the
          // add flow — the activities LIST is #42/#43's scope.
          SpeedDialAction(
            key: const Key('apiary-detail-add-activity-button'),
            label: l10n.addActivityAction,
            icon: BrandIcons.create,
            onPressed: () => context.go('/apiaries/$apiaryId/activities/new'),
          ),
          SpeedDialAction(
            key: const Key('apiary-detail-edit-button'),
            label: l10n.editApiaryAction,
            icon: BrandIcons.edit,
            onPressed: () => context.go('/apiaries/$apiaryId/edit'),
          ),
        ],
      ),
    );
  }
}

class _ApiaryDetailBody extends StatelessWidget {
  const _ApiaryDetailBody({required this.apiary});

  final Apiary apiary;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);

    // Top-aligned, not centred (#787, FR-UX-1). On a phone this shape looks
    // identical either way — the header card, sections and history block
    // already overflow the body, so the scroll view fills it and the
    // alignment never applies. On a tablet it does apply, and centring left a
    // dead band under the header (measured 263 / 288.5 / 224px at 1024x1366)
    // while every list and form screen starts its content at the top.
    // `Align` without width/height factors fills the space exactly as
    // `Center` did, so only the vertical anchor moves; the 480px cap still
    // centres the column horizontally. Loading and error branches stay
    // centred — they sit outside this wrapper, in the `.when` above.
    return Align(
      alignment: Alignment.topCenter,
      child: ConstrainedBox(
        constraints: const BoxConstraints(
          maxWidth: BrandDimens.maxWidthContent,
        ),
        // Nothing scrolls under the floating button (#777).
        child: Padding(
          padding: EdgeInsets.only(bottom: BrandDimens.fabBandOf(context)),
          child: SingleChildScrollView(
            // The bottom inset is the shared reserved band, not a local 96
            // (#631): the last card here is the change history — the very thing
            // a "saved" toast is confirming — and 96 was narrower than the toast
            // measures at the larger text sizes the field UX supports, so the
            // toast clipped it.
            padding: EdgeInsets.fromLTRB(
              24,
              24,
              24,
              BrandDimens.scrollBottomInset - BrandDimens.fabBandOf(context),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                HeroCard(
                  key: const Key('apiary-detail-header'),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        apiary.name,
                        style: TextStyle(
                          fontFamily: AppTheme.displayFontFamily,
                          fontWeight: FontWeight.w600,
                          fontSize: 26,
                          color: context.brand.onHeroSurface,
                        ),
                      ),
                      const SizedBox(height: 12),
                      _LocationRow(apiary: apiary),
                      const SizedBox(height: 16),
                      // Keyed, so that an open editor and its draft do not move
                      // to the next apiary this page is reused for.
                      _CountersSection(
                        key: ValueKey(apiary.id),
                        apiary: apiary,
                      ),
                    ],
                  ),
                ),
                if (apiary.notes != null &&
                    apiary.notes!.trim().isNotEmpty) ...[
                  const SizedBox(height: 14),
                  Semantics(
                    label: l10n.apiaryNotesLabel,
                    child: NotesCard(
                      key: const Key('apiary-detail-notes'),
                      text: apiary.notes!,
                    ),
                  ),
                ],
                const SizedBox(height: 14),
                _ApiaryActivitiesSection(apiaryId: apiary.id),
                const SizedBox(height: 14),
                // This apiary's change history (#60, FR-HIS-1, history.md §8):
                // the per-entity timeline lives ON the entity's detail screen,
                // capped like the activities section above and linking out to
                // the full list for the same virtualization reason.
                HistorySection(
                  entityType: apiaryEntityType,
                  entityId: apiary.id,
                  onViewAll: () => context.go('/apiaries/${apiary.id}/history'),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// This apiary's activities (#42, FR-AC-5): filterable by type and date
/// range (combinable), offline over the local synced set — embedded
/// directly on the detail page rather than a separate pushed screen, per
/// #42's own AC ("the apiary detail page lists all activities for that
/// apiary"). Shares [ActivityFilterBar]/[ActivityListView] with #43's main
/// Activities tab (DRY); `showApiary: false` there since this screen IS the
/// apiary context already. [ActivityListView.shrinkWrap]s its list — the
/// outer `SingleChildScrollView` above already owns the page's scrolling, so
/// this section can't also be an unbounded scrollable.
///
/// Because a `shrinkWrap`ped list can't lazily virtualize (it builds every
/// row up front), the embedded preview is capped at [_previewLimit]: over
/// many seasons an apiary accumulates hundreds of activities, and rebuilding
/// all of them on every filter change or sync write is wasteful. Beyond the
/// cap the section links to the full, properly-virtualized per-apiary list
/// (`/apiaries/:id/activities`, apiary_activities_screen.dart) — which still
/// satisfies #42's "lists all activities for that apiary" AC.
class _ApiaryActivitiesSection extends ConsumerWidget {
  const _ApiaryActivitiesSection({required this.apiaryId});

  /// How many activities the embedded preview renders before deferring the
  /// rest to the full per-apiary list.
  static const _previewLimit = 5;

  final String apiaryId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    final type = ref.watch(activityTypeFilterProvider(apiaryId));
    final dateRange = ref.watch(activityDateRangeFilterProvider(apiaryId));
    final viewModel = ref.watch(
      activitiesViewModelProvider((scope: apiaryId, apiaryId: apiaryId)),
    );

    return Container(
      key: const Key('apiary-detail-activities-section'),
      decoration: BoxDecoration(
        color: context.brand.cardColor,
        border: Border.all(color: context.brand.cardBorder),
        borderRadius: BorderRadius.circular(16),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SectionHeader(
            l10n.activitiesTitle,
            padding: const EdgeInsets.fromLTRB(16, 14, 16, 0),
          ),
          ActivityFilterBar(
            type: type,
            dateRange: dateRange,
            onTypeChanged: (v) =>
                ref.read(activityTypeFilterProvider(apiaryId).notifier).state =
                    v,
            onDateRangeChanged: (v) =>
                ref
                        .read(
                          activityDateRangeFilterProvider(apiaryId).notifier,
                        )
                        .state =
                    v,
          ),
          ActivityListView(
            viewModel: viewModel,
            onRetry: () => retryLoad(ref, [
              activitiesRepositoryProvider,
              activitiesByApiaryProvider(apiaryId),
            ]),
            emptyText: l10n.apiaryActivitiesEmpty,
            shrinkWrap: true,
            maxItems: _previewLimit,
            onViewAll: () => context.go('/apiaries/$apiaryId/activities'),
          ),
          const SizedBox(height: 8),
        ],
      ),
    );
  }
}

class _LocationRow extends ConsumerWidget {
  const _LocationRow({required this.apiary});

  final Apiary apiary;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final color = context.brand.onHeroSurfaceMuted;
    // Location (#252): the repository's Apiary model now carries
    // locationLon/locationLat (threaded through the local schema/repository
    // the same way notes was threaded here by #196) — render the formatted
    // coordinates when set, the honest "not set" empty state otherwise. No
    // mini-map here (out of scope for this row — the full map view,
    // apiary_map_screen.dart, is reachable from the list's map toggle).
    final locationText = apiary.hasLocation
        ? l10n.apiaryLocationValue(
            apiary.locationLat!.toStringAsFixed(5),
            apiary.locationLon!.toStringAsFixed(5),
          )
        : l10n.apiaryLocationNotSet;

    // FR-AP-9 (#296): the organization is read from its own provider
    // (REST-backed, locally cached), not from the synced apiaries slice —
    // the default lives on the organization because the authority issues one
    // number per BEEKEEPER. A null/loading organization simply yields no
    // number, the same as an unset one.
    final orgDefault = ref
        .watch(organizationProvider)
        .value
        ?.registrationNumber;
    final registrationNumber = effectiveRegistrationNumber(
      apiaryOverride: apiary.registrationNumber,
      organizationDefault: orgDefault,
    );
    final isNumberInherited = isRegistrationNumberInherited(
      apiaryOverride: apiary.registrationNumber,
      organizationDefault: orgDefault,
    );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          key: const Key('apiary-detail-location'),
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.location_on_outlined, size: 17, color: color),
            const SizedBox(width: 6),
            Flexible(
              child: Text(
                locationText,
                style: theme.textTheme.bodyMedium?.copyWith(color: color),
              ),
            ),
          ],
        ),
        if (apiary.placeLabel != null &&
            apiary.placeLabel!.trim().isNotEmpty) ...[
          const SizedBox(height: 4),
          Row(
            key: const Key('apiary-detail-place-label'),
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.place_outlined, size: 17, color: color),
              const SizedBox(width: 6),
              Flexible(
                child: Text(
                  apiary.placeLabel!,
                  style: theme.textTheme.bodyMedium?.copyWith(color: color),
                ),
              ),
            ],
          ),
        ],
        // Registration number (FR-AP-9, #296): the EFFECTIVE number —
        // the apiary's own override when set, otherwise the organization's
        // default — resolved through registration_number.dart so this screen
        // never reads either half alone. Inherited values are marked, so a
        // beekeeper can tell "this apiary has its own number" from "this
        // apiary uses the organization's". Absent entirely when neither is
        // set: the field is advisory, and an empty one is not a gap to nag
        // about.
        if (registrationNumber != null) ...[
          const SizedBox(height: 4),
          Row(
            key: const Key('apiary-detail-registration-number'),
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.badge_outlined, size: 17, color: color),
              const SizedBox(width: 6),
              Flexible(
                child: Text(
                  isNumberInherited
                      ? '${l10n.apiaryRegistrationNumberLabel}: $registrationNumber '
                            '(${l10n.apiaryRegistrationNumberInherited})'
                      : '${l10n.apiaryRegistrationNumberLabel}: $registrationNumber',
                  style: theme.textTheme.bodyMedium?.copyWith(color: color),
                ),
              ),
            ],
          ),
        ],
      ],
    );
  }
}

/// The apiary's typed counters (#256/#346, FR-AP-7, D-20), managed
/// generically over the known set (counter_types.dart) — matching the
/// Melargil prototype's "Apiário detalhe" counters block (tappable value
/// cards + an inline stepper editor + an "add a counter" action):
///
///   - the HIVES counter always displays — 0 when no counter row exists —
///     sourced from [Apiary.hiveCount] (already the counters-backed value,
///     apiaries_repository.dart), so it renders synchronously with the rest
///     of the header and its text/key stay byte-identical to the pre-#256
///     badge (the e2e's "12 hives"/"No hives" assertions);
///   - every OTHER known type renders only when a counter row exists for
///     this apiary ([apiaryCountersProvider]); types this client version has
///     no label for are skipped ([counterValueLabel] returns null). Adding a
///     future countable is a constants-and-strings append — no changes here.
///
/// Every card is tappable to edit its value (#346 AC): tapping opens an
/// inline stepper (−/value/+ with a direct-entry number field) that writes
/// the new value through [ApiariesRepository.setCounter] — an
/// `apiary_counter` op on the offline-sync path, history-tracked server-side
/// (FR-HIS). An "add counter" action opens a type picker over the addable
/// known set (known types minus hive, which is always present, minus types
/// that already have a row) so `UNIQUE(apiary_id, counter_type)` can never be
/// violated. Local UI state only (which card is being edited, its draft
/// value) lives in the widget; the persisted write goes through the
/// repository, keeping business logic out of the widget.
///
/// While the counter rows are still loading (or errored), only the hives
/// card shows — no spinner: the extra cards are progressive enhancement, and
/// the always-on hives card already covers the screen's primary content
/// (also keeps widget tests' pumpAndSettle safe — an indefinite spinner
/// would never settle in the PowerSync-less test environment).
class _CountersSection extends ConsumerStatefulWidget {
  const _CountersSection({required this.apiary, super.key});

  final Apiary apiary;

  @override
  ConsumerState<_CountersSection> createState() => _CountersSectionState();
}

class _CountersSectionState extends ConsumerState<_CountersSection> {
  /// The counter type currently open in the inline editor, or null when no
  /// editor is showing. Local UI state — the persisted value lives in the
  /// repository/counter rows, not here.
  String? _editingType;
  final _valueController = TextEditingController();
  bool _saving = false;

  /// The stored value at the moment the editor opened — the baseline
  /// [_maybeCloseEditor] compares the draft against to decide whether
  /// collapsing needs a discard confirmation (#393).
  int _openedValue = 0;

  @override
  void dispose() {
    _valueController.dispose();
    super.dispose();
  }

  void _openEditor(String counterType, int currentValue) {
    setState(() {
      _editingType = counterType;
      _valueController.text = '$currentValue';
      _openedValue = currentValue;
    });
  }

  void _closeEditor() => setState(() => _editingType = null);

  /// Tapping the same counter card again while its editor is open collapses
  /// it (#393) — mirroring the card's role as the editor's own toggle rather
  /// than a one-way "open" action. Prompts for confirmation only when the
  /// draft actually differs from the value the editor opened with; an
  /// unchanged draft (or the freshly-opened add-counter case, whose
  /// [_openedValue] is 0) collapses immediately.
  Future<void> _maybeCloseEditor() async {
    if (_saving) return;
    if (_typedValue == _openedValue) {
      _closeEditor();
      return;
    }
    final discard = await showDiscardChangesDialog(context);
    if (discard && mounted) _closeEditor();
  }

  /// What the field says. Digits too long to parse count as above any limit,
  /// never as 0 (#644).
  num get _typedValue {
    final text = _valueController.text.trim();
    if (text.isEmpty) return 0;
    return int.tryParse(text) ?? double.infinity;
  }

  int get _draftValue {
    final n = _typedValue;
    if (n is! int || n < 0) return 0;
    return n;
  }

  /// The save-time check of [value] (#644, D-12).
  SaveTimeFieldErrors _check(num value) => SaveTimeFieldErrors.check(
    ApiariesRepository.draftForCounter(
      apiaryId: widget.apiary.id,
      counterType: _editingType!,
      value: value,
    ),
    columns: const {'value'},
  );

  void _bumpBy(int delta) {
    if (_typedValue is! int) return;
    final next = (_draftValue + delta).clamp(0, 1 << 30);
    _valueController.text = '$next';
  }

  Future<void> _save() async {
    final type = _editingType;
    if (type == null || _check(_typedValue).isNotEmpty) return;
    final messenger = ScaffoldMessenger.of(context);
    final l10n = AppLocalizations.of(context);
    setState(() => _saving = true);
    try {
      final repo = await ref.read(apiariesRepositoryProvider.future);
      await repo.setCounter(widget.apiary.id, type, _draftValue);
      if (!mounted) return;
      setState(() {
        _saving = false;
        _editingType = null;
      });
    } catch (e, st) {
      appLog('apiary save failed', name: 'apiaries', error: e, stackTrace: st);
      if (!mounted) return;
      setState(() => _saving = false);
      showAppToast(messenger, l10n.apiarySaveError);
    }
  }

  Future<void> _pickCounterToAdd(List<String> addable) async {
    final selected = await showModalBottomSheet<String>(
      context: context,
      builder: (_) => _AddCounterSheet(addableTypes: addable),
    );
    if (!mounted || selected == null) return;
    // Open the editor at 0 so the user sets the initial value; saving creates
    // the row (setCounter upserts), so UNIQUE is preserved.
    _openEditor(selected, 0);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final apiary = widget.apiary;
    final counters = ref.watch(apiaryCountersProvider(apiary.id));
    final rows = counters.value ?? const <ApiaryCounter>[];

    // The types that already have a row (hive is always considered present —
    // it renders unconditionally from [Apiary.hiveCount]).
    final present = <String>{
      counterTypeHive,
      for (final c in rows) c.counterType,
    };
    // Addable = known, non-hive types this client can label that don't yet
    // have a row — the add-counter picker's options, respecting UNIQUE.
    final addable = <String>[
      for (final type in knownCounterTypes)
        if (type != counterTypeHive &&
            !present.contains(type) &&
            counterTypeLabel(l10n, type) != null)
          type,
    ];

    final others = <ApiaryCounter>[
      for (final counter in rows)
        if (counter.counterType != counterTypeHive &&
            counterValueLabel(l10n, counter.counterType, counter.value) != null)
          counter,
    ];

    return Column(
      key: const Key('apiary-detail-counters-section'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Wrap(
          spacing: 10,
          runSpacing: 10,
          children: [
            _CounterCard(
              key: const Key('apiary-detail-hive-count'),
              label: l10n.hiveCountValue(apiary.hiveCount),
              onTap: () => _editingType == counterTypeHive
                  ? _maybeCloseEditor()
                  : _openEditor(counterTypeHive, apiary.hiveCount),
            ),
            for (final counter in others)
              _CounterCard(
                key: Key('apiary-detail-counter-${counter.counterType}'),
                label: counterValueLabel(
                  l10n,
                  counter.counterType,
                  counter.value,
                )!,
                onTap: () => _editingType == counter.counterType
                    ? _maybeCloseEditor()
                    : _openEditor(counter.counterType, counter.value),
              ),
          ],
        ),
        if (_editingType != null) ...[
          const SizedBox(height: 12),
          _CounterEditor(
            typeLabel: counterTypeLabel(l10n, _editingType!) ?? _editingType!,
            controller: _valueController,
            saving: _saving,
            onDecrement: () => setState(() => _bumpBy(-1)),
            onIncrement: _check(_typedValue + 1).isEmpty
                ? () => setState(() => _bumpBy(1))
                : null,
            onSave: _check(_typedValue).isEmpty ? _save : null,
            onChanged: () => setState(() {}),
          ),
          if (_check(_typedValue).messageFor(l10n, 'value') case final problem?)
            Padding(
              padding: const EdgeInsets.only(top: 6, left: 12),
              child: Semantics(
                liveRegion: true,
                child: Text(
                  problem,
                  key: const Key('apiary-counter-edit-error'),
                  style: TextStyle(
                    fontFamily: AppTheme.bodyFontFamily,
                    fontWeight: FontWeight.w600,
                    fontSize: 14,
                    color: context.brand.onHeroSurface,
                  ),
                ),
              ),
            ),
        ],
        if (counters.hasError && !counters.hasValue && !counters.isLoading) ...[
          const SizedBox(height: 12),
          // Its own surface: the view's colours are not made for the hero card.
          Material(
            color: Theme.of(context).colorScheme.surface,
            borderRadius: BorderRadius.circular(14),
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: LoadErrorView(
                compact: true,
                message: l10n.apiaryCountersLoadError,
                error: counters.error,
                onRetry: () => retryLoad(ref, [
                  apiariesRepositoryProvider,
                  apiaryCountersProvider(apiary.id),
                ]),
              ),
            ),
          ),
        ],
        // Only over counters that were read: adding one that is already
        // stored would overwrite its value.
        if (counters.hasValue && addable.isNotEmpty) ...[
          const SizedBox(height: 12),
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              key: const Key('apiary-detail-add-counter-button'),
              style: TextButton.styleFrom(
                foregroundColor: context.brand.onHeroSurface,
                minimumSize: const Size(kMinTapTarget, kMinTapTarget),
              ),
              onPressed: () => _pickCounterToAdd(addable),
              icon: const Icon(BrandIcons.create),
              label: Text(l10n.apiaryAddCounterAction),
            ),
          ),
        ],
      ],
    );
  }
}

/// One tappable counter value card (Melargil prototype's counter tile): the
/// visual shape of the original hive-count badge, now a button that opens the
/// inline value editor. 44x44 minimum tap target (D-18, gloves-friendly).
class _CounterCard extends StatelessWidget {
  const _CounterCard({required this.label, required this.onTap, super.key});

  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final brand = context.brand;
    return Semantics(
      button: true,
      label: label,
      child: Material(
        color: brand.onHeroSurface.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(14),
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(14),
          child: ConstrainedBox(
            constraints: const BoxConstraints(
              minHeight: kMinTapTarget,
              minWidth: kMinTapTarget,
            ),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              child: Center(
                widthFactor: 1,
                child: Text(
                  label,
                  style: TextStyle(
                    fontFamily: AppTheme.bodyFontFamily,
                    fontWeight: FontWeight.w700,
                    fontSize: 16,
                    color: brand.onHeroSurface,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// The inline stepper editor for one counter's value (#346, Melargil
/// prototype's −/value/+/OK row): a decrement button, a direct-entry number
/// field (so a big jump doesn't need dozens of taps — and so the e2e can type
/// a value), an increment button, and a save action. Purely presentational —
/// it reports intent up to [_CountersSectionState], which owns the draft
/// value and the persisted write.
class _CounterEditor extends StatelessWidget {
  const _CounterEditor({
    required this.typeLabel,
    required this.controller,
    required this.saving,
    required this.onDecrement,
    required this.onIncrement,
    required this.onSave,
    required this.onChanged,
  });

  final String typeLabel;
  final TextEditingController controller;
  final bool saving;
  final VoidCallback onDecrement;
  final VoidCallback? onIncrement;
  final VoidCallback? onSave;
  final VoidCallback onChanged;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final brand = context.brand;
    return Container(
      key: const Key('apiary-detail-counter-editor'),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: brand.onHeroSurface.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(14),
      ),
      child: Row(
        children: [
          Expanded(
            child: Text(
              typeLabel,
              style: TextStyle(
                fontFamily: AppTheme.bodyFontFamily,
                fontWeight: FontWeight.w600,
                fontSize: 14,
                color: brand.onHeroSurface,
              ),
            ),
          ),
          IconButton(
            key: const Key('apiary-counter-decrement'),
            tooltip: l10n.counterDecrementLabel,
            constraints: const BoxConstraints(
              minWidth: kMinTapTarget,
              minHeight: kMinTapTarget,
            ),
            onPressed: saving ? null : onDecrement,
            icon: Icon(Icons.remove, color: brand.onHeroSurface),
          ),
          SizedBox(
            width: 64,
            // The type name already renders at the row's left (#393) — a
            // second, redundant floating label on this 64px field truncates
            // unreadably ("Hi..."). `InputDecoration.labelText` combined with
            // `floatingLabelBehavior: never` looked like the fix (keep the
            // label out of view but still reachable via
            // `InputDecoration.labelText`'s semantics), but it isn't: once
            // the field holds text — which it always does here, since
            // [_CountersSectionState._openEditor] pre-fills it with the
            // current value, even "0" — InputDecorator's `_shouldShowLabel`
            // goes false (never-floating + non-empty content), which drives
            // the label's `AnimatedOpacity` to 0. An opacity-0 subtree is
            // EXCLUDED from the semantics tree by default in Flutter unless
            // `alwaysIncludeSemantics` is set (not exposed via
            // `InputDecoration`) — so the accessible name silently vanished
            // the moment the editor opened, which is exactly what timed out
            // the e2e's `getByLabel("Hives")` on PR #400 (#393 regression).
            // An explicit [Semantics] label sidesteps InputDecorator's
            // visibility-linked semantics entirely: it stays on the merged
            // node regardless of what the (now label-less) decoration paints.
            child: Semantics(
              label: typeLabel,
              child: TextField(
                key: const Key('apiary-counter-edit-field'),
                controller: controller,
                enabled: !saving,
                onChanged: (_) => onChanged(),
                textAlign: TextAlign.center,
                keyboardType: TextInputType.number,
                inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                style: TextStyle(
                  fontFamily: AppTheme.bodyFontFamily,
                  fontWeight: FontWeight.w700,
                  fontSize: 18,
                  // The field paints its own fill, not the hero's plum.
                  color: Theme.of(context).colorScheme.onSurface,
                ),
                decoration: const InputDecoration(isDense: true),
              ),
            ),
          ),
          IconButton(
            key: const Key('apiary-counter-increment'),
            tooltip: l10n.counterIncrementLabel,
            constraints: const BoxConstraints(
              minWidth: kMinTapTarget,
              minHeight: kMinTapTarget,
            ),
            onPressed: saving ? null : onIncrement,
            icon: Icon(BrandIcons.create, color: brand.onHeroSurface),
          ),
          const SizedBox(width: 4),
          TextButton(
            key: const Key('apiary-counter-save'),
            style: TextButton.styleFrom(
              foregroundColor: brand.onHeroSurface,
              minimumSize: const Size(kMinTapTarget, kMinTapTarget),
            ),
            onPressed: saving ? null : onSave,
            child: Text(l10n.saveButton),
          ),
        ],
      ),
    );
  }
}

/// The add-counter type picker (#346 AC): a modal sheet listing the addable
/// known counter types. Pops the chosen type string (or null on dismiss).
/// The caller only ever passes types that don't yet have a row, so picking
/// one can never violate `UNIQUE(apiary_id, counter_type)`.
class _AddCounterSheet extends StatelessWidget {
  const _AddCounterSheet({required this.addableTypes});

  final List<String> addableTypes;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SectionHeader(
              l10n.apiaryAddCounterTitle,
              padding: const EdgeInsets.fromLTRB(20, 12, 20, 8),
            ),
            if (addableTypes.isEmpty)
              EmptyState(
                message: l10n.apiaryNoCountersToAdd,
                icon: BrandIcons.apiary,
                compact: true,
              )
            else
              for (final type in addableTypes)
                ListTile(
                  key: Key('apiary-add-counter-option-$type'),
                  title: Text(counterTypeLabel(l10n, type) ?? type),
                  onTap: () => Navigator.of(context).pop(type),
                ),
          ],
        ),
      ),
    );
  }
}
