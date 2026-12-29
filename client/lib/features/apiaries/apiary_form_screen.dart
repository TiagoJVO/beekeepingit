import 'package:flutter/services.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:latlong2/latlong.dart' as ll;
import 'package:material_ui/material_ui.dart';

import '../../core/diagnostics/log.dart';
import '../../core/geo/device_location.dart';
import '../../core/sync/retry_load.dart';
import '../../core/widgets/app_toast.dart';
import '../../core/widgets/character_limit.dart';
import '../../core/widgets/field_action_button.dart';
import '../../core/widgets/field_error.dart';
import '../../core/widgets/load_error_view.dart';
import '../../core/widgets/tap_target.dart';
import '../../core/widgets/unsaved_changes.dart';
import '../../l10n/gen/app_localizations.dart';
import '../../routing/branch_local_navigation.dart';
import '../../theming/brand_dimens.dart';
import '../../theming/brand_tokens.dart';
import '../../theming/brand_widgets.dart';
import '../organization/organization_repository.dart';
import '../sync/save_time_validation.dart';
import 'apiaries_repository.dart';
import 'apiary_location_picker_screen.dart';
import 'map_chrome.dart';
import 'map_tile_sources.dart';

/// Default map-picker center/zoom when no location is set yet — same
/// mainland-Portugal default as apiary_map_screen.dart's `_fallbackCenter`
/// (the Melargil prototype and this project's dev-seed data are
/// Portugal-based).
const _pickerFallbackCenter = ll.LatLng(39.5, -8.0);
const _pickerFallbackZoom = 6.0;
const _pickerFocusedZoom = 13.0;

/// Street-level zoom the recenter control and "use current location" jump
/// the picker camera to (#420) — closer than [_pickerFocusedZoom]'s
/// place-into-context view, so after panning away the user lands right on
/// top of the pin, at a zoom fine enough to nudge it precisely.
const _pickerStreetZoom = 16.0;

/// The columns [ApiaryFormScreen] binds to a field of its own, and can
/// therefore put a save-time parity error against (#597). Anything the shared
/// description checks that is NOT listed here stays the pre-push pass's and the
/// server's business — `SyncOpDraft.validateColumns` drops it, which is part of
/// what keeps a defect in the description from making this form unsaveable.
///
/// `location` is not a column: it is the synthetic path the description reports
/// the apiary's lon/lat **pair** rule under, and this form has exactly one
/// control for it. Everything else here must be a real column of
/// [ApiariesRepository.draftForSave] — pinned by a test, because a column
/// renamed there but not here would silently turn the check off for that field
/// rather than fail anything.
const apiaryFormSyncCheckedColumns = {
  'name',
  'place_label',
  'notes',
  'registration_number',
  'location',
  'location_lat',
  'location_lon',
};

/// Create (when [apiaryId] is null) or edit an apiary. Writes go local-first
/// through the repository; there is no direct REST write (walking-skeleton.md
/// §4.4).
///
/// Location capture (#252, FR-AP-2/3/5): the map/proximity/measure features
/// already read the apiary's stored PostGIS location, but until this issue
/// the form never SET it, so an in-app-created apiary had no coordinates.
/// Two ways to set it, matching the AC: an embedded [_LocationPicker]
/// (`flutter_map`, tap to place/move the pin — reusing apiary_map_screen.dart's
/// satellite tile layer) and a "use current location" button (`geolocator`,
/// the same graceful-permission-handling pattern the map screen already
/// uses for its own user-location marker). An optional free-text
/// [_placeLabelController] (e.g. "Montargil") is stored independently.
///
/// The map picker is **collapsed by default** ([_mapPickerExpanded]) — it
/// expands inline only when the user taps "Set on map", or automatically
/// when editing an apiary that already has a location. Location is now
/// **mandatory** (FR-AP-7, #341 — the product owner's directed requirement
/// change): the form cannot be saved without one (see [_save]'s
/// [_locationError] check).
///
/// Collapsing the picker by default is purely a **density** choice: a fresh
/// create form reads as a short list of fields instead of opening on a 220px
/// map whose gesture region competes with the form's own scroll. It is NOT
/// what keeps Save reachable — Save (and, in edit mode, Delete) live in a
/// pinned action bar **outside** the scroll view (see [build]), so they stay
/// visible and tappable at any scroll offset, with the picker expanded, on
/// any viewport height. That pinning is the fix for the regression #341
/// created: once location became mandatory every creation had to expand the
/// picker, which — back when the actions were the last children of the
/// scrollable [Form] — pushed Save below the fold behind the map's
/// scroll-swallowing gesture region, leaving a valid form with no reachable
/// Save and no error explaining why (FR-UX-1, D-18).
class ApiaryFormScreen extends ConsumerStatefulWidget {
  const ApiaryFormScreen({this.apiaryId, super.key});

  final String? apiaryId;
  bool get isEdit => apiaryId != null;

  @override
  ConsumerState<ApiaryFormScreen> createState() => _ApiaryFormScreenState();
}

class _ApiaryFormScreenState extends ConsumerState<ApiaryFormScreen>
    with UnsavedChangesMixin {
  final _formKey = GlobalKey<FormState>();
  final _nameLimit = CharacterLimitFormatter(200);
  final _placeLabelLimit = CharacterLimitFormatter(200);
  final _notesLimit = CharacterLimitFormatter(10000);
  final _registrationNumberLimit = CharacterLimitFormatter(50);
  final _nameController = TextEditingController();
  final _notesController = TextEditingController();
  final _placeLabelController = TextEditingController();
  final _registrationNumberController = TextEditingController();

  /// Drives programmatic camera moves on the embedded [_LocationPicker]
  /// (#420) — its recenter control and "use current location" both call
  /// `move(...)` so the pin recenters live after the user has panned away,
  /// rather than a one-shot [MapOptions.initialCenter] that only applies
  /// when the picker is first built.
  final _pickerMapController = MapController();
  bool _busy = false;

  /// Set when the record to edit could not be shown. There is then no form:
  /// saving an empty one would write blanks over the record (#1077).
  Object? _loadError;
  bool _notOnDevice = false;

  /// The pin's current position, or null when no location is set — mirrors
  /// [Apiary.hasLocation]'s "both or neither" convention. Editable/clearable
  /// per #252's AC via [_LocationPicker]'s tap handler, the "use current
  /// location" action, and the "clear location" action.
  ll.LatLng? _location;
  bool _locationPermissionDenied = false;

  /// The location section's error line. Set to the localized "location is
  /// required" message when the user tries to save without a location
  /// (FR-AP-7, #341 — location is mandatory), and otherwise to whatever the
  /// save-time parity check reports for the lon/lat pair (#597 — the
  /// description's own `location`/`location_lat`/`location_lon` rules, which
  /// this form's single map pin stands for). Cleared as soon as a location is
  /// set (map tap / use-current-location) so the error never lingers past the
  /// fix. The location is a map pin held in [_location], not a text field, so
  /// a bare [FormField] carries this error.
  String? _locationError;

  /// Whether the inline map picker is expanded. Collapsed by default for
  /// form density, not for Save's reachability — the actions are pinned
  /// outside the scroll view (see the class doc comment). The user expands
  /// it via "Set on map", and it auto-expands when editing an apiary that
  /// already has a location so the existing pin is visible.
  bool _mapPickerExpanded = false;

  /// Whatever the save-time validation-parity check found last time [_save]
  /// ran (#597, FR-OF-2, D-12): the same evaluator and the same shared
  /// description the pre-push pass uses, run here so a rule the server would
  /// break on is reported **in this form, with the apiary still open** rather
  /// than as a needs-fix card after the next push.
  ///
  /// Read by the field validators below, so a failure lands in the same place
  /// as this form's own errors, announced by the framework the same way — no
  /// separate error surface. Recomputed on every save attempt, exactly like a
  /// `Form.validate()` pass, so a corrected value clears it.
  SaveTimeFieldErrors _syncErrors = const SaveTimeFieldErrors.none();

  /// One focus node per text field the save-time check can block on, in the
  /// order they appear, so [_focusFirstSyncError] can move the user (and a
  /// screen reader) to the offending one. This form's Save is pinned OUTSIDE
  /// the scroll view (see the class doc), so a failure on `notes` or the
  /// number — both far below the fold — would otherwise read as a Save button
  /// that did nothing at all.
  final _syncErrorFocusNodes = {
    'name': FocusNode(),
    'place_label': FocusNode(),
    'notes': FocusNode(),
    'registration_number': FocusNode(),
  };

  void _focusFirstSyncError() {
    for (final entry in _syncErrorFocusNodes.entries) {
      if (_syncErrors.contains(entry.key)) {
        // Focusing an off-screen field scrolls it into view, which is the
        // point: the message is useless where it can't be seen.
        entry.value.requestFocus();
        return;
      }
    }
  }

  @override
  void initState() {
    super.initState();
    if (widget.isEdit) _loadExisting();
  }

  @override
  void dispose() {
    _nameController.dispose();
    _notesController.dispose();
    _placeLabelController.dispose();
    _registrationNumberController.dispose();
    _pickerMapController.dispose();
    for (final node in _syncErrorFocusNodes.values) {
      node.dispose();
    }
    super.dispose();
  }

  // Wrapped in [loadWithoutMarkingDirty] (#345) so pre-filling the fields from
  // the existing apiary — which fires the Form's onChanged and the location
  // setters below — isn't mistaken for a user edit and doesn't arm the
  // unsaved-changes guard.
  Future<void> _loadExisting() => loadWithoutMarkingDirty(_loadExistingInner);

  Future<void> _loadExistingInner() async {
    setState(() {
      _busy = true;
      _loadError = null;
      _notOnDevice = false;
    });
    // HIGH finding: this used to have no error handling at all — a thrown
    // repository/lookup failure left `_busy` stuck true forever (an
    // indefinite spinner, no way out) with no message. l10n/messenger are
    // deliberately NOT grabbed here at the top (unlike _save/_delete, which
    // are always button-triggered): _loadExisting runs synchronously from
    // initState() up to its first `await`, and looking up an
    // InheritedWidget (AppLocalizations.of/ScaffoldMessenger.of) during
    // initState throws ("dependOnInheritedWidgetOfExactType() ... called
    // before initState() completed") — so they're only read inside the
    // catch block below, which can only run after the first await has
    // already suspended and resumed.
    try {
      final repo = await ref.read(apiariesRepositoryProvider.future);
      // Org-scoped like every other apiary read (#658, FR-TEN-2): editing a
      // stale deep link into another org's apiary must find nothing, exactly
      // as the list and the detail screen do.
      final org = await ref.read(organizationProvider.future);
      final existing = await repo.getById(
        widget.apiaryId!,
        organizationId: org?.id,
      );
      if (!mounted) return;
      if (existing == null) {
        _notOnDevice = true;
      } else {
        _nameController.text = existing.name;
        _notesController.text = existing.notes ?? '';
        _placeLabelController.text = existing.placeLabel ?? '';
        _registrationNumberController.text = existing.registrationNumber ?? '';
        if (existing.hasLocation) {
          _location = ll.LatLng(existing.locationLat!, existing.locationLon!);
          // Show the existing pin without an extra tap when editing a
          // located apiary — the collapse-by-default rule is about keeping
          // a fresh create form short, not hiding a location the apiary
          // already has.
          _mapPickerExpanded = true;
        }
      }
    } catch (e, st) {
      appLog('apiary load failed', name: 'apiaries', error: e, stackTrace: st);
      if (!mounted) return;
      _loadError = e;
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// "Use current location" (#252 AC): a fresh, explicit one-shot fetch via
  /// the module's shared [deviceLocationServiceProvider] (CRITICAL fix —
  /// this used to re-implement raw Geolocator.*/permission-handling calls
  /// directly, an independent copy of apiary_map_screen.dart's own
  /// (now-also-fixed) logic). Deliberately reads the *service* directly
  /// rather than the cached `deviceLocationProvider` (core/geo/
  /// device_location.dart): tapping this button means "get where I am
  /// RIGHT NOW", which should always re-request, not silently reuse
  /// whatever the list/map screens' shared cache last resolved to.
  /// [DeviceLocationService.current] never throws (its own doc comment) —
  /// it resolves to one of [DeviceLocation]'s variants — so no try/catch is
  /// needed here; the switch simply collapses every non-available variant
  /// onto the same "denied/unavailable" UI state.
  Future<void> _useCurrentLocation() async {
    final result = await ref.read(deviceLocationServiceProvider).current();
    // A tab keeps this form mounted after it is left (#968).
    if (!mounted || !isLiveLocation(context)) return;
    setState(() {
      switch (result) {
        case DeviceLocationAvailable(:final lon, :final lat):
          _location = ll.LatLng(lat, lon);
          _locationPermissionDenied = false;
          _locationError = null;
          // Reveal the pin that was just set so the user can confirm/adjust it.
          _mapPickerExpanded = true;
          // The pin lives outside the Form's field tree, so Form.onChanged
          // won't catch it — arm the unsaved-changes guard explicitly (#345).
          markUnsavedChanges();
          // Recenter the picker camera onto the just-fetched position at
          // street zoom (#420) — an already-built picker ignores its
          // initialCenter, so without this a fetch after the map was panned
          // away would set the pin off-screen.
          _recenterPicker(_location!);
        default:
          _locationPermissionDenied = true;
      }
    });
  }

  /// Moves the picker camera onto [point] at street zoom (#420). Deferred to
  /// after the frame because the picker's [FlutterMap] may have only just
  /// been inserted into the tree by the same [setState] that expanded it
  /// ([_mapPickerExpanded]) — the [MapController] isn't attached until that
  /// build completes, so calling `move` synchronously would throw.
  void _recenterPicker(ll.LatLng point) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _pickerMapController.move(point, _pickerStreetZoom);
    });
  }

  void _onMapTap(ll.LatLng point) {
    setState(() {
      _location = point;
      _locationPermissionDenied = false;
      _locationError = null;
    });
    markUnsavedChanges();
  }

  /// Opens the full-screen map picker (#421) so the pin can be placed
  /// precisely on a full viewport (the embedded 220px map is hard to aim on,
  /// especially with gloves — field-testing feedback). The picker carries the
  /// current pin in and returns the chosen [ll.LatLng] (or null on cancel);
  /// on a real choice we adopt it, clear any pending errors, and recenter the
  /// embedded picker onto it so the form's own small map reflects the change.
  Future<void> _openFullScreenPicker() async {
    final result = await showApiaryLocationPickerScreen(
      context,
      initialLocation: _location,
    );
    if (!mounted || result == null) return;
    setState(() {
      _location = result;
      _locationPermissionDenied = false;
      _locationError = null;
    });
    // The pin lives outside the Form's field tree, so Form.onChanged won't
    // catch it — arm the unsaved-changes guard explicitly (#345).
    markUnsavedChanges();
    // Reflect the newly-chosen pin on the embedded picker, which may have been
    // panned away (an already-built map ignores its initialCenter — #420).
    _recenterPicker(result);
  }

  void _clearLocation() {
    setState(() => _location = null);
    markUnsavedChanges();
  }

  void _toggleMapPicker() =>
      setState(() => _mapPickerExpanded = !_mapPickerExpanded);

  Future<void> _save() async {
    final l10n = AppLocalizations.of(context);
    final name = _nameController.text.trim();
    final notes = _notesController.text.trim();
    final placeLabel = _placeLabelController.text.trim();
    final registrationNumber = _registrationNumberController.text.trim();
    // Location is mandatory (FR-AP-7, #341): an apiary cannot be saved without
    // one. The map pin lives in [_location], outside the Form's field tree, so
    // it's validated here rather than via a TextFormField validator — surfaced
    // as [_locationError] next to the location section.
    final locationOk = _location != null;
    setState(() {
      // Run the save-time parity check BEFORE Form.validate(), so the field
      // validators below can read the result and report it inline (#597).
      _syncErrors = SaveTimeFieldErrors.check(
        ApiariesRepository.draftForSave(
          id: widget.apiaryId,
          name: name,
          notes: notes.isEmpty ? null : notes,
          placeLabel: placeLabel.isEmpty ? null : placeLabel,
          registrationNumber: registrationNumber.isEmpty
              ? null
              : registrationNumber,
          locationLon: _location?.longitude,
          locationLat: _location?.latitude,
        ),
        columns: apiaryFormSyncCheckedColumns,
      );
      _locationError = locationOk
          ? _syncErrors.messageForAny(l10n, const [
              'location',
              'location_lat',
              'location_lon',
            ])
          : l10n.apiaryLocationRequired;
    });
    final formOk = _formKey.currentState!.validate();
    if (!formOk || !locationOk || _locationError != null) {
      _focusFirstSyncError();
      return;
    }
    // The shell's Scaffold (not this screen's, which navigates away right
    // after) owns the messenger the toast should surface on — grabbed via
    // the root navigator's context before the local-first write completes
    // and this screen is popped (walking-skeleton.md §4.4: this confirms
    // the on-device write, not that it has synced — that's #58's job).
    final messenger = ScaffoldMessenger.of(context);
    holdExit();
    setState(() => _busy = true);
    // HIGH finding: no try/catch previously wrapped repo.update/create — a
    // thrown error left `_busy` stuck true forever (an indefinite spinner)
    // with no error message and no way to retry.
    try {
      final repo = await ref.read(apiariesRepositoryProvider.future);
      // The form no longer sets any counter (#346, D-20): hive count and
      // every other counter type are managed on the detail screen, so create
      // omits hiveCount ("no counter set at creation") and edit never touches
      // the counter rows here.
      if (widget.isEdit) {
        await repo.update(
          widget.apiaryId!,
          name: name,
          notes: notes.isEmpty ? null : notes,
          notesProvided: true,
          placeLabel: placeLabel.isEmpty ? null : placeLabel,
          placeLabelProvided: true,
          registrationNumber: registrationNumber.isEmpty
              ? null
              : registrationNumber,
          registrationNumberProvided: true,
          locationLon: _location?.longitude,
          locationLat: _location?.latitude,
          locationProvided: true,
        );
        if (!mounted) return;
        // Save is an intentional navigation — disarm the guard so it doesn't
        // prompt on the way out (#345).
        clearUnsavedChanges();
        context.go('/apiaries/${widget.apiaryId}');
      } else {
        await repo.create(
          name: name,
          notes: notes.isEmpty ? null : notes,
          placeLabel: placeLabel.isEmpty ? null : placeLabel,
          registrationNumber: registrationNumber.isEmpty
              ? null
              : registrationNumber,
          locationLon: _location?.longitude,
          locationLat: _location?.latitude,
        );
        if (!mounted) return;
        clearUnsavedChanges();
        context.go('/apiaries');
      }
      showAppToast(messenger, l10n.apiarySaveSuccess);
    } catch (e, st) {
      appLog('apiary save failed', name: 'apiaries', error: e, stackTrace: st);
      releaseExit();
      if (!mounted) return;
      setState(() => _busy = false);
      showAppToast(messenger, l10n.apiarySaveError);
    }
  }

  /// Delete confirmation (#255, FR-UX-1, D-18): the field-first checklist
  /// reserves interruption for destructive/hard-to-undo actions — delete is
  /// exactly that (a gloved mis-tap on the previously-immediate delete
  /// button destroyed the apiary and synced the deletion org-wide). Danger
  /// styling reuses the theme's error color (the same `destructive` tint
  /// `SecondaryActionButton` already applies to this very delete button),
  /// 44px+ targets via [PrimaryActionButton]/`TextButton` sized to
  /// [kMinTapTarget], and a semantics label naming the apiary. Confirm
  /// deletes and toasts as before; cancel is a no-op (dismisses only).
  Future<void> _confirmDelete() async {
    final name = _nameController.text.trim();
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (_) => DeleteApiaryConfirmDialog(apiaryName: name),
    );
    // MEDIUM finding: missing mounted check after the await, inconsistent
    // with the rest of the file (e.g. _save/_delete both check it
    // immediately after their own awaits) — without it, a screen disposed
    // while the dialog was open would call _delete(), which touches
    // context-dependent objects (AppLocalizations.of/ScaffoldMessenger.of)
    // on an unmounted State.
    if (!mounted) return;
    if (confirmed != true) return;
    await _delete();
  }

  Future<void> _delete() async {
    final l10n = AppLocalizations.of(context);
    final messenger = ScaffoldMessenger.of(context);
    holdExit();
    setState(() => _busy = true);
    // HIGH finding: no try/catch previously wrapped repo.delete — a thrown
    // error left `_busy` stuck true forever with no error message.
    try {
      final repo = await ref.read(apiariesRepositoryProvider.future);
      await repo.delete(widget.apiaryId!);
      if (!mounted) return;
      clearUnsavedChanges();
      context.go('/apiaries');
      showAppToast(messenger, l10n.apiaryDeleteSuccess);
    } catch (e, st) {
      appLog(
        'apiary delete failed',
        name: 'apiaries',
        error: e,
        stackTrace: st,
      );
      releaseExit();
      if (!mounted) return;
      setState(() => _busy = false);
      showAppToast(messenger, l10n.apiaryDeleteError);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    // No own AppBar/Scaffold here (unlike a standalone route): this screen is
    // pushed inside the app shell's Apiaries tab (FR-UX-2, #197), which
    // already renders the contextual back button + screen title in its own
    // header — a second AppBar here would double up that chrome.
    if (_loadError != null || _notOnDevice) {
      return LoadErrorView(
        message: _notOnDevice ? l10n.errorNotOnDevice : l10n.apiaryLoadError,
        error: _loadError,
        onRetry: () {
          retryLoad(ref, [apiariesRepositoryProvider]);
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
              // The fields scroll, the actions stay pinned — the same
              // structure journey_quick_create_sheet.dart already uses,
              // and the fix for the #341 regression described in the
              // class doc comment.
              // A single scroll view around EVERYTHING put Save last, below
              // a mandatory 220px map picker whose gesture region swallows
              // the drag that would scroll it back into view; on a short
              // viewport that left a fully valid form with an unreachable
              // Save and no error. Keeping the actions outside the
              // scrollable makes them reachable at any scroll offset,
              // picker state, viewport height, or text scale.
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Expanded(
                    child: SingleChildScrollView(
                      padding: const EdgeInsets.fromLTRB(24, 24, 24, 8),
                      child: AnnouncedForm(
                        formKey: _formKey,
                        // Any field edit arms the unsaved-changes guard (#345);
                        // edits outside the field tree (the map pin) call
                        // markUnsavedChanges directly. It also drops the last
                        // save attempt's parity verdict (#597) so a message
                        // can't sit under a value the user has already
                        // corrected — this form doesn't autovalidate, so
                        // without this the errorText would only be recomputed
                        // on the next Save.
                        onChanged: () {
                          markUnsavedChanges();
                          if (_syncErrors.isEmpty) return;
                          setState(
                            () =>
                                _syncErrors = const SaveTimeFieldErrors.none(),
                          );
                          // A FormFieldState keeps its cached errorText until
                          // validate() runs again, so clearing the verdict is
                          // not enough on a form that doesn't autovalidate.
                          // Only ever reached while a blocked save's errors
                          // are already on screen, so it can't turn this into
                          // a validate-as-you-type form. Not `validate()`,
                          // which would announce the other errors again.
                          _formKey.currentState?.validateGranularly();
                        },
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            // One label pattern throughout (#629, FR-UX-1):
                            // every label sits ABOVE its field via
                            // [LabeledField], the pattern
                            // docs/design/melargil-flutter-style.md
                            // documents — never animated into the box
                            // border. This form used to mix the two, and
                            // the seam showed: a static "Location" heading
                            // in its own type style landed directly above a
                            // Notes field whose label floated, so the
                            // column's baseline rhythm stuttered exactly
                            // where the two patterns met.
                            LabeledField(
                              label: l10n.apiaryNameLabel,
                              child: TextFormField(
                                key: const Key('apiary-name-field'),
                                controller: _nameController,
                                focusNode: _syncErrorFocusNodes['name'],
                                autofocus: !widget.isEdit,
                                maxLength: 200,
                                maxLengthEnforcement: MaxLengthEnforcement.none,
                                inputFormatters: [_nameLimit],
                                buildCounter: characterCounter(_nameController),
                                // The form's own "required" rule first, then
                                // whatever the shared sync description says
                                // about this column (#597), which also covers
                                // a name that did not come from typing.
                                validator: (v) =>
                                    (v == null || v.trim().isEmpty)
                                    ? l10n.apiaryNameRequired
                                    : _syncErrors.messageFor(l10n, 'name'),
                              ),
                            ),
                            const SizedBox(height: 16),
                            LabeledField(
                              label: l10n.apiaryPlaceLabelLabel,
                              child: TextFormField(
                                key: const Key('apiary-place-label-field'),
                                controller: _placeLabelController,
                                focusNode: _syncErrorFocusNodes['place_label'],
                                textInputAction: TextInputAction.next,
                                maxLength: 200,
                                maxLengthEnforcement: MaxLengthEnforcement.none,
                                inputFormatters: [_placeLabelLimit],
                                buildCounter: characterCounter(
                                  _placeLabelController,
                                ),
                                decoration: InputDecoration(
                                  hintText: l10n.apiaryPlaceLabelHint,
                                ),
                                validator: (_) =>
                                    _syncErrors.messageFor(l10n, 'place_label'),
                              ),
                            ),
                            const SizedBox(height: 16),
                            // Location is a GROUP, not one control — the
                            // status line and errors below, then the toggle,
                            // the picker and its own buttons, all of which
                            // announce themselves. So the label stays purely
                            // visual here (`labelsChild: false`) rather than
                            // being folded onto the live-region status line.
                            LabeledField(
                              label: l10n.apiaryLocationSectionLabel,
                              labelsChild: false,
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Semantics(
                                    liveRegion: true,
                                    child: Text(
                                      _location == null
                                          ? l10n.apiaryFormLocationNotSet
                                          : l10n.apiaryFormLocationSet(
                                              _location!.latitude
                                                  .toStringAsFixed(5),
                                              _location!.longitude
                                                  .toStringAsFixed(5),
                                            ),
                                      key: const Key('apiary-location-status'),
                                      style: Theme.of(context)
                                          .textTheme
                                          .bodySmall,
                                    ),
                                  ),
                                  if (_locationPermissionDenied) ...[
                                    const SizedBox(height: 4),
                                    Text(
                                      l10n.apiaryFormLocationPermissionDenied,
                                      key: const Key(
                                        'apiary-location-permission-denied',
                                      ),
                                      style: Theme.of(context)
                                          .textTheme
                                          .bodySmall
                                          ?.copyWith(
                                            color: Theme.of(context)
                                                .colorScheme
                                                .error,
                                          ),
                                    ),
                                  ],
                                  // Location-required validation error
                                  // (FR-AP-7, #341). A FormField, so that
                                  // [AnnouncedForm] speaks it in screen order.
                                  FormField<void>(
                                    forceErrorText: _locationError,
                                    // [_save] sets it just before validate().
                                    validator: (_) => _locationError,
                                    builder: (field) => _locationError == null
                                        ? const SizedBox.shrink()
                                        : Padding(
                                            padding: const EdgeInsets.only(
                                              top: 4,
                                            ),
                                            child: Semantics(
                                              // As a field's own error does
                                              // without announcements.
                                              liveRegion:
                                                  !MediaQuery.supportsAnnounceOf(
                                                    field.context,
                                                  ),
                                              child: Text(
                                                _locationError!,
                                                key: const Key(
                                                  'apiary-location-required-error',
                                                ),
                                                style: Theme.of(context)
                                                    .textTheme
                                                    .bodySmall
                                                    ?.copyWith(
                                                      color: Theme.of(context)
                                                          .colorScheme
                                                          .error,
                                                    ),
                                              ),
                                            ),
                                          ),
                                  ),
                                ],
                              ),
                            ),
                            // Location capture is COLLAPSED by default: only a
                            // single compact "set on map" toggle shows until the
                            // user opts in. This is a density choice — a fresh
                            // create form reads as a short list of fields rather
                            // than opening on an always-on 220px map whose gesture
                            // region competes with the form's scroll. Save no
                            // longer depends on it: the actions are pinned below
                            // this scroll view, so expanding the picker can't push
                            // them out of reach. When expanded, the full picker +
                            // "use current location" + "clear" appear.
                            const SizedBox(height: 8),
                            SecondaryActionButton(
                              key: const Key('apiary-toggle-map-button'),
                              label: _mapPickerExpanded
                                  ? l10n.apiaryHideMapAction
                                  : l10n.apiarySetOnMapAction,
                              icon: _mapPickerExpanded
                                  ? Icons.expand_less
                                  : Icons.map_outlined,
                              onPressed: _toggleMapPicker,
                            ),
                            if (_mapPickerExpanded) ...[
                              const SizedBox(height: 8),
                              _LocationPicker(
                                controller: _pickerMapController,
                                location: _location,
                                onTap: _onMapTap,
                                onMaximize: _openFullScreenPicker,
                                streetZoom: _pickerStreetZoom,
                              ),
                              const SizedBox(height: 8),
                              SecondaryActionButton(
                                key: const Key(
                                  'apiary-use-current-location-button',
                                ),
                                label: l10n.apiaryUseCurrentLocationAction,
                                icon: Icons.my_location,
                                onPressed: _useCurrentLocation,
                              ),
                              if (_location != null) ...[
                                const SizedBox(height: 8),
                                SecondaryActionButton(
                                  key: const Key(
                                    'apiary-clear-location-button',
                                  ),
                                  label: l10n.apiaryLocationClearAction,
                                  icon: Icons.location_off_outlined,
                                  onPressed: _clearLocation,
                                ),
                              ],
                            ],
                            const SizedBox(height: 16),
                            LabeledField(
                              label: l10n.apiaryNotesLabel,
                              child: TextFormField(
                                key: const Key('apiary-notes-field'),
                                controller: _notesController,
                                focusNode: _syncErrorFocusNodes['notes'],
                                minLines: 3,
                                maxLines: 6,
                                maxLength: 10000,
                                maxLengthEnforcement: MaxLengthEnforcement.none,
                                inputFormatters: [_notesLimit],
                                buildCounter: characterCounter(
                                  _notesController,
                                ),
                                textInputAction: TextInputAction.newline,
                                // No alignLabelWithHint: that only ever
                                // positioned the floating label this field
                                // no longer has.
                                decoration: InputDecoration(
                                  hintText: l10n.apiaryNotesHint,
                                ),
                                validator: (_) =>
                                    _syncErrors.messageFor(l10n, 'notes'),
                              ),
                            ),
                            const SizedBox(height: 16),
                            // Registration number (FR-AP-9, #296).
                            // Last in the form and hinted as an override:
                            // the number belongs to the BEEKEEPER, is
                            // normally set once on the organization (the
                            // organization-details screen under Account),
                            // and only needs filling in here when one
                            // organization covers several beekeepers.
                            // Leaving it empty is the ordinary case, not
                            // an omission.
                            LabeledField(
                              label: l10n.apiaryRegistrationNumberLabel,
                              child: TextFormField(
                                key: const Key(
                                  'apiary-registration-number-field',
                                ),
                                controller: _registrationNumberController,
                                focusNode:
                                    _syncErrorFocusNodes['registration_number'],
                                textInputAction: TextInputAction.done,
                                maxLength: 50,
                                maxLengthEnforcement: MaxLengthEnforcement.none,
                                inputFormatters: [_registrationNumberLimit],
                                buildCounter: characterCounter(
                                  _registrationNumberController,
                                ),
                                decoration: InputDecoration(
                                  hintText: l10n.apiaryRegistrationNumberHint,
                                ),
                                validator: (_) => _syncErrors.messageFor(
                                  l10n,
                                  'registration_number',
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                  // Pinned action bar. SafeArea (bottom only — the top is
                  // the scroll view's) keeps it clear of the home
                  // indicator / browser chrome. Delete is pinned alongside
                  // Save rather than left at the end of the scrollable
                  // content: the same map gesture region that used to trap
                  // Save would trap it too, and it's already protected
                  // against a gloved mis-tap by its confirmation dialog
                  // (#255). Both keep the shared field-action sizing
                  // (56px tall, well over the 44x44 floor — D-18, FR-UX-1)
                  // and their own semantics labels.
                  SafeArea(
                    top: false,
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(24, 8, 24, 16),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          PrimaryActionButton(
                            key: const Key('apiary-save-button'),
                            label: l10n.saveButton,
                            onPressed: _save,
                          ),
                          if (widget.isEdit) ...[
                            const SizedBox(height: 12),
                            SecondaryActionButton(
                              key: const Key('apiary-delete-button'),
                              label: l10n.deleteApiary,
                              icon: Icons.delete_outline,
                              destructive: true,
                              onPressed: _confirmDelete,
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
          );
  }
}

/// The embedded map-pin picker (#252 AC: "placing/dragging a pin on an
/// embedded map picker"). A single tap places/moves the pin — flutter_map
/// has no built-in draggable-marker gesture, and a tap-to-place interaction
/// is both simpler and already the established pattern this app's map
/// screen uses for its own tap-to-measure selection
/// (apiary_map_screen.dart's `_onApiaryTap`), so "drag" here means
/// "tap again elsewhere to move it" rather than a press-and-drag gesture —
/// fully equivalent for placing a pin, and far less finicky on a touchscreen
/// (especially gloved, FR-UX-1) than precision dragging would be. Reuses
/// the satellite tile layer + attribution apiary_map_screen.dart already
/// established (#257) rather than re-deriving a tile source, since a field
/// user recognizes terrain/tree cover for siting an apiary the same way
/// they do when browsing the full map.
class _LocationPicker extends StatelessWidget {
  const _LocationPicker({
    required this.controller,
    required this.location,
    required this.onTap,
    required this.onMaximize,
    required this.streetZoom,
  });

  final MapController controller;
  final ll.LatLng? location;
  final void Function(ll.LatLng) onTap;
  final VoidCallback onMaximize;
  final double streetZoom;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return Semantics(
      label: l10n.apiaryMapPickerLabel,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(12),
        child: SizedBox(
          key: const Key('apiary-location-picker'),
          height: 220,
          child: Stack(
            children: [
              FlutterMap(
                mapController: controller,
                options: MapOptions(
                  interactionOptions: mapInteractionOptions,
                  backgroundGridOptions: mapBackgroundGridOptions,
                  initialCenter: location ?? _pickerFallbackCenter,
                  initialZoom: location != null
                      ? _pickerFocusedZoom
                      : _pickerFallbackZoom,
                  onTap: (tapPosition, point) => onTap(point),
                ),
                children: [
                  mapTileLayer(
                    key: const Key('apiary-location-picker-tile-layer'),
                    // map_tile_sources.dart, not a literal: nginx.conf's CSP
                    // `connect-src` has to name this host (#671).
                    urlTemplate: satelliteTileUrlTemplate,
                  ),
                  if (location != null)
                    MarkerLayer(
                      markers: [
                        Marker(
                          key: const Key('apiary-location-picker-pin'),
                          point: location!,
                          width: 44,
                          height: 44,
                          // Honey by name, not via `colorScheme.primary`: a
                          // pin is a highlight over map imagery, the role
                          // honey keeps now that `primary` is the accent that
                          // has to read on a light surface (#627). Matches
                          // apiary_map_screen.dart's own pins.
                          child: const Icon(
                            Icons.location_on,
                            color: BrandTokens.honey,
                            size: 36,
                          ),
                        ),
                      ],
                    ),
                ],
              ),
              Positioned(
                right: 6,
                bottom: 4,
                child: MapAttributionChip(
                  text: l10n.apiaryMapAttributionEsri,
                  textKey: const Key('apiary-location-picker-attribution'),
                ),
              ),
              // "Maximize" control (#421) — opens the full-screen map picker
              // so the pin can be placed precisely on a full viewport (the
              // embedded 220px map is hard to aim on, especially with gloves).
              // Always shown (unlike recenter): the full-screen view is where
              // a first pin gets placed too, not only where an existing one is
              // adjusted. Top-left, clear of the top-right recenter control.
              // Gloves-friendly: [MapCircleControl] is ≥`kMinTapTarget` with a
              // Tooltip + Semantics label.
              Positioned(
                top: 6,
                left: 6,
                child: MapCircleControl(
                  itemKey: const Key('apiary-location-picker-maximize-button'),
                  icon: Icons.fullscreen,
                  tooltip: l10n.apiaryMapPickerMaximizeAction,
                  onTap: onMaximize,
                ),
              ),
              // "Recenter on the pin" control (#420) — a live recenter the
              // user can tap after panning the picker away, versus the pin's
              // one-shot placement. Only shown once a pin exists (there's
              // nothing to recenter on otherwise); the picker is already
              // built here, so [controller] is attached and `move` is safe to
              // call synchronously. Gloves-friendly: [MapCircleControl] is
              // ≥`kMinTapTarget`, with a Tooltip + Semantics label (WCAG 2.2
              // AA) — the same control the full-screen picker uses (#444).
              if (location != null)
                Positioned(
                  top: 6,
                  right: 6,
                  child: MapCircleControl(
                    itemKey: const Key(
                      'apiary-location-picker-recenter-button',
                    ),
                    icon: Icons.my_location,
                    tooltip: l10n.apiaryMapPickerRecenterAction,
                    onTap: () => controller.move(location!, streetZoom),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Confirmation dialog shown before deleting an apiary (#255, FR-UX-1,
/// D-18). Pulled out as its own public widget (rather than an inline
/// `showDialog` builder closure) so it's directly pumpable/testable without
/// needing the full [ApiaryFormScreen] to have finished loading an existing
/// apiary first — that screen's edit-mode data load depends on a real
/// PowerSync-backed repository this test environment can't stand up (see
/// apiary_form_screen_test.dart's doc comments on that existing limit); this
/// dialog has no such dependency, taking only the plain [apiaryName] string
/// to interpolate into its message.
///
/// The field-first checklist (docs/design/accessibility-field-ux-checklist.md)
/// reserves interruption for destructive/hard-to-undo actions — delete is
/// exactly that (a gloved mis-tap on the previously-immediate delete button
/// destroyed the apiary and synced the deletion org-wide). Danger styling
/// reuses the theme's error color (the same `destructive` tint
/// `SecondaryActionButton` already applies to the delete button that opens
/// this), 44px+ tap targets via [kMinTapTarget], and semantics labels naming
/// the apiary (via [AlertDialog]'s own title/content, which
/// `showDialog`/`AlertDialog` already exposes to a screen reader). Pops
/// `true` on confirm, `false` on cancel/dismiss — the caller
/// (`_ApiaryFormScreenState._confirmDelete`) only deletes on an explicit
/// `true`, so a barrier-dismiss or back-button dismissal is treated the same
/// as Cancel (#255 AC: "cancel is a no-op").
class DeleteApiaryConfirmDialog extends StatelessWidget {
  const DeleteApiaryConfirmDialog({required this.apiaryName, super.key});

  final String apiaryName;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    return AlertDialog(
      key: const Key('apiary-delete-confirm-dialog'),
      icon: Icon(Icons.warning_amber_rounded, color: theme.colorScheme.error),
      title: Text(l10n.deleteApiaryConfirmTitle),
      content: Text(l10n.deleteApiaryConfirmMessage(apiaryName)),
      actions: [
        TextButton(
          key: const Key('apiary-delete-confirm-cancel'),
          style: TextButton.styleFrom(
            minimumSize: const Size(kMinTapTarget, kMinTapTarget),
          ),
          onPressed: () => Navigator.of(context).pop(false),
          child: Text(l10n.deleteApiaryCancelAction),
        ),
        TextButton(
          key: const Key('apiary-delete-confirm-delete'),
          style: TextButton.styleFrom(
            foregroundColor: theme.colorScheme.error,
            minimumSize: const Size(kMinTapTarget, kMinTapTarget),
          ),
          onPressed: () => Navigator.of(context).pop(true),
          child: Text(l10n.deleteApiaryConfirmAction),
        ),
      ],
    );
  }
}
