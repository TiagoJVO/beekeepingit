import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/legacy.dart';
import 'package:go_router/go_router.dart';
import 'package:latlong2/latlong.dart' as ll;
import 'package:material_ui/material_ui.dart';

import '../../core/geo/device_location.dart';
import '../../core/geo/haversine.dart';
import '../../core/l10n/locale_formatting.dart';
import '../../core/sync/retry_load.dart';
import '../../core/widgets/app_toast.dart';
import '../../core/widgets/load_error_view.dart';
import '../../core/widgets/tap_target.dart';
import '../../l10n/gen/app_localizations.dart';
import '../../theming/brand_icons.dart';
import '../../theming/brand_tokens.dart';
import '../../theming/brand_widgets.dart';
import 'apiaries_repository.dart';
import 'apiary_map_info_sheet.dart';
import 'map_chrome.dart';
import 'map_tile_sources.dart';

/// Default map center/zoom when there's no better signal yet (no apiaries,
/// no user location) — mainland Portugal, since the Melargil prototype and
/// the project's dev-seed data are Portugal-based. Arbitrary but stable so
/// the map never renders at the whole-world default zoom.
const _fallbackCenter = ll.LatLng(39.5, -8.0);
const _fallbackZoom = 6.0;
const _focusedZoom = 12.0;

/// Street-level zoom the "my location" recenter control (#420) jumps the
/// camera to — close enough to read the roads/tracks around the user's
/// current position, versus [_focusedZoom]'s regional overview that only
/// frames the org's apiaries on open.
const _streetZoom = 16.0;

/// The two tile layers the map can render (#257, refines D-16). Satellite is
/// the default — field users recognize terrain/tree cover, not street
/// outlines — with a toggle down to streets (the original OSM layer) for
/// when road/place names are more useful.
enum MapLayer { satellite, streets }

/// Which [MapLayer] is currently active. A plain [StateProvider] — same
/// pattern as [apiariesViewProvider] in `apiaries_list_screen.dart` — rather
/// than a persisted preference: #257's AC only asks that the choice "survives
/// list<->map view switches within the session", not an app restart. Scoped
/// above the list/map [IndexedStack] (both views are built from the same
/// [ProviderScope]), so switching to the list and back to the map keeps
/// whatever layer was last selected, exactly like the tap-to-measure
/// selection already does.
final mapLayerProvider = StateProvider<MapLayer>((ref) => MapLayer.satellite);

/// Whether the map is in tap-to-measure ("ruler") mode (#388). Same
/// session-scoped [StateProvider] pattern as [mapLayerProvider] — survives
/// list<->map [IndexedStack] switches, resets on a fresh app session. OFF by
/// default: before #388, the ruler flow was permanently on, so a plain tap
/// on a pin could never do anything else (opening the apiary required a
/// non-discoverable long-press). With the ruler off, a tap instead opens the
/// apiary info sheet ([showApiaryMapInfoSheet]); toggling this ON restores
/// the tap-two-pins measuring flow.
final mapRulerModeProvider = StateProvider<bool>((ref) => false);

/// The apiary map view (#34, FR-AP-3) plus the tap-to-measure distance
/// overlay (#37, FR-AP-5, D-15). Renders a marker per apiary that has a
/// stored location (apiaries without one are silently skipped — #34 AC), a
/// distinct marker for the user's current location when available (#34 AC:
/// graceful empty/permission-denied handling), and a tap-two-pins
/// measurement flow that computes the haversine distance fully offline
/// (#37 AC) without depending on the server `/distance` endpoint (that
/// endpoint exists for contract-completeness/online-only callers —
/// services/apiaries/api/apiaries.go's getApiaryDistance — mirroring how
/// apiary CRUD writes never call the REST write API directly).
///
/// Tile source: satellite imagery (Esri World Imagery) by default, streets
/// (the public OSM/MapLibre demo endpoint) as the toggled-to alternative
/// (#257, refining D-16 — the tile *provider* for production traffic and
/// offline-tile caching remain a separate, deferred concern per the
/// narrowed Q-MAP; this screen only needs to render online without error
/// for a reasonable marker count, with correct attribution for whichever
/// source is active).
///
/// Embedded as a sibling view of [ApiariesListScreen] (#35, FR-AP-4) behind
/// the list/map segmented toggle, rather than its own pushed route — both
/// stay mounted in an [IndexedStack] so the tap-to-measure selection here
/// survives switching to the list and back (#35 AC: "switching views
/// preserves relevant context").
class ApiaryMapScreen extends ConsumerStatefulWidget {
  const ApiaryMapScreen({super.key});

  @override
  ConsumerState<ApiaryMapScreen> createState() => _ApiaryMapScreenState();
}

class _ApiaryMapScreenState extends ConsumerState<ApiaryMapScreen> {
  final _mapController = MapController();

  /// The tap-to-measure selection (D-15's "tap two pins", generalized by
  /// #388 to allow the user's own location as an endpoint): at most two
  /// [_MeasureEndpoint]s, in tap order. A third tap on a different apiary is
  /// treated as starting a fresh selection with that apiary (rather than
  /// being ignored) — simple, predictable, matches the Melargil prototype's
  /// single-slot-then-second-slot flow. Only meaningful while
  /// [mapRulerModeProvider] is ON — see [_onApiaryTap].
  final List<_MeasureEndpoint> _selected = [];

  /// Whether the camera still frames what arrives: apiaries that sync, or a
  /// location found, after the map was built. Not once a person moved it.
  bool _framesPoints = true;

  @override
  void dispose() {
    _mapController.dispose();
    super.dispose();
  }

  /// Ruler OFF (default, #388): a pin tap opens the info sheet — the
  /// selection flow below never runs, so there's nothing non-discoverable
  /// left needing a long-press. Ruler ON: the pre-#388 tap-to-select flow,
  /// now over [_MeasureEndpoint] rather than a bare [Apiary].
  void _onApiaryTap(Apiary apiary) {
    _framesPoints = false;
    if (!ref.read(mapRulerModeProvider)) {
      showApiaryMapInfoSheet(context, apiary: apiary);
      return;
    }
    final tapped = _ApiaryEndpoint(apiary);
    final sole = _selected.length == 1 ? _selected.first : null;
    if (sole is _ApiaryEndpoint && sole.apiary.id == apiary.id) {
      // Tapping the sole selected apiary again clears the selection.
      setState(_selected.clear);
      return;
    }
    setState(() {
      if (_selected.length >= 2) {
        _selected
          ..clear()
          ..add(tapped);
      } else {
        _selected.add(tapped);
      }
    });
  }

  /// "Use my location" (#388): inserts the current device location as a
  /// measurement endpoint, occupying one of the two selection slots exactly
  /// like tapping an apiary pin does — a no-op if it's already selected (the
  /// overlay hides the chip in that case anyway, this just guards against a
  /// stray extra call).
  void _addUserLocation(ll.LatLng point) {
    if (_selected.any((s) => s is _UserEndpoint)) return;
    final endpoint = _UserEndpoint(point);
    setState(() {
      if (_selected.length >= 2) {
        _selected
          ..clear()
          ..add(endpoint);
      } else {
        _selected.add(endpoint);
      }
    });
  }

  void _clearSelection() => setState(_selected.clear);

  /// "My location" recenter control (#420): reads a FRESH device fix (the
  /// [deviceLocationServiceProvider] "where am I RIGHT NOW" service the
  /// form's "use current location" already uses, not the cached
  /// [deviceLocationProvider] that drives the passive user marker) and moves
  /// the camera onto it at street-level zoom. A denied/disabled/unavailable
  /// fix degrades to a snackbar (the map's existing graceful-fallback UX,
  /// #34 AC) rather than throwing — [DeviceLocationService.current] never
  /// throws, so the switch simply collapses every non-available variant onto
  /// the same "location unavailable" message.
  Future<void> _recenterOnUser() async {
    final l10n = AppLocalizations.of(context);
    final messenger = ScaffoldMessenger.of(context);
    final result = await ref.read(deviceLocationServiceProvider).current();
    if (!mounted) return;
    switch (result) {
      case DeviceLocationAvailable(:final lon, :final lat):
        _framesPoints = false;
        _mapController.move(ll.LatLng(lat, lon), _streetZoom);
      default:
        showAppToast(messenger, l10n.apiaryMapLocationPermissionDenied);
    }
  }

  /// Toggling the ruler OFF clears any in-progress selection (#388 design
  /// step 6/test plan #7) — a stale two-apiary (or apiary+location)
  /// selection left over from ruler mode has no meaning once tapping a pin
  /// goes back to opening the info sheet.
  void _setRulerMode(bool enabled) {
    ref.read(mapRulerModeProvider.notifier).state = enabled;
    if (!enabled) {
      setState(_selected.clear);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final apiariesAsync = ref.watch(apiariesStreamProvider);
    final mapLayer = ref.watch(mapLayerProvider);
    final rulerMode = ref.watch(mapRulerModeProvider);
    // CRITICAL fix: share the SAME cached device-location fetch
    // apiaries_list_screen.dart's proximity-ordering banner already uses
    // (core/geo/device_location.dart's deviceLocationProvider) instead of
    // this screen independently re-implementing raw Geolocator.* calls —
    // that duplication meant opening the Apiaries tab fired TWO redundant
    // location/permission requests, since both this screen and the list
    // screen are alive at once inside the list/map IndexedStack (#35).
    final locationAsync = ref.watch(deviceLocationProvider);
    final userLocation = switch (locationAsync) {
      AsyncData(value: DeviceLocationAvailable(:final lon, :final lat)) =>
        ll.LatLng(lat, lon),
      _ => null,
    };
    // Denied/disabled/unavailable/error all degrade to the same "no user
    // marker, show the banner" state (#34 AC: graceful permission-denied
    // handling) — collapsing the old ad hoc boolean flags onto a single
    // switch over the DeviceLocation sealed type. Still loading is neither
    // (no marker yet, but no banner either — matches the pre-fix behavior
    // of showing nothing until resolved).
    final locationDenied = switch (locationAsync) {
      AsyncData(value: DeviceLocationAvailable()) => false,
      AsyncLoading() => false,
      _ => true,
    };

    return apiariesAsync.when(
      skipLoadingOnRefresh: !apiariesAsync.hasError,
      loading: () => const Center(child: CircularProgressIndicator()),
      error: (err, _) => LoadErrorView(
        message: l10n.apiariesError,
        error: err,
        onRetry: () => retryLoad(ref, [
          apiariesRepositoryProvider,
          apiariesStreamProvider,
        ]),
      ),
      data: (apiaries) {
        final located = apiaries.where((a) => a.hasLocation).toList();
        return Stack(
          children: [
            _Map(
              key: const Key('apiary-map'),
              controller: _mapController,
              apiaries: located,
              selected: _selected,
              userLocation: userLocation,
              userLocationLabel: l10n.apiaryMapUserLocationLabel,
              layer: mapLayer,
              framesPoints: () => _framesPoints,
              onMovedByHand: () => _framesPoints = false,
              onApiaryTap: _onApiaryTap,
              onApiaryDetail: (apiary) => context.go('/apiaries/${apiary.id}'),
            ),
            if (located.isEmpty)
              Center(
                child: Card(
                  margin: const EdgeInsets.all(24),
                  child: EmptyState(
                    key: const Key('apiary-map-empty'),
                    message: l10n.apiaryMapEmpty,
                    icon: BrandIcons.apiary,
                    compact: true,
                  ),
                ),
              ),
            if (locationDenied)
              Positioned(
                // Right inset leaves room for the layer toggle in the
                // opposite top-right corner (below) so a long permission
                // message never renders underneath it.
                left: 12,
                right: 76,
                top: 12,
                child: MapInfoBanner(
                  key: const Key('apiary-map-location-denied'),
                  message: l10n.apiaryMapLocationPermissionDenied,
                  icon: Icons.location_disabled,
                ),
              ),
            Positioned(
              top: 12,
              right: 12,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  _MapLayerToggle(
                    layer: mapLayer,
                    onChanged: (layer) =>
                        ref.read(mapLayerProvider.notifier).state = layer,
                  ),
                  const SizedBox(height: 8),
                  _MapRulerToggle(active: rulerMode, onChanged: _setRulerMode),
                  const SizedBox(height: 8),
                  _MapRecenterButton(onTap: _recenterOnUser),
                ],
              ),
            ),
            // Attribution rides directly above the measure overlay in the
            // same bottom-anchored Positioned (a Column) rather than being
            // pinned to the screen's literal bottom-left corner the way
            // flutter_map's own attribution widgets are: the measure card
            // already occupies that corner's row (always — its hint shows
            // even with nothing selected), and its height varies with text
            // wrapping at narrow widths, so a separately-positioned
            // attribution with a fixed bottom offset either collides with it
            // or floats at the wrong height. Sharing the Positioned also
            // bounds the attribution's width (left+right insets), so the
            // long Esri credit line wraps on phones instead of overflowing
            // off-screen.
            Positioned(
              left: 12,
              right: 12,
              bottom: 12,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  _MapAttribution(
                    key: const Key('apiary-map-attribution'),
                    layer: mapLayer,
                  ),
                  // The measure overlay (and its "tap two apiaries" banner)
                  // only renders while the ruler is ON (#388) — off by
                  // default, a plain tap opens the info sheet instead, and
                  // this permanent bottom banner would be a misleading
                  // holdover from the old always-on measuring flow.
                  if (rulerMode) ...[
                    const SizedBox(height: 6),
                    _MeasureOverlay(
                      key: const Key('apiary-map-measure-overlay'),
                      selected: _selected,
                      onClear: _clearSelection,
                      userLocation: userLocation,
                      onUseMyLocation: () => _addUserLocation(userLocation!),
                    ),
                  ],
                ],
              ),
            ),
          ],
        );
      },
    );
  }
}

/// One endpoint of the tap-to-measure selection (#388): either an apiary
/// pin ([_ApiaryEndpoint]) or the user's own current location
/// ([_UserEndpoint]) — generalized from the pre-#388 bare `List<Apiary>` so
/// "measure from my location" can occupy a selection slot exactly like an
/// apiary does, without [_MeasureOverlay]/[haversineDistanceKm] needing to
/// know which kind of endpoint it's looking at.
sealed class _MeasureEndpoint {
  const _MeasureEndpoint();

  double get lat;
  double get lon;

  /// The name shown in the selection hint/result text (#388 design: "the
  /// apiary's name, or l10n.apiaryMapUserLocationLabel ... for
  /// _UserEndpoint").
  String displayName(AppLocalizations l10n);
}

class _ApiaryEndpoint extends _MeasureEndpoint {
  const _ApiaryEndpoint(this.apiary);

  final Apiary apiary;

  @override
  double get lat => apiary.locationLat!;
  @override
  double get lon => apiary.locationLon!;
  @override
  String displayName(AppLocalizations l10n) => apiary.name;
}

class _UserEndpoint extends _MeasureEndpoint {
  const _UserEndpoint(this.point);

  final ll.LatLng point;

  @override
  double get lat => point.latitude;
  @override
  double get lon => point.longitude;
  @override
  String displayName(AppLocalizations l10n) => l10n.apiaryMapUserLocationLabel;
}

class _Map extends StatefulWidget {
  const _Map({
    super.key,
    required this.controller,
    required this.apiaries,
    required this.selected,
    required this.userLocation,
    required this.userLocationLabel,
    required this.layer,
    required this.framesPoints,
    required this.onMovedByHand,
    required this.onApiaryTap,
    required this.onApiaryDetail,
  });

  final MapController controller;
  final List<Apiary> apiaries;
  final List<_MeasureEndpoint> selected;
  final ll.LatLng? userLocation;
  final String userLocationLabel;
  final MapLayer layer;
  final bool Function() framesPoints;
  final VoidCallback onMovedByHand;
  final void Function(Apiary) onApiaryTap;
  final void Function(Apiary) onApiaryDetail;

  /// Every point the initial camera should frame: all located apiaries plus
  /// the user location when known. Fitting bounds (rather than centering on
  /// a single apiary at a fixed zoom) is what keeps every marker actually
  /// visible/tappable on open, regardless of how spread out the org's
  /// apiaries are (#34 AC: "renders without error ... across a reasonable
  /// number of markers").
  List<ll.LatLng> get _framedPoints => [
    for (final a in apiaries) ll.LatLng(a.locationLat!, a.locationLon!),
    ?userLocation,
  ];

  @override
  State<_Map> createState() => _MapState();
}

class _MapState extends State<_Map> {
  /// The map's own, which a banner or the keyboard changes.
  Size _size = Size.zero;

  bool _isSelected(Apiary a) =>
      widget.selected.any((s) => s is _ApiaryEndpoint && s.apiary.id == a.id);

  /// Extra top/bottom padding keeps the initial fit clear of this screen's
  /// own overlays — the permission-denied banner (top, when shown) and the
  /// bottom-anchored column (attribution + tap-to-measure card) — so a
  /// marker isn't first shown obscured (and untappable) underneath either
  /// one.
  ///
  /// The bottom figure is bigger than the top one because that corner
  /// carries MORE than the measure card: the Esri/OSM attribution rides
  /// directly above it in the same Positioned column (see its own note
  /// below), and a marker's icon is anchored at its centre, so half its
  /// 60px box hangs below the point being framed. 96 only covered the card
  /// itself, which left the southernmost marker sitting under the
  /// attribution — visible, but swallowing every tap meant for the pin.
  CameraFit? _fit() {
    final points = widget._framedPoints;
    if (points.isEmpty) return null;
    final labelScaler = MediaQuery.textScalerOf(context);
    // Half a name on each side, and the column of buttons on the right.
    final name = labelScaler.scale(66) + 8;
    // Enlarged, the attribution takes more lines, each of them taller.
    final wanted = EdgeInsets.fromLTRB(
      name,
      96,
      name + 56,
      56 + labelScaler.scale(96),
    );
    // A small map keeps room for the points themselves: with none, the camera
    // would show the whole world.
    final across = math.min(1.0, _size.width * 0.85 / wanted.horizontal);
    final down = math.min(1.0, _size.height * 0.7 / wanted.vertical);
    return CameraFit.bounds(
      bounds: LatLngBounds.fromPoints(points),
      padding: EdgeInsets.fromLTRB(
        wanted.left * across,
        wanted.top * down,
        wanted.right * across,
        wanted.bottom * down,
      ),
      maxZoom: _focusedZoom,
    );
  }

  @override
  void didUpdateWidget(_Map old) {
    super.didUpdateWidget(old);
    if (!listEquals(old._framedPoints, widget._framedPoints)) _frameAgain();
  }

  void _frameAgain() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      // With no room at all the map has no camera yet.
      if (!mounted || _size.isEmpty || !widget.framesPoints()) return;
      final fit = _fit();
      if (fit != null) widget.controller.fitCamera(fit);
    });
  }

  @override
  Widget build(BuildContext context) {
    // A marker holds one line of text, which grows with the person's text size.
    final labelScaler = MediaQuery.textScalerOf(context);
    final markerHeight = 44 + labelScaler.scale(16);
    final points = widget._framedPoints;
    return LayoutBuilder(
      builder: (context, constraints) {
        if (_size != Size.zero && _size != constraints.biggest) _frameAgain();
        _size = constraints.biggest;
        return FlutterMap(
          mapController: widget.controller,
          options: MapOptions(
            interactionOptions: mapInteractionOptions,
            backgroundGridOptions: mapBackgroundGridOptions,
            initialCenter: points.isEmpty ? _fallbackCenter : points.first,
            initialZoom: _fallbackZoom,
            initialCameraFit: _fit(),
            onPositionChanged: (_, byHand) {
              if (byHand) widget.onMovedByHand();
            },
          ),
          children: [
            switch (widget.layer) {
              // Both templates come from map_tile_sources.dart rather than being
              // written out here: their hosts have to be named in nginx.conf's CSP
              // `connect-src` (flutter_map fetches tiles over package:http, i.e.
              // XHR on web — so connect-src, not img-src), and a URL that lives in
              // one place is a URL a test can hold that policy against. #671.
              MapLayer.satellite => mapTileLayer(
                key: const Key('apiary-map-tile-layer-satellite'),
                urlTemplate: satelliteTileUrlTemplate,
              ),
              MapLayer.streets => mapTileLayer(
                key: const Key('apiary-map-tile-layer-streets'),
                urlTemplate: streetsTileUrlTemplate,
              ),
            },
            MarkerLayer(
              // Counter-rotate every marker to the map's own rotation (#383) —
              // otherwise a two-finger map rotate tilts the apiary pins and the
              // user-location pin right along with the tiles, when a marker is a
              // fixed-orientation icon/label, not map content, and must stay
              // upright regardless of camera bearing.
              rotate: true,
              markers: [
                for (final apiary in widget.apiaries)
                  Marker(
                    key: Key('apiary-marker-${apiary.id}'),
                    point: ll.LatLng(apiary.locationLat!, apiary.locationLon!),
                    // Wider than the bare 56px pin so the persistent name label
                    // (#344) has room to render on its own chipped row beneath
                    // the icon without overflowing the marker's bounds. Height
                    // shrunk from 82 (#383): the hive-count badge that used to
                    // sit above the icon is gone.
                    width: labelScaler.scale(132),
                    height: markerHeight,
                    // The name grows downwards, away from the pin.
                    alignment: Alignment(0, 1 - 60 / markerHeight),
                    child: _ApiaryPin(
                      apiary: apiary,
                      selected: _isSelected(apiary),
                      onTap: () => widget.onApiaryTap(apiary),
                      onLongPress: () => widget.onApiaryDetail(apiary),
                    ),
                  ),
                if (widget.userLocation != null)
                  Marker(
                    key: const Key('apiary-map-user-marker'),
                    point: widget.userLocation!,
                    // As wide as an apiary pin, for the label.
                    width: labelScaler.scale(132),
                    height: markerHeight,
                    // The label grows upwards, away from the disc.
                    alignment: Alignment(0, 60 / markerHeight - 1),
                    child: _UserPin(label: widget.userLocationLabel),
                  ),
              ],
            ),
          ],
        );
      },
    );
  }
}

/// A single apiary marker: shows the apiary **name** on a chipped label
/// below the pin icon, highlighted when part of the current tap-to-measure
/// selection (#37 AC: the selection must be clear/usable). The hive count is
/// no longer painted on the pin itself (#383 — it cluttered the map and
/// rotated awkwardly with the camera); it stays reachable via the
/// [Semantics] label and the apiary detail screen the pin long-presses to.
/// The name (#344, FR-AP-3) is drawn
/// persistently — not merely tap-to-reveal — on an opaque surface chip so it
/// stays legible over both the satellite (default) and streets tile layers
/// (D-16); it was previously present only in the [Semantics] label, so
/// on-map apiaries could not be told apart. Tap selects/deselects for
/// measuring; long-press opens the apiary detail (a plain tap navigating away
/// would make the two-tap measure flow impossible to complete without leaving
/// the map).
class _ApiaryPin extends StatelessWidget {
  const _ApiaryPin({
    required this.apiary,
    required this.selected,
    required this.onTap,
    required this.onLongPress,
  });

  final Apiary apiary;
  final bool selected;
  final VoidCallback onTap;
  final VoidCallback onLongPress;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    // Honey by name, not via `colorScheme.primary`: a pin is a highlight over
    // map imagery ("the primary action + highlights", prototype §Design
    // tokens), which is a role honey keeps — unlike the surface-legible accent
    // `primary` now carries (#627). A selected pin is plum in both themes: the
    // dark theme's selection colour cannot be told from honey on a map.
    final color = selected ? BrandTokens.plum600 : BrandTokens.honey;
    return Semantics(
      button: true,
      label: '${apiary.name}, ${apiary.hiveCount}',
      // The name and count are already spoken via this explicit label; drop
      // the (now visible) child Text nodes from the semantics tree so a
      // screen reader announces the marker once, not the label plus each
      // rendered string.
      excludeSemantics: true,
      child: GestureDetector(
        onTap: onTap,
        onLongPress: onLongPress,
        behavior: HitTestBehavior.opaque,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          mainAxisAlignment: MainAxisAlignment.start,
          children: [
            Icon(Icons.location_on, color: color, size: 26),
            // Persistent name chip. Opaque surface fill (not a translucent
            // wash) so the text keeps its contrast over satellite imagery;
            // a matching outline in the selection color ties it to the pin
            // when this apiary is part of the measure selection.
            Container(
              key: Key('apiary-marker-name-${apiary.id}'),
              constraints: BoxConstraints(
                maxWidth: MediaQuery.textScalerOf(context).scale(124),
              ),
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
              decoration: BoxDecoration(
                color: theme.colorScheme.surface,
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: color, width: selected ? 2 : 1),
              ),
              child: Text(
                apiary.name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.center,
                style: theme.textTheme.labelSmall?.copyWith(
                  color: theme.colorScheme.onSurface,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// The distinct user-location marker (#34 AC — "distinct marker for the
/// user's current location"), labeled per the Melargil prototype's "Você".
class _UserPin extends StatelessWidget {
  const _UserPin({required this.label});

  final String label;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Semantics(
      label: label,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
            decoration: BoxDecoration(
              color: BrandTokens.info,
              borderRadius: BorderRadius.circular(12),
            ),
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.labelSmall?.copyWith(
                color: BrandTokens.paper,
                fontWeight: FontWeight.bold,
              ),
            ),
          ),
          // A disc behind it, so that the blue is seen over any imagery.
          Container(
            decoration: const BoxDecoration(
              color: BrandTokens.paper,
              shape: BoxShape.circle,
            ),
            padding: const EdgeInsets.all(2),
            child: const Icon(
              BrandIcons.youAreHere,
              color: BrandTokens.info,
              size: 20,
            ),
          ),
        ],
      ),
    );
  }
}

/// The satellite/streets layer toggle (#257, FR-AP-3, refining D-16). Same
/// gloves-friendly segmented-control shape as
/// `apiaries_list_screen.dart`'s `_ApiariesViewToggle`/`_ToggleSegment`
/// (≥[kMinTapTarget] per segment, `Semantics` labels, `Tooltip`s, visible
/// Material focus/hover) — reused here rather than re-derived so the map's
/// own in-screen control matches the app's one established toggle pattern.
/// Positioned top-right by the caller, clear of the measure overlay (bottom)
/// and the location-denied banner (top-left, inset to leave room for this).
class _MapLayerToggle extends StatelessWidget {
  const _MapLayerToggle({required this.layer, required this.onChanged});

  final MapLayer layer;
  final ValueChanged<MapLayer> onChanged;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    return Semantics(
      container: true,
      label: l10n.apiaryMapLayerToggleLabel,
      child: Material(
        key: const Key('apiary-map-layer-toggle'),
        color: theme.colorScheme.surfaceContainerHighest,
        elevation: 2,
        borderRadius: BorderRadius.circular(12),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            _MapLayerToggleSegment(
              itemKey: const Key('apiary-map-layer-satellite-button'),
              icon: Icons.satellite_alt_outlined,
              selectedIcon: Icons.satellite_alt,
              tooltip: l10n.apiaryMapLayerSatelliteAction,
              selected: layer == MapLayer.satellite,
              onTap: () => onChanged(MapLayer.satellite),
            ),
            _MapLayerToggleSegment(
              itemKey: const Key('apiary-map-layer-streets-button'),
              icon: BrandIcons.map,
              selectedIcon: BrandIcons.mapSelected,
              tooltip: l10n.apiaryMapLayerStreetsAction,
              selected: layer == MapLayer.streets,
              onTap: () => onChanged(MapLayer.streets),
            ),
          ],
        ),
      ),
    );
  }
}

class _MapLayerToggleSegment extends StatelessWidget {
  const _MapLayerToggleSegment({
    required this.itemKey,
    required this.icon,
    required this.selectedIcon,
    required this.tooltip,
    required this.selected,
    required this.onTap,
  });

  final Key itemKey;
  final IconData icon;
  final IconData selectedIcon;
  final String tooltip;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Semantics(
      button: true,
      selected: selected,
      label: tooltip,
      child: Tooltip(
        message: tooltip,
        // The label says it: on the web it would be spoken twice.
        excludeFromSemantics: true,
        child: InkWell(
          key: itemKey,
          borderRadius: BorderRadius.circular(12),
          onTap: onTap,
          child: Container(
            constraints: const BoxConstraints(
              minWidth: kMinTapTarget,
              minHeight: kMinTapTarget,
            ),
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: selected ? theme.colorScheme.secondary : null,
              borderRadius: BorderRadius.circular(12),
            ),
            child: Icon(
              selected ? selectedIcon : icon,
              size: 22,
              color: selected
                  ? theme.colorScheme.onSecondary
                  : theme.colorScheme.onSurfaceVariant,
            ),
          ),
        ),
      ),
    );
  }
}

/// The ruler (tap-to-measure) mode toggle (#388) — placed directly under
/// [_MapLayerToggle] in the same top-right corner, wrapping a single
/// [_MapLayerToggleSegment] (reused verbatim for the identical
/// gloves-friendly shape/semantics/tap-target) in its own [Material] rather
/// than sharing [_MapLayerToggle]'s: this toggle is a plain on/off switch,
/// not a same-slot pick-one-of-N segmented control, so it doesn't belong
/// inside that other widget's own [Column]/[Semantics] container.
class _MapRulerToggle extends StatelessWidget {
  const _MapRulerToggle({required this.active, required this.onChanged});

  final bool active;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    return Material(
      color: theme.colorScheme.surfaceContainerHighest,
      elevation: 2,
      borderRadius: BorderRadius.circular(12),
      child: _MapLayerToggleSegment(
        itemKey: const Key('apiary-map-ruler-toggle'),
        icon: Icons.straighten_outlined,
        selectedIcon: Icons.straighten,
        tooltip: l10n.apiaryMapRulerToggleAction,
        selected: active,
        onTap: () => onChanged(!active),
      ),
    );
  }
}

/// The "my location" recenter control (#420) — placed directly under the
/// layer/ruler toggles in the same top-right corner, reusing
/// [_MapLayerToggleSegment] verbatim for the identical gloves-friendly
/// shape (≥[kMinTapTarget], `Semantics` label, `Tooltip`, Material
/// focus/hover). Unlike the toggles this is a one-shot action button, not an
/// on/off state, so it always renders its plain (never-"selected") segment;
/// the tap reads a fresh device fix and moves the camera to street level.
class _MapRecenterButton extends StatelessWidget {
  const _MapRecenterButton({required this.onTap});

  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    return Material(
      color: theme.colorScheme.surfaceContainerHighest,
      elevation: 2,
      borderRadius: BorderRadius.circular(12),
      child: _MapLayerToggleSegment(
        itemKey: const Key('apiary-map-recenter-button'),
        icon: BrandIcons.youAreHere,
        selectedIcon: BrandIcons.youAreHere,
        tooltip: l10n.apiaryMapRecenterAction,
        selected: false,
        onTap: onTap,
      ),
    );
  }
}

/// Attribution for the active tile source (#257 AC: "Proper attribution
/// overlay for the active tile source"), resolving [MapLayer] to the credit
/// line that layer's provider requires — Esri's terms require "Powered by
/// Esri" plus source credits for World Imagery, OSM's require
/// "© OpenStreetMap contributors".
///
/// Only that resolution lives here; the chip itself is the shared
/// [MapAttributionChip] the two location pickers also render (#444), which is
/// where the "permanently visible, never behind a tap" rationale is written
/// down — this screen is the only one of the three with a layer to switch on.
class _MapAttribution extends StatelessWidget {
  const _MapAttribution({super.key, required this.layer});

  final MapLayer layer;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return MapAttributionChip(
      text: switch (layer) {
        MapLayer.satellite => l10n.apiaryMapAttributionEsri,
        MapLayer.streets => l10n.apiaryMapAttributionOsm,
      },
      textKey: const Key('apiary-map-attribution-text'),
    );
  }
}

/// The tap-to-measure result/hint card (#37, D-15; only shown while the
/// ruler is ON, #388). Shows the running selection state hint until two
/// endpoints are picked, then the computed haversine distance in km plus a
/// clear action to reset (#37 AC: "the selection mechanism ... is clear and
/// usable"). [userLocation] gates the "Use my location" chip (#388): shown
/// only when a location is actually available and not already selected —
/// when it's null (denied/disabled/unavailable), apiary-to-apiary measuring
/// still works exactly as before, just without that shortcut.
class _MeasureOverlay extends StatelessWidget {
  const _MeasureOverlay({
    super.key,
    required this.selected,
    required this.onClear,
    required this.userLocation,
    required this.onUseMyLocation,
  });

  final List<_MeasureEndpoint> selected;
  final VoidCallback onClear;
  final ll.LatLng? userLocation;
  final VoidCallback onUseMyLocation;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);

    String text;
    if (selected.length < 2) {
      text = selected.isEmpty
          ? l10n.apiaryMapMeasureHintSelectFirst
          : l10n.apiaryMapMeasureHintSelectSecond(
              selected.first.displayName(l10n),
            );
    } else {
      final from = selected[0];
      final to = selected[1];
      final km = haversineDistanceKm(
        lat1: from.lat,
        lon1: from.lon,
        lat2: to.lat,
        lon2: to.lon,
      );
      text = l10n.apiaryMapMeasureResult(
        from.displayName(l10n),
        to.displayName(l10n),
        // Locale-aware formatting (MEDIUM finding — was locale-unaware
        // km.toStringAsFixed(2)), matching apiaries_list_screen.dart's own
        // per-row distance display (LocaleFormatting.decimal, NFR-I18N-1):
        // PT renders `47,60` (comma decimal separator) vs EN's `47.60`.
        LocaleFormatting.of(context).decimal(km, decimalDigits: 2),
      );
    }

    final showUseMyLocation =
        userLocation != null && !selected.any((s) => s is _UserEndpoint);

    return Material(
      key: const Key('apiary-map-measure-text'),
      color: theme.colorScheme.surface,
      borderRadius: BorderRadius.circular(12),
      elevation: 3,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(
                  Icons.straighten,
                  size: 20,
                  color: theme.colorScheme.primary,
                ),
                const SizedBox(width: 10),
                Expanded(child: Text(text, style: theme.textTheme.bodyMedium)),
                if (selected.isNotEmpty)
                  TextButton(
                    key: const Key('apiary-map-measure-clear'),
                    style: TextButton.styleFrom(
                      minimumSize: const Size(kMinTapTarget, kMinTapTarget),
                    ),
                    onPressed: onClear,
                    child: Text(l10n.apiaryMapMeasureClear),
                  ),
              ],
            ),
            if (showUseMyLocation)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: ActionChip(
                  key: const Key('apiary-map-measure-from-me'),
                  avatar: Icon(
                    BrandIcons.youAreHere,
                    size: 16,
                    color: theme.colorScheme.primary,
                  ),
                  label: Text(l10n.apiaryMapMeasureFromMyLocation),
                  onPressed: onUseMyLocation,
                ),
              ),
          ],
        ),
      ),
    );
  }
}
