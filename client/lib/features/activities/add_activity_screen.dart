import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/diagnostics/log.dart';
import '../../core/l10n/locale_formatting.dart';
import '../../core/l10n/localized_number_input.dart';
import '../../core/sync/retry_load.dart';
import '../../core/widgets/app_toast.dart';
import '../../core/widgets/character_limit.dart';
import '../../core/widgets/field_action_button.dart';
import '../../core/widgets/field_error.dart';
import '../../core/widgets/large_text.dart';
import '../../core/widgets/load_error_view.dart';
import '../../core/widgets/tap_target.dart';
import '../../core/widgets/unsaved_changes.dart';
import '../../l10n/gen/app_localizations.dart';
import '../../routing/branch_local_navigation.dart';
import '../../theming/brand_dimens.dart';
import '../../theming/brand_icons.dart';
import '../../theming/brand_widgets.dart';
import '../apiaries/apiaries_repository.dart';
import '../journeys/journey_matching.dart';
import '../journeys/journey_picker.dart';
import '../journeys/journey_quick_create_sheet.dart';
import '../journeys/journeys_repository.dart';
import '../organization/organization_repository.dart';
import 'activities_repository.dart';
import 'activity_attributes.dart';
import 'activity_types.dart';

/// Add an activity to [apiaryId] (#39, FR-AC-2), or — when [activityId] is
/// given — edit an existing one (#40, FR-AC-3): select the activity type,
/// fill in an attribute form that ADAPTS to the selected type (only that
/// type's own fields, driven by activity_types.dart/activity_attributes.dart
/// — the same registry the server's api/types.go mirrors), and save.
/// Mirrors apiary_form_screen.dart's own single-screen create/edit pattern
/// ([isEdit]) rather than a separate edit widget, so the adaptive form/
/// validation logic has exactly one implementation for both flows. Delete
/// (#41, FR-AC-4) rides along here too, as a destructive action only shown
/// in edit mode — mirroring [ApiaryFormScreen]'s own delete-button-on-the-
/// edit-form placement, since there is no activities LIST screen yet
/// (#42/#43) to host a swipe-to-delete affordance instead.
///
/// Offline-first (FR-OF-1/Q-SYNC): every write goes straight to the local
/// store via [ActivitiesRepository] — queued for the write-back seam like
/// every other local-first write in this app (apiary_form_screen.dart's own
/// doc comment) — never a direct REST call. Attribution (FR-TEN-2:
/// "recorded against the user who performed it") is derived server-side
/// from the caller's token once the queued write reconciles, not from
/// anything this screen sends.
class AddActivityScreen extends ConsumerStatefulWidget {
  const AddActivityScreen({
    required this.apiaryId,
    this.activityId,
    this.returnLocation,
    super.key,
  });

  final String apiaryId;

  /// Null for add (#39); the activity being edited/deleted for edit (#40/#41).
  final String? activityId;

  /// Where a successful save (or, in edit mode, delete) lands the user.
  /// Defaults to the apiary detail page — right for every entry point under
  /// the apiaries branch, where that page is exactly where the user came
  /// from. The Activities tab's own quick-add (#634,
  /// new_activity_flow_screen.dart) passes `/activities` instead: the user
  /// started on that tab, so sending them to a different one on save would
  /// switch the tab under them — the cross-branch trap app_router.dart
  /// documents. Only the create flow reaches this screen with a non-default
  /// value today; the delete path honours it too rather than encoding the
  /// asymmetry.
  final String? returnLocation;

  /// The post-save/post-delete destination — [returnLocation] when given,
  /// the apiary detail page otherwise.
  String get effectiveReturnLocation => returnLocation ?? '/apiaries/$apiaryId';

  bool get isEdit => activityId != null;

  @override
  ConsumerState<AddActivityScreen> createState() => _AddActivityScreenState();
}

/// Whether the user has explicitly interacted with the #46 journey picker
/// for the currently-selected activity type — see
/// [_AddActivityScreenState._journeyTouch]'s own doc comment.
enum _JourneyTouch { none, deselected, selected }

class _AddActivityScreenState extends ConsumerState<AddActivityScreen>
    with UnsavedChangesMixin {
  final _formKey = GlobalKey<FormState>();

  String _selectedType = activityTypeHarvest;
  DateTime _occurredAt = DateTime.now();
  bool _busy = false;

  /// Set when the record to edit could not be shown. There is then no form:
  /// saving an empty one would write blanks over the record (#1077).
  Object? _loadError;
  bool _notOnDevice = false;

  // --- Journey attachment (#46/#387, FR-JO-1, D-21) — rendered in BOTH
  // create and edit mode as of #387: linking/moving/removing an activity's
  // journey on edit is a supported action (activities_repository.dart's own
  // doc comment on why journey_id is no longer immutable there).
  //
  // _journeyTouch tracks whether the user has EXPLICITLY interacted with the
  // picker for the CURRENT _selectedType — while `none` (create mode's
  // initial state), the effective selection is always re-derived from the
  // live matching query (auto-select/auto-match-miss); once the user
  // deselects or picks/creates a journey, that explicit choice sticks until
  // the activity type changes again (a type change invalidates any prior
  // match/choice, since a journey's main_activity_type must match — see the
  // type dropdown's onChanged). Edit mode's INITIAL state is never `none` —
  // _loadExistingInner sets it to `selected`/`deselected` directly from the
  // activity's STORED journey_id, never an auto-match (#387 design: "no
  // auto-match surprises on edit" — the stored link only ever changes via an
  // explicit user action).
  _JourneyTouch _journeyTouch = _JourneyTouch.none;
  String? _manualJourneyId;
  // #440/D-31: true only while the effective selection is a journey the user
  // picked from the picker's "attach to a journey that didn't plan this
  // apiary" relaxed list — [_save] then adds this apiary to that journey's
  // plan (JourneysRepository.addApiaryToPlan). Reset to false alongside every
  // _manualJourneyId reset (deselect / remove / inline-create / activity-type
  // change) so it can never carry over to an unrelated selection, and never
  // set for an ordinary planned match (open or closed) — see
  // JourneyPickerSelected.addCurrentApiaryToPlan's own doc comment.
  bool _attachGrowsPlan = false;
  // Only set right after an inline create (journey_quick_create_sheet.dart) —
  // covers the brief window before the local store's own live query
  // (journeyMatchesProvider) necessarily catches up with the just-written
  // row, so the "attached to" summary never shows a raw id/blank in between.
  String? _manualJourneyNameFallback;
  // The activity's journey_id AND the loaded journey's own name at the
  // moment _loadExistingInner ran (#387, edit mode only — stays null for a
  // brand-new activity) — a STABLE snapshot, unlike _manualJourneyNameFallback
  // (which the picker/type-change flows reset as the user interacts).
  // [_originalJourneyId] is _save()'s diff baseline for "did the user
  // actually change the attachment" (only then does the relink confirm
  // dialog show); [_originalJourneyName] is the display fallback for a
  // stored journey that [_journeyAttachmentSection]'s live matching query no
  // longer surfaces (closed since, or the journey's own type/plan changed
  // out from under it) — showing its name rather than a blank, since the
  // link itself is still very much there until the user explicitly changes
  // it.
  String? _originalJourneyId;
  String? _originalJourneyName;
  List<Journey> _lastKnownJourneyMatches = const [];
  // The id of the journey [_applyJourneyDefaults] last ran for (#386) — a
  // create-only prefill-once guard: an auto-selected journey's defaults are
  // applied the first time it becomes effective, then never re-applied on a
  // later rebuild of the SAME journey (prefill only fills blanks, so a
  // re-run would be harmless, but skipping it avoids redundant work every
  // build). Reset to null whenever the effective journey could change to a
  // DIFFERENT one that should get its own fresh prefill: an activity-type
  // change (the auto-match resets entirely) or an explicit pick/inline
  // create (set directly to the new id there instead).
  String? _lastPrefilledJourneyId;

  // One controller per possible attribute key across every type (#38's
  // FR-AC-1 schema) — only the ones relevant to [_selectedType] are shown
  // and read at save time (_buildAttributes), so stale text left in a
  // hidden field from a previous type selection is simply never read.
  final _honeySupersController = TextEditingController();
  final _honeyKgController = TextEditingController();
  final _hivesInvolvedController = TextEditingController();
  final _lotBatchLimit = CharacterLimitFormatter(100);
  final _notesLimit = CharacterLimitFormatter(10000);
  final _lotBatchController = TextEditingController();
  final _feedAmountController = TextEditingController();
  final _notesController = TextEditingController();
  String? _feedType;
  String? _treatmentContext;
  String? _treatmentType;
  String? _disease;

  @override
  void initState() {
    super.initState();
    if (widget.isEdit) {
      _loadExisting();
    } else {
      _prefillHivesInvolved();
    }
  }

  /// Create-mode default (#424, EPIC-17, FR-AC-2): seeds the shared
  /// `hives_involved` field with the apiary's current hive count
  /// ([Apiary.hiveCount], the #256 counter-derived value the detail screen
  /// already shows) so a beekeeper doesn't retype the colony count they
  /// almost always mean — field-testing feedback. Applies to every activity
  /// type that carries the field (harvest/feeding/treatment).
  ///
  /// Guarantees, all deliberate:
  /// - CREATE only — edit mode instead loads the activity's OWN stored value
  ///   via [_populateFromAttributes] (this method is never called there).
  /// - Seeds only an EMPTY field, never clobbering (the field is fully
  ///   editable; the user's override is what [_buildAttributes] saves).
  /// - An apiary with 0/unknown hives leaves the field blank rather than
  ///   seeding a misleading "0".
  /// - A lookup failure (or a since-deleted apiary) leaves the field empty —
  ///   its pre-#424 behavior — and never blocks logging the activity.
  ///
  /// Wrapped in [loadWithoutMarkingDirty] (#345) so seeding a default doesn't
  /// arm the unsaved-changes guard, mirroring [_loadExisting].
  Future<void> _prefillHivesInvolved() =>
      loadWithoutMarkingDirty(_prefillHivesInvolvedInner);

  Future<void> _prefillHivesInvolvedInner() async {
    try {
      final repo = await ref.read(apiariesRepositoryProvider.future);
      // Org-scoped like every other apiary read (#658, FR-TEN-2) — a
      // prefill must not resolve an apiary the org can't see.
      final org = await ref.read(organizationProvider.future);
      final apiary = await repo.getById(
        widget.apiaryId,
        organizationId: org?.id,
      );
      if (!mounted) return;
      if (apiary == null || apiary.hiveCount <= 0) return;
      if (_hivesInvolvedController.text.trim().isNotEmpty) return;
      _hivesInvolvedController.text = apiary.hiveCount.toString();
    } on Exception catch (e, st) {
      // Non-critical: a failed apiary lookup must never block the form — the
      // field simply stays empty, exactly as it was before #424. Narrowed to
      // Exception (not a bare catch-all) so a genuine programming Error still
      // surfaces loudly, and the transient failure is logged rather than
      // silently swallowed (coding-standards.md's error-handling rule).
      appLog(
        'hives_involved prefill skipped: apiary lookup failed',
        name: 'activities',
        error: e,
        stackTrace: st,
      );
    }
  }

  @override
  void dispose() {
    _honeySupersController.dispose();
    _honeyKgController.dispose();
    _hivesInvolvedController.dispose();
    _lotBatchController.dispose();
    _feedAmountController.dispose();
    _notesController.dispose();
    super.dispose();
  }

  /// Loads the existing activity and pre-fills the form (#40 AC: "the edit
  /// form reflects the activity's current type and attribute values") —
  /// mirrors apiary_form_screen.dart's `_loadExisting`, including its error
  /// handling (a thrown lookup failure must not leave `_busy` stuck true
  /// forever with no way out) and its "l10n/messenger only read inside the
  /// catch block" rule (looking one up during initState's synchronous
  /// portion, before the first await, throws).
  // Wrapped in [loadWithoutMarkingDirty] (#345) so pre-filling the adaptive
  // form doesn't arm the unsaved-changes guard.
  Future<void> _loadExisting() => loadWithoutMarkingDirty(_loadExistingInner);

  Future<void> _loadExistingInner() async {
    setState(() {
      _busy = true;
      _loadError = null;
      _notOnDevice = false;
    });
    try {
      final repo = await ref.read(activitiesRepositoryProvider.future);
      final existing = await repo.getById(widget.activityId!);
      if (!mounted) return;
      if (existing == null) {
        _notOnDevice = true;
      } else {
        _selectedType = existing.type;
        _occurredAt = DateTime.tryParse(existing.occurredAt) ?? DateTime.now();
        _populateFromAttributes(existing.type, existing.attributes);
        // #387: reflect the STORED journey link, never an auto-match — see
        // _journeyTouch's own doc comment.
        _originalJourneyId = existing.journeyId;
        _manualJourneyId = existing.journeyId;
        _journeyTouch = existing.journeyId != null
            ? _JourneyTouch.selected
            : _JourneyTouch.deselected;
        if (existing.journeyId != null) {
          // Only a label: failing to read it must not block the form.
          try {
            final journeysRepo = await ref.read(
              journeysRepositoryProvider.future,
            );
            final journey = await journeysRepo.getById(existing.journeyId!);
            if (!mounted) return;
            _originalJourneyName = journey?.name;
          } catch (e, st) {
            appLog(
              'journey name lookup failed',
              name: 'activities',
              error: e,
              stackTrace: st,
            );
          }
        }
      }
    } catch (e, st) {
      appLog(
        'activity load failed',
        name: 'activities',
        error: e,
        stackTrace: st,
      );
      if (!mounted) return;
      _loadError = e;
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// Reverses [_buildAttributes] for [type]/[attrs] into this form's
  /// controllers/dropdown state — the pre-fill half of the edit flow.
  /// Numeric fields render without a trailing `.0` for a whole-number
  /// double (`honey_kg`/`feed_amount`) since the form's own input is
  /// plain decimal text, not a formatted display value.
  void _populateFromAttributes(String type, Map<String, dynamic> attrs) {
    switch (type) {
      case activityTypeHarvest:
        _honeySupersController.text = _numText(attrs['honey_supers']);
        _honeyKgController.text = _numText(attrs['honey_kg']);
        _hivesInvolvedController.text = _numText(attrs['hives_involved']);
        _lotBatchController.text = (attrs['lot_batch'] as String?) ?? '';
      case activityTypeFeeding:
        _feedType = attrs['feed_type'] as String?;
        _feedAmountController.text = _numText(attrs['feed_amount']);
        _hivesInvolvedController.text = _numText(attrs['hives_involved']);
      case activityTypeTreatment:
        _treatmentContext = attrs['treatment_context'] as String?;
        _treatmentType = attrs['treatment_type'] as String?;
        _disease = attrs['disease'] as String?;
        _dropUnneededDisease();
        _hivesInvolvedController.text = _numText(attrs['hives_involved']);
    }
    _notesController.text = (attrs['notes'] as String?) ?? '';
  }

  /// Forgets a disease the current context has no field for, so it is not
  /// saved and does not come back when a disease context is picked later.
  void _dropUnneededDisease() {
    if (!treatmentContextRequiresDisease(_treatmentContext)) _disease = null;
  }

  /// Prefills EMPTY attribute fields from [defaults] — a journey's own
  /// `default_attributes` (#385) — when an activity being CREATED attaches
  /// to it (#386). The non-clobber rule (normative): for each key, apply it
  /// ONLY when the target field is currently empty (a text controller with
  /// `text.trim().isEmpty`, a dropdown state variable that is `null`) —
  /// never overwrite non-empty user input, never clear a field because the
  /// journey lacks a default, never touch [_occurredAt]. Mirrors
  /// [_populateFromAttributes]'s key mapping, but guarded per-field instead
  /// of an unconditional overwrite (that method's edit-load use is
  /// deliberately unconditional; this one is not). Ignores unknown keys and
  /// any key that isn't part of the CURRENT [_selectedType]'s own schema
  /// (defensive: a journey's defaults could predate a later journey-type
  /// edit, or belong to a different type's key set entirely) — generic has
  /// no subtype defaults, so it matches no case below and this is a no-op,
  /// mirroring [_populateFromAttributes]'s identical no-`default:` shape.
  /// One [setState] at the end, not per-field.
  void _applyJourneyDefaults(Map<String, dynamic> defaults) {
    if (defaults.isEmpty) return;
    setState(() {
      switch (_selectedType) {
        case activityTypeTreatment:
          _treatmentContext ??= defaults['treatment_context'] as String?;
          _treatmentType ??= defaults['treatment_type'] as String?;
          _disease ??= defaults['disease'] as String?;
          _dropUnneededDisease();
        case activityTypeFeeding:
          _feedType ??= defaults['feed_type'] as String?;
        case activityTypeHarvest:
          if (_lotBatchController.text.trim().isEmpty) {
            final lotBatch = defaults['lot_batch'] as String?;
            if (lotBatch != null) _lotBatchController.text = lotBatch;
          }
      }
    });
  }

  /// The numeric input/parsing rules for the ACTIVE locale (#623) — one
  /// shared implementation (core/l10n/localized_number_input.dart) rather
  /// than a per-field regex, so what the fields accept, what the validators
  /// reject and what the edit prefill writes back can't drift apart.
  LocalizedNumberInput get _numbers => LocalizedNumberInput.of(context);

  /// A stored number as editable field text — in the ACTIVE locale's decimal
  /// separator, so an activity loaded for editing in Portuguese shows
  /// `15,5`, which its own field then parses back to 15.5. Writing `15.5`
  /// there (the pre-#623 behaviour) produced text the pt field rejects.
  String _numText(dynamic value) {
    if (value == null) return '';
    if (value is num) return _numbers.format(value);
    return '$value';
  }

  Future<void> _pickDate() async {
    final picked = await showDatePicker(
      context: context,
      initialDate: _occurredAt,
      firstDate: DateTime(2000),
      lastDate: DateTime.now().add(const Duration(days: 1)),
    );
    if (picked != null) {
      setState(() => _occurredAt = picked);
      // The date lives outside the Form's field tree — arm the guard directly
      // (#345).
      markUnsavedChanges();
    }
  }

  /// Builds the per-[_selectedType] attribute bag — ONLY that type's own
  /// keys (an extra key is rejected server-side, api/types.go's
  /// ValidateActivity), omitting a field entirely when it's empty/unset
  /// rather than sending an empty string/null, so [validateActivityAttributes]
  /// treats it as "absent" (its own required-field check, not a
  /// present-but-blank value).
  ///
  /// Numeric text is read with the ACTIVE locale's separators (#623) —
  /// `double.tryParse`/`int.tryParse` only ever understood `.`, so a
  /// Portuguese `40,5` could not be parsed at all and only ever reached
  /// here as the `405` the English-only input filter had already made of
  /// it. An unparseable field yields no key, exactly as an empty one does;
  /// [_numericFieldError] is what makes that state VISIBLE and blocks the
  /// save, rather than letting the attribute quietly disappear.
  Map<String, dynamic> _buildAttributes() {
    final numbers = _numbers;
    final notes = _notesController.text.trim();
    final honeySupers = numbers.parseInt(_honeySupersController.text);
    final honeyKg = numbers.parseDouble(_honeyKgController.text);
    final hivesInvolved = numbers.parseInt(_hivesInvolvedController.text);
    final feedAmount = numbers.parseDouble(_feedAmountController.text);
    switch (_selectedType) {
      case activityTypeHarvest:
        final lotBatch = _lotBatchController.text.trim();
        return {
          'honey_supers': ?honeySupers,
          'honey_kg': ?honeyKg,
          'hives_involved': ?hivesInvolved,
          if (lotBatch.isNotEmpty) 'lot_batch': lotBatch,
          if (notes.isNotEmpty) 'notes': notes,
        };
      case activityTypeFeeding:
        return {
          'feed_type': ?_feedType,
          'feed_amount': ?feedAmount,
          'hives_involved': ?hivesInvolved,
          if (notes.isNotEmpty) 'notes': notes,
        };
      case activityTypeTreatment:
        return {
          'treatment_context': ?_treatmentContext,
          'treatment_type': ?_treatmentType,
          if (treatmentContextRequiresDisease(_treatmentContext))
            'disease': ?_disease,
          'hives_involved': ?hivesInvolved,
          if (notes.isNotEmpty) 'notes': notes,
        };
      default: // activityTypeGeneric
        return {if (notes.isNotEmpty) 'notes': notes};
    }
  }

  /// A field's validation message from the shared client-side mirror
  /// (activity_attributes.dart's [validateActivityAttributes] — the same
  /// rules services/activities/api/types.go's ValidateActivity enforces
  /// server-side, D-12's "client revalidates against the same rules"), or
  /// null when [key] is currently valid. [ActivityAttributeError.message]
  /// itself is plain (server-mirroring) English, not localized, so this
  /// maps by [ActivityAttributeError.code] to a localized string instead of
  /// displaying it directly.
  ///
  /// This is wired as each field's `validator:` (not merely as a cosmetic
  /// `errorText`), so `_formKey.currentState!.validate()` in [_save]
  /// genuinely returns false — and blocks the write — when a required
  /// attribute (e.g. `honey_supers`, `feed_type`, `feed_amount`,
  /// `treatment_context`/`treatment_type`, the conditionally-required
  /// `disease`) is missing or invalid, rather than queuing a payload the
  /// server would only reject at sync time (D-12: catch it on the client
  /// against the same rules the server applies).
  String? _attrError(AppLocalizations l10n, String key) {
    for (final e in validateActivityAttributes(
      _selectedType,
      _buildAttributes(),
    )) {
      if (e.field == 'attributes.$key') {
        return switch (e.code) {
          'required' => l10n.activityFieldRequired,
          'too_long' => l10n.activityFieldTooLong,
          _ => l10n.activityFieldInvalid,
        };
      }
    }
    return null;
  }

  /// A numeric field's validation message (#623 AC: "input that cannot be
  /// parsed is rejected visibly, never silently altered").
  ///
  /// Non-empty text that isn't a number in the ACTIVE locale is its own
  /// error, checked BEFORE [_attrError]: [_buildAttributes] simply omits an
  /// unparseable field, which the shared attribute rules would otherwise
  /// read as "absent" — silently dropping an optional attribute, or blaming
  /// a required one for being missing when the real problem is the value the
  /// user can see in front of them. So `40.5` typed in Portuguese (`.` is
  /// pt's grouping separator; a lone `5` is not a thousands group) says "this
  /// value isn't valid" and blocks the save, instead of storing 405 as it
  /// did before.
  ///
  /// Blank stays [_attrError]'s business — "required" is the right message
  /// for an empty required field, not "invalid".
  String? _numericFieldError(
    AppLocalizations l10n,
    TextEditingController controller,
    String attrKey, {
    required bool integerOnly,
  }) {
    final text = controller.text.trim();
    if (text.isNotEmpty) {
      final parsed = integerOnly
          ? _numbers.parseInt(text)
          : _numbers.parseDouble(text);
      if (parsed == null) return l10n.activityFieldInvalid;
    }
    return _attrError(l10n, attrKey);
  }

  /// The AC-defined effective journey selection: while the user hasn't
  /// touched the picker for the current type, it's the live matching
  /// query's auto-select (an open match, or null on an auto-match miss);
  /// once touched, it's whatever the user explicitly chose (including an
  /// explicit "no journey"). Pure derivation over [_lastKnownJourneyMatches]
  /// (cached from the last build of [_journeyAttachmentSection]) — never
  /// stored as its own state, so a rebuild always reflects the CURRENT
  /// matching data without a separate sync step.
  String? _effectiveJourneyId() {
    switch (_journeyTouch) {
      case _JourneyTouch.none:
        return splitJourneyCandidates(_lastKnownJourneyMatches)
            .autoSelected
            ?.id;
      case _JourneyTouch.deselected:
        return null;
      case _JourneyTouch.selected:
        return _manualJourneyId;
    }
  }

  /// The #46/#387 activity-form journey picker section (AC: auto-select,
  /// deselect, switch, inline create, closed-hidden-by-default) — rendered
  /// in BOTH create and edit mode as of #387 (see [build]). In edit mode
  /// [_journeyTouch] is never `none` at rest (set from the stored link by
  /// `_loadExistingInner`), so the auto-select prefill block below simply
  /// never fires there — the section instead reflects whatever the user
  /// explicitly picks (or the untouched stored link). Caches the live
  /// query's current result in [_lastKnownJourneyMatches] so
  /// [_effectiveJourneyId]/[_save] (called from a button press, not from
  /// build) can read the same data
  /// synchronously.
  Widget _journeyAttachmentSection(AppLocalizations l10n) {
    final theme = Theme.of(context);
    final matchesAsync = ref.watch(
      journeyMatchesProvider((
        apiaryId: widget.apiaryId,
        activityType: _selectedType,
      )),
    );

    return matchesAsync.when(
      loading: () => const Padding(
        padding: EdgeInsets.symmetric(vertical: 8),
        child: LinearProgressIndicator(),
      ),
      // Non-critical to the rest of the form — a transient load error here
      // must not block logging the activity itself, so this section simply
      // renders nothing rather than surfacing its own error UI.
      error: (_, _) => const SizedBox.shrink(),
      data: (matches) {
        _lastKnownJourneyMatches = matches;
        final effectiveId = _effectiveJourneyId();
        Journey? effectiveJourney;
        if (effectiveId != null) {
          for (final journey in matches) {
            if (journey.id == effectiveId) {
              effectiveJourney = journey;
              break;
            }
          }
        }
        // Display fallback chain (#387's edit-mode addition): prefer a
        // match resolved from the live query; else the inline-create race
        // fallback; else — the effective selection is still the ORIGINALLY
        // loaded journey (edit mode, untouched) but that journey no longer
        // surfaces in `matches` (closed since, or its own type/plan changed
        // out from under it) — its name, loaded once at edit-open, rather
        // than a blank "No journey attached" for a link that is still very
        // much there.
        final displayName =
            effectiveJourney?.name ??
            (effectiveId == null
                ? null
                : (_manualJourneyNameFallback ??
                      (effectiveId == _originalJourneyId
                          ? _originalJourneyName
                          : null)));
        final autoSelectedHint =
            _journeyTouch == _JourneyTouch.none && effectiveId != null;

        // Auto-select prefill (#386): the auto-selected journey is only
        // known here, inside this build branch — track _lastPrefilledJourneyId
        // so this runs (and applies defaults) exactly once per newly
        // auto-selected journey, never on every rebuild of the same one,
        // and never while the user has explicitly touched the picker (that
        // path prefills itself, in _openJourneyPicker). Scheduled via
        // addPostFrameCallback since a state mutation must never happen
        // synchronously during build.
        if (_journeyTouch == _JourneyTouch.none &&
            effectiveJourney != null &&
            effectiveJourney.id != _lastPrefilledJourneyId) {
          final journeyToPrefill = effectiveJourney;
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (!mounted) return;
            _lastPrefilledJourneyId = journeyToPrefill.id;
            _applyJourneyDefaults(journeyToPrefill.defaultAttributes);
          });
        }

        final attached = Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              l10n.journeyAttachmentLabel,
              style: theme.textTheme.labelMedium,
            ),
            const SizedBox(height: 2),
            Text(
              key: const Key('activity-journey-attachment-name'),
              displayName ?? l10n.journeyAttachmentNone,
              style: theme.textTheme.bodyMedium,
            ),
            if (autoSelectedHint)
              Text(
                l10n.journeyAttachmentAutoSelectedHint,
                style: theme.textTheme.bodySmall,
              ),
          ],
        );
        final actions = [
          TextButton(
            key: const Key('activity-journey-change-button'),
            onPressed: _openJourneyPicker,
            child: Text(l10n.journeyAttachmentChangeAction),
          ),
          if (effectiveId != null)
            TextButton(
              key: const Key('activity-journey-remove-button'),
              onPressed: () {
                setState(() {
                  _journeyTouch = _JourneyTouch.deselected;
                  _manualJourneyId = null;
                  _manualJourneyNameFallback = null;
                  _attachGrowsPlan = false;
                });
                markUnsavedChanges();
              },
              child: Text(l10n.journeyAttachmentRemoveAction),
            ),
        ];
        return Container(
          width: double.infinity,
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            border: Border.all(color: theme.colorScheme.outlineVariant),
            borderRadius: BorderRadius.circular(12),
          ),
          // Beside them, enlarged buttons would leave the name no width.
          child: isLargeText(context)
              ? Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    attached,
                    Wrap(children: actions),
                  ],
                )
              : Row(
                  children: [
                    Expanded(child: attached),
                    ...actions,
                  ],
                ),
        );
      },
    );
  }

  Future<void> _openJourneyPicker() async {
    final outcome = await showJourneyPickerSheet(
      context,
      apiaryId: widget.apiaryId,
      activityType: _selectedType,
      currentJourneyId: _effectiveJourneyId(),
    );
    if (!mounted || !isLiveLocation(context) || outcome == null) return;
    switch (outcome) {
      case JourneyPickerNone():
        setState(() {
          _journeyTouch = _JourneyTouch.deselected;
          _manualJourneyId = null;
          _manualJourneyNameFallback = null;
          _attachGrowsPlan = false;
        });
      case JourneyPickerSelected(
        :final journeyId,
        :final addCurrentApiaryToPlan,
      ):
        setState(() {
          _journeyTouch = _JourneyTouch.selected;
          _manualJourneyId = journeyId;
          _manualJourneyNameFallback = null;
          // #440/D-31: only a pick from the relaxed "didn't plan this apiary"
          // list grows the plan on save; an ordinary planned match doesn't.
          _attachGrowsPlan = addCurrentApiaryToPlan;
        });
        // #386: prefill from the picked journey's defaults — a FRESH read
        // (mirrors _save's own closed-check fresh read above), not the
        // cached matches list, so this never acts on stale data.
        final journeysRepo = await ref.read(journeysRepositoryProvider.future);
        final journey = await journeysRepo.getById(journeyId);
        if (!mounted || !isLiveLocation(context)) return;
        _lastPrefilledJourneyId = journeyId;
        if (journey != null) {
          // #440/D-31: a journey picked from the relaxed "didn't plan this
          // apiary" list is NOT in [_lastKnownJourneyMatches] (watchMatching
          // only surfaces planned matches), so the attachment summary would
          // otherwise render "No journey attached" for a link that IS set.
          // Cache its name as the display fallback — harmless for an ordinary
          // planned pick (the live matches list resolves that name first).
          setState(() => _manualJourneyNameFallback = journey.name);
          _applyJourneyDefaults(journey.defaultAttributes);
        }
      case JourneyPickerCreateNew():
        final created = await showJourneyQuickCreateSheet(
          context,
          initialApiaryId: widget.apiaryId,
          mainActivityType: _selectedType,
        );
        if (!mounted || !isLiveLocation(context) || created == null) return;
        setState(() {
          _journeyTouch = _JourneyTouch.selected;
          _manualJourneyId = created.id;
          _manualJourneyNameFallback = created.name;
          // An inline-created journey already plans this apiary (the quick
          // create sheet seeds initialApiaryId), so there's nothing to grow.
          _attachGrowsPlan = false;
        });
        // #386: the sheet already returns the defaults it just saved (#385)
        // — apply them directly rather than re-reading the store, sidestepping
        // the same store-lag race the name fallback above already documents.
        _lastPrefilledJourneyId = created.id;
        _applyJourneyDefaults(created.defaultAttributes);
    }
    // Changing the journey attachment lives outside the Form's field tree —
    // arm the guard directly (#345).
    markUnsavedChanges();
  }

  /// Saves via [ActivitiesRepository.create] (add) or
  /// [ActivitiesRepository.update] (#40, edit) depending on [isEdit] —
  /// mirrors apiary_form_screen.dart's own `_save`, including reusing the
  /// SAME success/error toast text for both flows (apiarySaveSuccess/Error's
  /// own precedent: one "saved"/"couldn't save" message covers create and
  /// update alike).
  ///
  /// #46/#387/D-21: resolves the effective journey selection in BOTH modes
  /// and — if it points at a CLOSED journey — shows the AC's explicit
  /// confirm-to-proceed warning before writing anything; canceling leaves
  /// the form open with nothing saved. The closed-status check is a FRESH
  /// read ([JourneysRepository.getById], not the cached matches list) so it
  /// can never act on stale data. On EDIT specifically, when the effective
  /// selection differs from the journey the activity was loaded with
  /// ([_originalJourneyId]), a SECOND confirm ([JourneyRelinkConfirmDialog])
  /// names both the old and new journey before the write — #387's own AC
  /// that a link/move/remove is always an explicit, confirmed action, never
  /// a silent side effect of an unrelated field edit.
  Future<void> _save() async {
    if (!_formKey.currentState!.validate()) return;
    final l10n = AppLocalizations.of(context);
    final messenger = ScaffoldMessenger.of(context);

    final journeyIdToSave = _effectiveJourneyId();
    Journey? targetJourney;
    if (journeyIdToSave != null) {
      try {
        final journeysRepo = await ref.read(journeysRepositoryProvider.future);
        targetJourney = await journeysRepo.getById(journeyIdToSave);
      } catch (e, st) {
        appLog(
          'journey read before save failed',
          name: 'activities',
          error: e,
          stackTrace: st,
        );
        showAppToast(messenger, l10n.activitySaveError);
        return;
      }
      // Left (and discarded) while the journey was read: save nothing.
      if (!mounted || !isLiveLocation(context)) return;
      if (targetJourney != null && !targetJourney.isOpen) {
        final confirmed = await showDialog<bool>(
          context: context,
          builder: (_) =>
              ClosedJourneyConfirmDialog(journeyName: targetJourney!.name),
        );
        if (!mounted || !isLiveLocation(context)) return;
        if (confirmed != true) return;
      }
    }

    if (widget.isEdit && journeyIdToSave != _originalJourneyId) {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (_) => JourneyRelinkConfirmDialog(
          oldJourneyName: _originalJourneyName,
          newJourneyName: targetJourney?.name,
        ),
      );
      if (!mounted || !isLiveLocation(context)) return;
      if (confirmed != true) return;
    }

    // Read now: the form may be gone when the write gets to them.
    final occurredAt = _isoDate(_occurredAt);
    final attributes = _buildAttributes();
    holdExit();
    setState(() => _busy = true);
    try {
      // #440/D-31: when attaching to a journey chosen from the "didn't plan
      // this apiary" relaxed list, grow that journey's plan FIRST — before
      // writing the activity. Ordering matters for partial-failure safety:
      // addApiaryToPlan is idempotent, so if it throws, we abort before any
      // activity exists (retry-safe — no duplicate activity, create() has no
      // idempotency key). A failure at the activity write below then leaves
      // at most an extra planned-but-unvisited apiary — still coherent
      // (visited ⊆ planned) — never the visited-without-planned state D-31
      // exists to prevent. A no-op if the apiary is somehow already planned.
      // Both are read before the first write: `ref` is gone if the form is
      // left while one hangs, and the rest of the save must still happen.
      final activities = ref.read(activitiesRepositoryProvider.future);
      if (_attachGrowsPlan && journeyIdToSave != null) {
        final journeysRepo = await ref.read(journeysRepositoryProvider.future);
        await journeysRepo.addApiaryToPlan(journeyIdToSave, widget.apiaryId);
      }
      final repo = await activities;
      if (widget.isEdit) {
        await repo.update(
          widget.activityId!,
          type: _selectedType,
          occurredAt: occurredAt,
          attributes: attributes,
          journeyId: journeyIdToSave,
        );
      } else {
        await repo.create(
          apiaryId: widget.apiaryId,
          type: _selectedType,
          occurredAt: occurredAt,
          attributes: attributes,
          journeyId: journeyIdToSave,
        );
      }
      // Before any `mounted` check: it is the only news of the result when
      // the form was left while saving (#1004).
      showAppToast(messenger, l10n.activitySaveSuccess);
      leaveAfterWrite(() => context.go(widget.effectiveReturnLocation));
    } catch (e, st) {
      appLog(
        'activity save failed',
        name: 'activities',
        error: e,
        stackTrace: st,
      );
      releaseExit();
      showAppToast(messenger, l10n.activitySaveError);
      if (!mounted) return;
      setState(() => _busy = false);
    }
  }

  /// Delete confirmation (#41 AC: "a confirmation step to prevent accidental
  /// deletion") — mirrors apiary_form_screen.dart's `_confirmDelete`/
  /// [DeleteApiaryConfirmDialog] exactly, including the post-await `mounted`
  /// re-check (the screen could be disposed while the dialog was open).
  Future<void> _confirmDelete() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (_) => const DeleteActivityConfirmDialog(),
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
      final repo = await ref.read(activitiesRepositoryProvider.future);
      await repo.delete(widget.activityId!);
      showAppToast(messenger, l10n.activityDeleteSuccess);
      leaveAfterWrite(() => context.go(widget.effectiveReturnLocation));
    } catch (e, st) {
      appLog(
        'activity delete failed',
        name: 'activities',
        error: e,
        stackTrace: st,
      );
      releaseExit();
      showAppToast(messenger, l10n.activityDeleteError);
      if (!mounted) return;
      setState(() => _busy = false);
    }
  }

  String _isoDate(DateTime d) =>
      '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);

    if (_loadError != null || _notOnDevice) {
      return LoadErrorView(
        message: _notOnDevice ? l10n.errorNotOnDevice : l10n.activityLoadError,
        error: _loadError,
        onRetry: () {
          retryLoad(ref, [activitiesRepositoryProvider]);
          _loadExisting();
        },
      );
    }
    return _busy
        ? const Center(child: CircularProgressIndicator())
        // Still a `Center`, not the `Align(topCenter)` #630/#769 gave the
        // scroll-view screens: the Column below is mainAxisSize.max around
        // an Expanded field area, so it already fills the body height and
        // the vertical alignment never gets to apply — swapping it would
        // render identically (FR-UX-1, #769).
        : Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(
                maxWidth: BrandDimens.maxWidthContent,
              ),
              // The fields scroll, the actions stay pinned — the structure
              // apiary_form_screen.dart adopted for #341 (#357). With the
              // actions as the last children of the scroll view, a
              // Treatment's adaptive attribute list plus the #46
              // journey-attachment section pushed Save well below the fold
              // on a field phone, turning "record what I just did" into a
              // scroll-hunt in gloves. Outside the scrollable it is in the
              // same place at every scroll offset, activity type, viewport
              // height and text scale (FR-UX-1, FR-AX-1, D-18).
              //
              // LayoutBuilder caps that bar at half the body: on a body
              // shorter than the bar — a handset in landscape, or a large
              // text scale — an uncapped bar would take the whole Column,
              // leave the fields 0px, overflow, and paint the destructive
              // Delete clipped below the 44x44 floor (D-18). Capped, the
              // bar scrolls internally instead and Save stays whole at the
              // top of it. At any ordinary height the cap is slack and the
              // layout is exactly the reference's.
              child: LayoutBuilder(
                builder: (context, constraints) => Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Expanded(
                      child: SingleChildScrollView(
                        padding: const EdgeInsets.fromLTRB(24, 24, 24, 8),
                        child: AnnouncedForm(
                          formKey: _formKey,
                          // Any field edit arms the unsaved-changes guard (#345);
                          // edits outside the field tree (date, journey attachment)
                          // call markUnsavedChanges directly.
                          onChanged: markUnsavedChanges,
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              // One label pattern throughout (#629,
                              // FR-UX-1): every label sits ABOVE its field
                              // via [LabeledField], including the adaptive
                              // attribute list further down — never
                              // animated into the box border.
                              LabeledField(
                                label: l10n.activityTypeFieldLabel,
                                child: DropdownButtonFormField<String>(
                                  key: const Key('activity-type-field'),
                                  initialValue: _selectedType,
                                  // isExpanded: a treatment-context/type option's
                                  // localized label (e.g. "Specific disease/condition")
                                  // can be longer than the field's intrinsic width —
                                  // without this the dropdown's internal Row overflows
                                  // rather than truncating/wrapping to the available
                                  // width.
                                  isExpanded: true,
                                  items: [
                                    for (final type in knownActivityTypes)
                                      DropdownMenuItem(
                                        value: type,
                                        child: Text(
                                          activityTypeLabel(l10n, type) ?? type,
                                        ),
                                      ),
                                  ],
                                  onChanged: (value) {
                                    if (value != null) {
                                      setState(() {
                                        _selectedType = value;
                                        // A journey's main_activity_type is fixed —
                                        // any prior match/choice is invalid for the
                                        // new type. Create mode resets to auto-select
                                        // fresh against the new type (#46 AC's
                                        // matching rule); edit mode instead DETACHES
                                        // (#387 design: "no auto-match surprises on
                                        // edit" — the stored link only ever changes
                                        // via an explicit user action, never an
                                        // automatic re-match after a type change).
                                        _journeyTouch = widget.isEdit
                                            ? _JourneyTouch.deselected
                                            : _JourneyTouch.none;
                                        _manualJourneyId = null;
                                        _manualJourneyNameFallback = null;
                                        // #440/D-31: a type change invalidates any
                                        // prior relaxed pick too — the plan-growth
                                        // flag must not survive it.
                                        _attachGrowsPlan = false;
                                        // #386: the fresh auto-match for the new
                                        // type must get its own prefill — even if
                                        // it happens to re-select the SAME journey
                                        // id a prior type once matched.
                                        _lastPrefilledJourneyId = null;
                                      });
                                    }
                                  },
                                ),
                              ),
                              const SizedBox(height: 16),
                              _journeyAttachmentSection(l10n),
                              const SizedBox(height: 16),
                              LabeledField(
                                label: l10n.activityOccurredAtLabel,
                                child: InkWell(
                                  key: const Key('activity-occurred-at-field'),
                                  onTap: _pickDate,
                                  child: InputDecorator(
                                    decoration: const InputDecoration(),
                                    child: Text(
                                      LocaleFormatting.of(context)
                                          .date(_occurredAt),
                                    ),
                                  ),
                                ),
                              ),
                              const SizedBox(height: 16),
                              ..._attributeFields(l10n),
                            ],
                          ),
                        ),
                      ),
                    ),
                    // Pinned action bar. SafeArea (bottom only — the top belongs
                    // to the scroll view) keeps it clear of the home indicator /
                    // browser chrome. Delete is pinned alongside Save rather
                    // than left trailing the scrollable: the same scroll-hunt
                    // would strand it too, and it is already protected against a
                    // gloved mis-tap by [DeleteActivityConfirmDialog]. Both keep
                    // the shared field-action sizing (at least 56px tall, well
                    // over the 44x44 floor — D-18, FR-UX-1) and their own
                    // semantics labels.
                    ConstrainedBox(
                      constraints: BoxConstraints(
                        maxHeight: constraints.maxHeight / 2,
                      ),
                      child: SingleChildScrollView(
                        child: SafeArea(
                          top: false,
                          child: Padding(
                            padding: const EdgeInsets.fromLTRB(24, 8, 24, 16),
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                PrimaryActionButton(
                                  key: const Key('activity-save-button'),
                                  label: l10n.saveButton,
                                  onPressed: _save,
                                ),
                                if (widget.isEdit) ...[
                                  const SizedBox(height: 12),
                                  SecondaryActionButton(
                                    key: const Key('activity-delete-button'),
                                    label: l10n.deleteActivity,
                                    icon: BrandIcons.delete,
                                    destructive: true,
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

  /// The adaptive attribute-field list for [_selectedType] (#39 AC: "the
  /// attribute form adapts to the selected type, showing only that type's
  /// relevant fields") — every list ends with the shared free-text notes
  /// field (FR-AC-1: every type carries notes).
  List<Widget> _attributeFields(AppLocalizations l10n) {
    switch (_selectedType) {
      case activityTypeHarvest:
        return [
          _numberField(
            l10n: l10n,
            key: 'activity-honey-supers-field',
            controller: _honeySupersController,
            label: l10n.activityHoneySupersLabel,
            attrKey: 'honey_supers',
            integerOnly: true,
          ),
          const SizedBox(height: 16),
          _numberField(
            l10n: l10n,
            key: 'activity-honey-kg-field',
            controller: _honeyKgController,
            label: l10n.activityHoneyKgLabel,
            attrKey: 'honey_kg',
          ),
          const SizedBox(height: 16),
          _numberField(
            l10n: l10n,
            key: 'activity-hives-involved-field',
            controller: _hivesInvolvedController,
            label: l10n.activityHivesInvolvedLabel,
            attrKey: 'hives_involved',
            integerOnly: true,
          ),
          const SizedBox(height: 16),
          // lot_batch (#292, FR-AC-1, D-19): optional free-text lot/batch
          // identifier, capture-side only (export is a separate story).
          LabeledField(
            label: l10n.activityLotBatchLabel,
            child: TextFormField(
              key: const Key('activity-lot-batch-field'),
              controller: _lotBatchController,
              maxLength: 100,
              maxLengthEnforcement: MaxLengthEnforcement.none,
              inputFormatters: [_lotBatchLimit],
              buildCounter: characterCounter(_lotBatchController),
              autovalidateMode: AutovalidateMode.onUserInteraction,
              validator: (_) => _attrError(l10n, 'lot_batch'),
              onChanged: (_) => setState(() {}),
            ),
          ),
          const SizedBox(height: 16),
          _notesField(l10n),
        ];
      case activityTypeFeeding:
        return [
          _dropdownField(
            l10n: l10n,
            key: 'activity-feed-type-field',
            label: l10n.activityFeedTypeLabel,
            value: _feedType,
            options: feedTypes,
            attrKey: 'feed_type',
            // The stored value stays the wire string; only its rendering is
            // localized (#625, NFR-I18N-1) — see activity_types.dart.
            optionLabel: (v) => feedTypeLabel(l10n, v),
            onChanged: (v) => setState(() => _feedType = v),
          ),
          const SizedBox(height: 16),
          _numberField(
            l10n: l10n,
            key: 'activity-feed-amount-field',
            controller: _feedAmountController,
            label: l10n.activityFeedAmountLabel,
            attrKey: 'feed_amount',
          ),
          const SizedBox(height: 16),
          _numberField(
            l10n: l10n,
            key: 'activity-hives-involved-field',
            controller: _hivesInvolvedController,
            label: l10n.activityHivesInvolvedLabel,
            attrKey: 'hives_involved',
            integerOnly: true,
          ),
          const SizedBox(height: 16),
          _notesField(l10n),
        ];
      case activityTypeTreatment:
        final requiresDisease = treatmentContextRequiresDisease(
          _treatmentContext,
        );
        // #291 AC: a detection can be logged with no treatment applied yet
        // — treatment_type is optional exactly when the context is
        // detection-only (mirrors the requiredIf in activity_attributes.dart
        // / api/types.go).
        final isDetectionOnly =
            _treatmentContext == treatmentContextDetectionOnly;
        return [
          _dropdownField(
            l10n: l10n,
            key: 'activity-treatment-context-field',
            label: l10n.activityTreatmentContextFieldLabel,
            value: _treatmentContext,
            options: treatmentContexts,
            attrKey: 'treatment_context',
            optionLabel: (v) => treatmentContextLabel(l10n, v) ?? v,
            onChanged: (v) => setState(() {
              _treatmentContext = v;
              _dropUnneededDisease();
            }),
          ),
          // The revealed field sits directly under the dropdown that
          // reveals it — right after `treatment_context`, before
          // `treatment_type` — rather than after it (#637). Keeping the
          // leading gap INSIDE this conditional block (and exactly one
          // unconditional gap between context and treatment-type below)
          // yields a single 16px gap between every adjacent pair in both
          // the revealed and hidden states.
          if (requiresDisease) ...[
            const SizedBox(height: 16),
            _dropdownField(
              l10n: l10n,
              key: 'activity-disease-field',
              label: l10n.activityDiseaseLabel,
              value: _disease,
              // Include a stored disease value that isn't in the current
              // curated vocab (an activity created while `disease` was still
              // free text, or synced from an older client build) so editing
              // it renders — and shows the value — instead of tripping
              // DropdownButtonFormField's initialValue-must-be-in-items
              // assertion (HIGH #306 review). The client validator still
              // flags it as out-of-vocab on save, so the user is nudged to
              // pick a valid replacement rather than hitting a silent 422.
              options: [
                ...diseaseConditions,
                if (_disease != null &&
                    _disease!.isNotEmpty &&
                    !diseaseConditions.contains(_disease))
                  _disease!,
              ],
              attrKey: 'disease',
              // An out-of-vocab legacy value falls through to its own raw
              // text (#625's documented fallback), so the extra option above
              // still renders exactly what is stored.
              optionLabel: (v) => diseaseConditionLabel(l10n, v),
              onChanged: (v) => setState(() => _disease = v),
            ),
          ],
          const SizedBox(height: 16),
          _dropdownField(
            l10n: l10n,
            key: 'activity-treatment-type-field',
            label: l10n.activityTreatmentTypeLabel,
            value: _treatmentType,
            options: treatmentTypes,
            attrKey: 'treatment_type',
            optionLabel: (v) => treatmentTypeLabel(l10n, v),
            helperText: isDetectionOnly
                ? l10n.activityTreatmentTypeOptionalForDetectionHint
                : null,
            onChanged: (v) => setState(() => _treatmentType = v),
          ),
          const SizedBox(height: 16),
          _numberField(
            l10n: l10n,
            key: 'activity-hives-involved-field',
            controller: _hivesInvolvedController,
            label: l10n.activityHivesInvolvedLabel,
            attrKey: 'hives_involved',
            integerOnly: true,
          ),
          const SizedBox(height: 16),
          _notesField(l10n),
        ];
      default: // activityTypeGeneric
        return [_notesField(l10n)];
    }
  }

  Widget _notesField(AppLocalizations l10n) => LabeledField(
    label: l10n.activityNotesLabel,
    child: TextFormField(
      key: const Key('activity-notes-field'),
      controller: _notesController,
      minLines: 3,
      maxLines: 6,
      maxLength: 10000,
      maxLengthEnforcement: MaxLengthEnforcement.none,
      inputFormatters: [_notesLimit],
      buildCounter: characterCounter(_notesController),
      textInputAction: TextInputAction.newline,
      autovalidateMode: AutovalidateMode.onUserInteraction,
      validator: (_) => _attrError(l10n, 'notes'),
      // No alignLabelWithHint: it only ever positioned the floating label
      // this field no longer has.
    ),
  );

  Widget _numberField({
    required AppLocalizations l10n,
    required String key,
    required TextEditingController controller,
    required String label,
    required String attrKey,
    bool integerOnly = false,
  }) {
    return LabeledField(
      label: label,
      child: TextFormField(
        key: Key(key),
        controller: controller,
        keyboardType: TextInputType.numberWithOptions(decimal: !integerOnly),
        // Locale-aware, shared with every other numeric field (#623): the old
        // `RegExp(r'[0-9.]')` / `digitsOnly` pair was English-only and
        // silently ate the comma a Portuguese keypad produces, turning `40,5`
        // into `405` before any validator could object.
        inputFormatters: _numbers.formatters,
        // A real validator (not a cosmetic errorText) so Form.validate() in
        // _save() genuinely blocks submission when a required numeric
        // attribute is missing/invalid (HIGH review fix).
        autovalidateMode: AutovalidateMode.onUserInteraction,
        validator: (_) => _numericFieldError(
          l10n,
          controller,
          attrKey,
          integerOnly: integerOnly,
        ),
        onChanged: (_) => setState(() {}),
      ),
    );
  }

  Widget _dropdownField({
    required AppLocalizations l10n,
    required String key,
    required String label,
    required String? value,
    required List<String> options,
    required String attrKey,
    required void Function(String?) onChanged,
    String Function(String)? optionLabel,
    String? helperText,
  }) {
    return LabeledField(
      label: label,
      child: DropdownButtonFormField<String>(
        key: Key(key),
        initialValue: value,
        isExpanded: true, // see the type-field dropdown's own doc comment
        // A real validator so an unselected required dropdown (feed_type,
        // treatment_context, treatment_type, disease) blocks Form.validate()
        // (HIGH fix) — a no-op when [attrKey] isn't currently required (e.g.
        // treatment_type for a detection-only report, #291 AC).
        autovalidateMode: AutovalidateMode.onUserInteraction,
        validator: (_) => _attrError(l10n, attrKey),
        decoration: InputDecoration(helperText: helperText),
        items: [
          for (final option in options)
            DropdownMenuItem(
              value: option,
              child: Text(optionLabel == null ? option : optionLabel(option)),
            ),
        ],
        onChanged: (v) => setState(() => onChanged(v)),
      ),
    );
  }
}

/// Confirmation dialog shown before deleting an activity (#41 AC: "a
/// confirmation step to prevent accidental deletion") — mirrors
/// apiary_form_screen.dart's [DeleteApiaryConfirmDialog] exactly (same
/// field-first-checklist rationale: destructive/hard-to-undo actions
/// reserve interruption, danger styling via the theme's error color, 44px+
/// tap targets via [kMinTapTarget], cancel/dismiss is always a no-op). No
/// name/label to interpolate (an activity has none, unlike an apiary) — the
/// message names the action generically instead. Pulled out as its own
/// public widget for the same testability reason
/// [DeleteApiaryConfirmDialog] is: pumpable/testable without the full
/// [AddActivityScreen] needing a real PowerSync-backed repository first.
class DeleteActivityConfirmDialog extends StatelessWidget {
  const DeleteActivityConfirmDialog({super.key});

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    return AlertDialog(
      key: const Key('activity-delete-confirm-dialog'),
      icon: Icon(BrandIcons.warning, color: theme.colorScheme.error),
      title: Text(l10n.deleteActivityConfirmTitle),
      content: Text(l10n.deleteActivityConfirmMessage),
      actions: [
        TextButton(
          key: const Key('activity-delete-confirm-cancel'),
          style: TextButton.styleFrom(
            minimumSize: const Size(kMinTapTarget, kMinTapTarget),
          ),
          onPressed: () => Navigator.of(context).pop(false),
          child: Text(l10n.deleteActivityCancelAction),
        ),
        TextButton(
          key: const Key('activity-delete-confirm-delete'),
          style: TextButton.styleFrom(
            foregroundColor: theme.colorScheme.error,
            minimumSize: const Size(kMinTapTarget, kMinTapTarget),
          ),
          onPressed: () => Navigator.of(context).pop(true),
          child: Text(l10n.deleteActivityConfirmAction),
        ),
      ],
    );
  }
}

/// The #46/D-21 AC's explicit confirm-to-proceed warning shown before saving
/// an activity against a CLOSED journey ("this journey is closed — add
/// anyway?") — mirrors [DeleteActivityConfirmDialog]'s own shape (danger
/// styling via the theme's error color, [kMinTapTarget] tap targets,
/// cancel/dismiss is always a no-op — here, "stay on the form, nothing
/// saved"). Pulled out as its own public widget for the same testability
/// reason [DeleteActivityConfirmDialog] is.
class ClosedJourneyConfirmDialog extends StatelessWidget {
  const ClosedJourneyConfirmDialog({required this.journeyName, super.key});

  /// The closed journey's name, interpolated into the warning message so the
  /// user knows exactly which journey they're about to add to.
  final String journeyName;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    return AlertDialog(
      key: const Key('activity-closed-journey-confirm-dialog'),
      icon: Icon(BrandIcons.warning, color: theme.colorScheme.error),
      title: Text(l10n.closedJourneyConfirmTitle),
      content: Text(l10n.closedJourneyConfirmMessage(journeyName)),
      actions: [
        TextButton(
          key: const Key('activity-closed-journey-confirm-cancel'),
          style: TextButton.styleFrom(
            minimumSize: const Size(kMinTapTarget, kMinTapTarget),
          ),
          onPressed: () => Navigator.of(context).pop(false),
          child: Text(l10n.closedJourneyConfirmCancelAction),
        ),
        TextButton(
          key: const Key('activity-closed-journey-confirm-add'),
          style: TextButton.styleFrom(
            foregroundColor: theme.colorScheme.error,
            minimumSize: const Size(kMinTapTarget, kMinTapTarget),
          ),
          onPressed: () => Navigator.of(context).pop(true),
          child: Text(l10n.closedJourneyConfirmAddAction),
        ),
      ],
    );
  }
}

/// The #387 AC's explicit confirm-to-proceed warning shown before saving an
/// EDITED activity whose effective journey attachment differs from the one
/// it was loaded with (any of the three transitions: no-journey→journey,
/// journey→no-journey, journey→different-journey) — mirrors
/// [ClosedJourneyConfirmDialog]'s own shape (danger styling via the theme's
/// error color, [kMinTapTarget] tap targets, cancel/dismiss is always a
/// no-op — here, "stay on the form, nothing saved, the old link is intact").
/// Pulled out as its own public widget for the same testability reason
/// [ClosedJourneyConfirmDialog] is.
class JourneyRelinkConfirmDialog extends StatelessWidget {
  const JourneyRelinkConfirmDialog({
    required this.oldJourneyName,
    required this.newJourneyName,
    super.key,
  });

  /// The journey the activity currently belongs to, or null for "no
  /// journey" — rendered via [AppLocalizations.journeyPickerNoneOption]
  /// (the same "No journey" string the picker itself already uses) rather
  /// than a bespoke string for this one dialog.
  final String? oldJourneyName;

  /// The journey it would belong to after saving, or null for "no journey"
  /// (removing the attachment) — same null-rendering convention as
  /// [oldJourneyName].
  final String? newJourneyName;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    return AlertDialog(
      key: const Key('activity-journey-relink-confirm-dialog'),
      icon: Icon(BrandIcons.warning, color: theme.colorScheme.error),
      title: Text(l10n.journeyRelinkConfirmTitle),
      content: Text(
        l10n.journeyRelinkConfirmMessage(
          oldJourneyName ?? l10n.journeyPickerNoneOption,
          newJourneyName ?? l10n.journeyPickerNoneOption,
        ),
      ),
      actions: [
        TextButton(
          key: const Key('activity-journey-relink-confirm-cancel'),
          style: TextButton.styleFrom(
            minimumSize: const Size(kMinTapTarget, kMinTapTarget),
          ),
          onPressed: () => Navigator.of(context).pop(false),
          child: Text(l10n.journeyRelinkConfirmCancelAction),
        ),
        TextButton(
          key: const Key('activity-journey-relink-confirm-confirm'),
          style: TextButton.styleFrom(
            foregroundColor: theme.colorScheme.error,
            minimumSize: const Size(kMinTapTarget, kMinTapTarget),
          ),
          onPressed: () => Navigator.of(context).pop(true),
          child: Text(l10n.journeyRelinkConfirmConfirmAction),
        ),
      ],
    );
  }
}
