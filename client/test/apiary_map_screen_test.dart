import 'dart:async';

import 'package:beekeepingit_client/app.dart';
import 'package:beekeepingit_client/core/auth/auth_controller.dart';
import 'package:beekeepingit_client/core/geo/device_location.dart';
import 'package:beekeepingit_client/core/geo/haversine.dart';
import 'package:beekeepingit_client/features/activities/activities_repository.dart';
import 'package:beekeepingit_client/features/apiaries/apiaries_repository.dart';
import 'package:beekeepingit_client/features/apiaries/apiary_map_screen.dart';
import 'package:beekeepingit_client/features/journeys/journeys_repository.dart';
import 'package:beekeepingit_client/features/organization/organization_repository.dart';
import 'package:beekeepingit_client/features/profile/profile_repository.dart';
import 'package:beekeepingit_client/features/todos/todos_repository.dart';
import 'package:beekeepingit_client/l10n/gen/app_localizations.dart';
import 'package:beekeepingit_client/shell/app_shell.dart';
import 'package:beekeepingit_client/theming/brand_tokens.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart' as intl;
import 'package:latlong2/latlong.dart' show LatLng;
import 'package:material_ui/material_ui.dart';

import 'support/a11y_matchers.dart';

/// A deterministic fake for [DeviceLocationService] (#34 AC — the map's
/// permission-denied path must be testable without depending on the real
/// `geolocator` plugin's MethodChannel, which has no handler under
/// flutter_test). CRITICAL finding fix: this replaces the previous
/// `GeolocatorPlatform.instance` fake — the map screen now goes through
/// `deviceLocationServiceProvider` (core/geo/device_location.dart) the same
/// way apiaries_list_screen_test.dart already overrides it, rather than the
/// screen reaching past that abstraction to the raw plugin. [result] is
/// returned from every [current] call, letting a test fix the location
/// outcome (available, denied, disabled, ...) deterministically. [onCalled]
/// (optional) lets a test count invocations — see the "only ONE location
/// request" regression test below.
class _FakeDeviceLocationService implements DeviceLocationService {
  const _FakeDeviceLocationService(this.result, {this.onCalled});
  final DeviceLocation result;
  final void Function()? onCalled;

  @override
  Future<DeviceLocation> current() async {
    onCalled?.call();
    return result;
  }
}

/// Mirrors widget_test.dart's onboarding-gate stubs (profile/organization
/// already complete) so these tests reach the apiaries tab directly.
class _CompleteProfileController extends ProfileController {
  _CompleteProfileController({this.locale = 'en'});

  final String locale;

  @override
  Future<Profile> build() async => Profile(
    id: 'test-user',
    name: 'Test User',
    email: 'test@example.com',
    locale: locale,
    profileComplete: true,
    createdAt: DateTime.utc(2026, 1, 1),
    updatedAt: DateTime.utc(2026, 1, 1),
  );
}

class _ExistingOrganizationController extends OrganizationController {
  @override
  Future<Organization?> build() async => Organization(
    id: 'test-org',
    name: 'Test Apiary Co.',
    address: '',
    createdBy: 'test-user',
    role: 'admin',
    createdAt: DateTime.utc(2026, 1, 1),
    updatedAt: DateTime.utc(2026, 1, 1),
  );
}

const _serraNorte = Apiary(
  id: 'a1',
  name: 'Serra Norte',
  hiveCount: 5,
  locationLon: -8.6109,
  locationLat: 41.1496,
);
const _valeDasEguas = Apiary(
  id: 'a2',
  name: 'Vale das Éguas',
  hiveCount: 8,
  locationLon: -8.4265,
  locationLat: 41.5503,
);
const _semLocal = Apiary(id: 'a3', name: 'Sem Local', hiveCount: 2);

/// [locationService] defaults to reporting location services disabled —
/// the same "no user marker, denied banner shown" branch the previous
/// `GeolocatorPlatform` fake exercised by default, now driven through
/// `deviceLocationServiceProvider` (CRITICAL fix — both the map screen and
/// the list's proximity-ordering banner share this one override, matching
/// how they share the real `deviceLocationProvider` cache in production).
Widget _buildApp(
  List<Apiary> apiaries, {
  DeviceLocationService? locationService,
  String profileLocale = 'en',
  List<Todo>? todos,
}) {
  return ProviderScope(
    overrides: [
      isAuthenticatedProvider.overrideWithValue(true),
      apiariesStreamProvider.overrideWith((ref) => Stream.value(apiaries)),
      deviceLocationServiceProvider.overrideWithValue(
        locationService ??
            const _FakeDeviceLocationService(DeviceLocationServicesDisabled()),
      ),
      // The stored profile locale now drives the app's UI language (#340),
      // so a test exercising PT formatting sets it here rather than forcing
      // the device locale.
      profileProvider.overrideWith(
        () => _CompleteProfileController(locale: profileLocale),
      ),
      organizationProvider.overrideWith(_ExistingOrganizationController.new),
      // Only overridden when a test actually cares about the apiary info
      // sheet's open-todo count (#388) — defaults to empty so every other
      // test in this file (none of which touch todos) is unaffected.
      todosStreamProvider.overrideWith((ref) => Stream.value(todos ?? [])),
      // Home is the app's landing screen (#658, D-35), so every whole-app
      // pump here boots through it and it composes all four org-scoped
      // streams (home_providers.dart) — stub the two this file doesn't
      // otherwise use so the boot never reaches a real repository chain.
      journeysStreamProvider.overrideWith(
        (ref) => Stream.value(const <Journey>[]),
      ),
      activitiesStreamProvider.overrideWith(
        (ref) => Stream.value(const <Activity>[]),
      ),
    ],
    child: const BeekeepingitApp(),
  );
}

/// Switches to the map view via the list/map toggle's map segment (#34, #35).
/// The app lands on the Home tab (#658, D-35), so this first navigates to the
/// Apiaries tab (where the list/map toggle lives) before toggling to map.
Future<void> _goToMap(
  WidgetTester tester, {
  DeviceLocationService? locationService,
  String profileLocale = 'en',
  List<Todo>? todos,
}) async {
  await tester.pumpWidget(
    _buildApp(
      [_serraNorte, _valeDasEguas, _semLocal],
      locationService: locationService,
      profileLocale: profileLocale,
      todos: todos,
    ),
  );
  await tester.pumpAndSettle();
  await tester.tap(find.byKey(const Key('shell-tab-apiaries')));
  await tester.pumpAndSettle();
  await tester.tap(find.byKey(const Key('apiaries-view-map-button')));
  await tester.pumpAndSettle();
}

/// Enables the ruler (tap-to-measure) mode via the toggle added by #388 — OFF
/// is now the default, so every test that exercises the old always-on
/// measuring flow must explicitly opt in first.
Future<void> _enableRuler(WidgetTester tester) async {
  await tester.tap(find.byKey(const Key('apiary-map-ruler-toggle')));
  await tester.pumpAndSettle();
}

/// Taps a flutter_map [Marker] by [key]. flutter_map positions markers via
/// its own internal Stack/MobileLayerTransformer, whose paint transform
/// WidgetController.getCenter's cached RenderBox geometry doesn't always
/// reflect exactly (a known interaction between flutter_map's custom layer
/// layout and flutter_test's hit-test warning, not a bug in this screen) —
/// re-resolving the element's actual paint bounds immediately before tapping
/// (rather than trusting a finder's precomputed center) taps the real
/// on-screen location reliably.
Future<void> _tapMarker(WidgetTester tester, Key key) async {
  final finder = find.byKey(key);
  final box = tester.renderObject<RenderBox>(finder);
  final center = box.localToGlobal(box.size.center(Offset.zero));
  await tester.tapAt(center);
  await tester.pumpAndSettle();
}

Future<void> _longPressMarker(WidgetTester tester, Key key) async {
  final finder = find.byKey(key);
  final box = tester.renderObject<RenderBox>(finder);
  final center = box.localToGlobal(box.size.center(Offset.zero));
  final gesture = await tester.startGesture(center);
  await tester.pump(kLongPressTimeout + kPressTimeout);
  await gesture.up();
  // Not pumpAndSettle: the map's own pan/fling gesture recognizer can pick
  // up residual velocity from this synthetic gesture sequence and animate
  // indefinitely-ish, which pumpAndSettle would wait out. A couple of fixed
  // pumps are enough to let the navigation (context.go) take effect.
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 300));
}

void main() {
  testWidgets(
    'renders a marker for each apiary with a location, skipping unlocated ones',
    (tester) async {
      await _goToMap(tester);

      expect(find.byKey(const Key('apiary-map')), findsOneWidget);
      expect(
        find.byKey(Key('apiary-marker-${_serraNorte.id}')),
        findsOneWidget,
      );
      expect(
        find.byKey(Key('apiary-marker-${_valeDasEguas.id}')),
        findsOneWidget,
      );
      // The unlocated apiary must not produce a marker or throw.
      expect(find.byKey(Key('apiary-marker-${_semLocal.id}')), findsNothing);
    },
  );

  for (final (size, scale) in [
    (const Size(412, 839), 1.0),
    (const Size(412, 839), 2.0),
    (const Size(360, 800), 2.0),
    (const Size(360, 640), 2.0),
    (const Size(800, 360), 1.0),
  ]) {
    for (final located in [true, false]) {
      testWidgets('the map opens on the apiaries at $size, text x$scale, '
          'location ${located ? 'on' : 'off'}', (tester) async {
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1;
        tester.platformDispatcher.textScaleFactorTestValue = scale;
        addTearDown(tester.view.reset);
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        await _goToMap(
          tester,
          locationService: _FakeDeviceLocationService(
            located
                ? const DeviceLocationAvailable(lon: -8.5, lat: 41.3)
                : const DeviceLocationServicesDisabled(),
          ),
        );

        final camera = tester
            .widget<FlutterMap>(find.byType(FlutterMap))
            .mapController!
            .camera;
        expect(camera.zoom, greaterThan(5));
        final buttons = tester.getRect(
          find.byKey(const Key('apiary-map-layer-toggle')),
        );
        for (final apiary in [_serraNorte, _valeDasEguas]) {
          expect(
            camera.visibleBounds.contains(
              LatLng(apiary.locationLat!, apiary.locationLon!),
            ),
            isTrue,
          );
          final box = tester.renderObject<RenderBox>(
            find.byKey(Key('apiary-marker-name-${apiary.id}')),
          );
          expect(
            box.localToGlobal(box.size.topRight(Offset.zero)).dx,
            lessThanOrEqualTo(buttons.left + 1),
          );
        }
      });
    }
  }

  testWidgets('apiaries that sync after the map was built are framed, until '
      'the person moves the map', (tester) async {
    final synced = StreamController<List<Apiary>>();
    addTearDown(synced.close);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          apiariesStreamProvider.overrideWith((ref) => synced.stream),
          deviceLocationServiceProvider.overrideWithValue(
            const _FakeDeviceLocationService(
              DeviceLocationAvailable(lon: -7.9, lat: 38.5),
            ),
          ),
        ],
        child: const MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(body: ApiaryMapScreen()),
        ),
      ),
    );
    synced.add([]);
    await tester.pumpAndSettle();
    final camera = tester
        .widget<FlutterMap>(find.byType(FlutterMap))
        .mapController!;
    LatLng at(Apiary a) => LatLng(a.locationLat!, a.locationLon!);
    expect(camera.camera.visibleBounds.contains(at(_serraNorte)), isFalse);

    synced.add([_serraNorte]);
    await tester.pumpAndSettle();
    expect(camera.camera.visibleBounds.contains(at(_serraNorte)), isTrue);

    await tester.drag(find.byType(FlutterMap), const Offset(80, 80));
    await tester.pumpAndSettle();
    final center = camera.camera.center;
    synced.add([_serraNorte, _valeDasEguas]);
    await tester.pumpAndSettle();
    expect(camera.camera.center, center);
  });

  testWidgets(
    'each located apiary marker surfaces its name as a visible label (#344, FR-AP-3)',
    (tester) async {
      await _goToMap(tester);

      // Each located apiary's name renders as a visible on-map label, keyed
      // per apiary so the two markers are distinguishable at a glance (the
      // bug: the name was only in the Semantics label, never drawn).
      expect(
        find.byKey(Key('apiary-marker-name-${_serraNorte.id}')),
        findsOneWidget,
      );
      expect(
        find.byKey(Key('apiary-marker-name-${_valeDasEguas.id}')),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: find.byKey(Key('apiary-marker-name-${_serraNorte.id}')),
          matching: find.text(_serraNorte.name),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: find.byKey(Key('apiary-marker-name-${_valeDasEguas.id}')),
          matching: find.text(_valeDasEguas.name),
        ),
        findsOneWidget,
      );
      // The unlocated apiary has no marker, hence no name label.
      expect(
        find.byKey(Key('apiary-marker-name-${_semLocal.id}')),
        findsNothing,
      );
    },
  );

  testWidgets(
    'the apiary marker keeps exposing name + hive count to screen readers (#344)',
    (tester) async {
      await _goToMap(tester);

      final handle = tester.ensureSemantics();
      expect(
        find.bySemanticsLabel('${_serraNorte.name}, ${_serraNorte.hiveCount}'),
        findsOneWidget,
      );
      handle.dispose();
    },
  );

  testWidgets(
    'the empty case (no located apiaries) shows the empty state, not an error',
    (tester) async {
      await tester.pumpWidget(_buildApp([_semLocal]));
      await tester.pumpAndSettle();
      // Lands on the Tasks tab now (#427, D-29) — switch to Apiaries first.
      await tester.tap(find.byKey(const Key('shell-tab-apiaries')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('apiaries-view-map-button')));
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('apiary-map')), findsOneWidget);
      expect(find.byKey(const Key('apiary-map-empty')), findsOneWidget);
      // A notice over the map, not a cover for it.
      expect(
        tester.getSize(find.byKey(const Key('apiary-map-empty'))).height,
        lessThan(
          tester.getSize(find.byKey(const Key('apiary-map'))).height / 2,
        ),
      );
    },
  );

  testWidgets(
    'location permission denied/unavailable in the test harness shows the banner, not an error, and no user marker',
    (tester) async {
      await _goToMap(tester);

      // flutter_test has no real location plugin wired up, so the screen's
      // graceful-degradation path (#34 AC) is exactly what's exercised here:
      // no user marker, and the permission-denied banner is shown instead of
      // a crash.
      expect(find.byKey(const Key('apiary-map-user-marker')), findsNothing);
      expect(
        find.byKey(const Key('apiary-map-location-denied')),
        findsOneWidget,
      );
    },
  );

  testWidgets(
    'tapping the map toggle segment shows the map without leaving the Apiaries tab (#35)',
    (tester) async {
      await _goToMap(tester);

      // The map is a sibling view within the Apiaries tab (#35), not a
      // pushed route — the shell header keeps showing the tab title (also
      // duplicated in the bottom nav label, hence findsWidgets — same
      // pattern as app_shell_test.dart), and the map segment of the toggle
      // is now the selected one.
      expect(find.text('Apiaries'), findsWidgets);
      expect(find.byKey(const Key('apiary-map')), findsOneWidget);
    },
  );

  testWidgets(
    'the initial camera fit keeps every marker clear of the bottom overlay '
    'column — attribution included, not just the measure card',
    (tester) async {
      await _goToMap(tester);
      await _enableRuler(tester);

      // The bottom-anchored column is attribution + measure card, and the
      // fit padding must clear BOTH: a marker rendered underneath the
      // attribution still looks fine but swallows every tap meant for the
      // pin, which is how the whole tap-to-measure flow silently dies. This
      // asserts the geometry directly rather than only through a tap, so the
      // regression is named when it comes back.
      // The attribution is the column's FIRST child, so its own top edge is
      // the top of the whole bottom overlay.
      final attribution = tester.renderObject<RenderBox>(
        find.byKey(const Key('apiary-map-attribution')),
      );
      final overlayTop = attribution.localToGlobal(Offset.zero).dy;

      for (final apiary in [_serraNorte, _valeDasEguas]) {
        final marker = tester.renderObject<RenderBox>(
          find.byKey(Key('apiary-marker-${apiary.id}')),
        );
        final markerCentre = marker
            .localToGlobal(marker.size.center(Offset.zero))
            .dy;
        expect(
          markerCentre,
          lessThan(overlayTop),
          reason:
              '${apiary.name}\'s pin centre must sit above the bottom '
              'overlay column, or its tap target is unreachable',
        );
      }
    },
  );

  testWidgets(
    'tap-to-select-two-then-measure: selecting two apiaries shows the haversine distance',
    (tester) async {
      await _goToMap(tester);
      await _enableRuler(tester);

      // Before any selection: the hint invites tapping two apiaries.
      expect(
        find.text('Tap two apiaries to measure the distance between them.'),
        findsOneWidget,
      );

      await _tapMarker(tester, Key('apiary-marker-${_serraNorte.id}'));
      expect(
        find.text('Selected: Serra Norte. Tap another apiary to measure.'),
        findsOneWidget,
      );

      await _tapMarker(tester, Key('apiary-marker-${_valeDasEguas.id}'));

      // Same known coordinate pair as the server-side ST_Distance test
      // (services/apiaries/main_test.go) and the haversine unit test
      // (~47.6km) — the displayed result must show that value in km.
      expect(
        find.textContaining('Serra Norte to Vale das Éguas: 47.'),
        findsOneWidget,
      );
      expect(
        find.text('km', findRichText: true),
        findsNothing,
      ); // sanity: no stray literal
    },
  );

  testWidgets('the clear-selection action resets the measurement', (
    tester,
  ) async {
    await _goToMap(tester);
    await _enableRuler(tester);

    await _tapMarker(tester, Key('apiary-marker-${_serraNorte.id}'));
    await _tapMarker(tester, Key('apiary-marker-${_valeDasEguas.id}'));

    expect(find.byKey(const Key('apiary-map-measure-clear')), findsOneWidget);
    await tester.tap(find.byKey(const Key('apiary-map-measure-clear')));
    await tester.pumpAndSettle();

    expect(
      find.text('Tap two apiaries to measure the distance between them.'),
      findsOneWidget,
    );
  });

  testWidgets('tapping the same selected apiary again clears the selection', (
    tester,
  ) async {
    await _goToMap(tester);
    await _enableRuler(tester);

    await _tapMarker(tester, Key('apiary-marker-${_serraNorte.id}'));
    expect(
      find.text('Selected: Serra Norte. Tap another apiary to measure.'),
      findsOneWidget,
    );

    await _tapMarker(tester, Key('apiary-marker-${_serraNorte.id}'));
    expect(
      find.text('Tap two apiaries to measure the distance between them.'),
      findsOneWidget,
    );
  });

  testWidgets('long-pressing an apiary marker navigates to its detail route', (
    tester,
  ) async {
    await _goToMap(tester);

    await _longPressMarker(tester, Key('apiary-marker-${_serraNorte.id}'));

    // Asserted via the router's own current location (not e.g. the edit
    // form's field key) — robust regardless of whether the pushed
    // ApiaryFormScreen's async _loadExisting has finished rendering its
    // fields yet, and independent of the residual map-gesture-animation
    // that keeps pumpAndSettle from ever fully quiescing on this screen (see
    // _longPressMarker). Anchored on AppShell (not MaterialApp): GoRouter's
    // InheritedWidget is provided by the Router built INSIDE
    // MaterialApp.router, i.e. below it in the tree — GoRouter.of looks
    // upward from its context, so resolving it from the MaterialApp element
    // itself never finds it. AppShell wraps the StatefulShellRoute's
    // navigationShell and stays mounted across this in-tab navigation, so
    // it's a reliable descendant to anchor on instead.
    final router = GoRouter.of(tester.element(find.byType(AppShell)));
    expect(
      router.routeInformationProvider.value.uri.toString(),
      '/apiaries/a1',
    );
  });

  group('satellite default + layer toggle (#257, D-16)', () {
    testWidgets('the map opens with the satellite tile layer by default', (
      tester,
    ) async {
      await _goToMap(tester);

      expect(
        find.byKey(const Key('apiary-map-tile-layer-satellite')),
        findsOneWidget,
      );
      expect(
        find.byKey(const Key('apiary-map-tile-layer-streets')),
        findsNothing,
      );
      final tileLayer = tester.widget<TileLayer>(
        find.byKey(const Key('apiary-map-tile-layer-satellite')),
      );
      // Esri World Imagery, {z}/{y}/{x} order (not OSM's {z}/{x}/{y}) — the
      // exact endpoint the #257 AC calls for, asserted by value rather than
      // just "a TileLayer exists" so a regression back to the OSM URL (or a
      // typo'd segment order) fails this test.
      expect(
        tileLayer.urlTemplate,
        'https://server.arcgisonline.com/ArcGIS/rest/services/'
        'World_Imagery/MapServer/tile/{z}/{y}/{x}',
      );
    });

    testWidgets('the toggle switches to the streets (OSM) layer and back', (
      tester,
    ) async {
      await _goToMap(tester);

      await tester.tap(
        find.byKey(const Key('apiary-map-layer-streets-button')),
      );
      await tester.pumpAndSettle();

      expect(
        find.byKey(const Key('apiary-map-tile-layer-streets')),
        findsOneWidget,
      );
      expect(
        find.byKey(const Key('apiary-map-tile-layer-satellite')),
        findsNothing,
      );
      final streetsLayer = tester.widget<TileLayer>(
        find.byKey(const Key('apiary-map-tile-layer-streets')),
      );
      expect(
        streetsLayer.urlTemplate,
        'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
      );

      await tester.tap(
        find.byKey(const Key('apiary-map-layer-satellite-button')),
      );
      await tester.pumpAndSettle();

      expect(
        find.byKey(const Key('apiary-map-tile-layer-satellite')),
        findsOneWidget,
      );
      expect(
        find.byKey(const Key('apiary-map-tile-layer-streets')),
        findsNothing,
      );
    });

    testWidgets(
      'the chosen layer survives switching to the list view and back (#257 AC)',
      (tester) async {
        await _goToMap(tester);

        await tester.tap(
          find.byKey(const Key('apiary-map-layer-streets-button')),
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('apiary-map-tile-layer-streets')),
          findsOneWidget,
        );

        // Switch to the list view (the map stays mounted in the IndexedStack,
        // #35) and back to the map.
        await tester.tap(find.byKey(const Key('apiaries-view-list-button')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('apiaries-view-map-button')));
        await tester.pumpAndSettle();

        expect(
          find.byKey(const Key('apiary-map-tile-layer-streets')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('apiary-map-tile-layer-satellite')),
          findsNothing,
        );
      },
    );

    testWidgets(
      'the layer toggle segments meet the min tap target and have semantics labels',
      (tester) async {
        await _goToMap(tester);

        expectMinTapTarget(
          tester,
          find.byKey(const Key('apiary-map-layer-satellite-button')),
        );
        expectMinTapTarget(
          tester,
          find.byKey(const Key('apiary-map-layer-streets-button')),
        );
        expectHasSemanticsLabel(
          tester,
          const Key('apiary-map-layer-satellite-button'),
        );
        expectHasSemanticsLabel(
          tester,
          const Key('apiary-map-layer-streets-button'),
        );
        expectHasSemanticsLabel(tester, const Key('apiary-map-layer-toggle'));
      },
    );

    testWidgets(
      'attribution shows the active source and switches with the layer',
      (tester) async {
        await _goToMap(tester);

        expect(
          find.byKey(const Key('apiary-map-attribution-text')),
          findsOneWidget,
        );
        expect(find.textContaining('Esri'), findsOneWidget);
        expect(find.textContaining('OpenStreetMap'), findsNothing);

        await tester.tap(
          find.byKey(const Key('apiary-map-layer-streets-button')),
        );
        await tester.pumpAndSettle();

        expect(find.textContaining('OpenStreetMap'), findsOneWidget);
        expect(find.textContaining('Esri'), findsNothing);
      },
    );

    testWidgets(
      'at phone width the attribution wraps on-screen and sits clear of the measure card',
      (tester) async {
        // The constrained case for the map's overlay layout: at 375 logical
        // px the measure card's hint text wraps (making the card taller than
        // its desktop height) and the long Esri credit line is wider than
        // the screen. Both were real overlaps/overflows during development —
        // the attribution shares the measure overlay's bottom-anchored
        // Positioned (bounded width, stacked above) precisely so neither can
        // happen; this pins that.
        tester.view.physicalSize = const Size(375, 812);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        await _goToMap(tester);
        // The measure card (and its layout-affecting hint text) only
        // renders while the ruler is ON (#388) — this test's whole premise
        // (attribution sits clear of the measure card) only applies then.
        await _enableRuler(tester);

        final attribution = tester.getRect(
          find.byKey(const Key('apiary-map-attribution-text')),
        );
        final measure = tester.getRect(
          find.byKey(const Key('apiary-map-measure-overlay')),
        );

        // Wraps within the screen instead of overflowing off the right edge.
        expect(attribution.right, lessThanOrEqualTo(375));
        // Fully above the measure card, never underneath it.
        expect(attribution.bottom, lessThanOrEqualTo(measure.top));
      },
    );

    testWidgets('the default layer provider value is MapLayer.satellite', (
      tester,
    ) async {
      // Belt-and-suspenders unit-level check on the provider default
      // itself (independent of the widget tree), matching how
      // apiariesViewProvider's default is implicitly relied upon —
      // this pins MapLayer.satellite as literally the provider's
      // initial state, not just "whatever the first-rendered TileLayer
      // happens to be".
      final container = ProviderContainer();
      addTearDown(container.dispose);
      expect(container.read(mapLayerProvider), MapLayer.satellite);
    });
  });

  group('device location sharing (CRITICAL finding)', () {
    testWidgets(
      'only ONE location request fires when the list and map screens are '
      'both alive in the IndexedStack',
      (tester) async {
        var callCount = 0;
        await tester.pumpWidget(
          _buildApp(
            [_serraNorte, _valeDasEguas, _semLocal],
            locationService: _FakeDeviceLocationService(
              const DeviceLocationAvailable(lon: -8.6109, lat: 41.1496),
              onCalled: () => callCount++,
            ),
          ),
        );
        await tester.pumpAndSettle();
        // The app lands on the Tasks tab now (#427, D-29); the list/map
        // IndexedStack under test only mounts once the Apiaries tab opens, so
        // switch to it before asserting the single shared location request.
        await tester.tap(find.byKey(const Key('shell-tab-apiaries')));
        await tester.pumpAndSettle();

        // Before the fix, the list screen's own proximity-ordering banner
        // fetch (via deviceLocationProvider) and the map screen's
        // independent raw-Geolocator _loadUserLocation each fired their own
        // request as soon as the Apiaries tab opened — both views are
        // mounted at once inside the list/map IndexedStack (#35), so that
        // was already 2 requests before the user ever touched the toggle.
        expect(callCount, 1);

        // Switching to the map view must not fire a second request either
        // — the map screen shares the same cached deviceLocationProvider
        // the list screen already resolved, rather than re-fetching its own.
        await tester.tap(find.byKey(const Key('apiaries-view-map-button')));
        await tester.pumpAndSettle();

        expect(callCount, 1);
      },
    );

    testWidgets(
      'the map screen renders the user-location marker when the shared '
      'provider resolves to an available location',
      (tester) async {
        await _goToMap(
          tester,
          locationService: const _FakeDeviceLocationService(
            DeviceLocationAvailable(lon: -8.6109, lat: 41.1496),
          ),
        );

        expect(find.byKey(const Key('apiary-map-user-marker')), findsOneWidget);
        expect(
          find.byKey(const Key('apiary-map-location-denied')),
          findsNothing,
        );
      },
    );
  });

  group('error state (HIGH #4: no test previously drove the error branch)', () {
    testWidgets(
      'shows an error state (not a crash) when the apiaries stream errors',
      (tester) async {
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              isAuthenticatedProvider.overrideWithValue(true),
              apiariesStreamProvider.overrideWith(
                (ref) => Stream<List<Apiary>>.error('boom'),
              ),
              // Tasks is the app's landing screen now (#427, D-29) — stub its
              // stream so the boot pumpAndSettle renders the Todos tab instead
              // of hanging on the real, never-resolving todos repository chain.
              todosStreamProvider.overrideWith(
                (ref) => Stream.value(const <Todo>[]),
              ),
              deviceLocationServiceProvider.overrideWithValue(
                const _FakeDeviceLocationService(
                  DeviceLocationServicesDisabled(),
                ),
              ),
              profileProvider.overrideWith(_CompleteProfileController.new),
              organizationProvider.overrideWith(
                _ExistingOrganizationController.new,
              ),
            ],
            child: const BeekeepingitApp(),
          ),
        );
        await tester.pumpAndSettle();
        // Lands on the Tasks tab now (#427, D-29) — switch to Apiaries first.
        await tester.tap(find.byKey(const Key('shell-tab-apiaries')));
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const Key('apiaries-view-map-button')));
        await tester.pumpAndSettle();

        expect(find.textContaining('Could not load apiaries'), findsWidgets);
        expect(find.byKey(const Key('apiary-map')), findsNothing);
        expect(tester.takeException(), isNull);
      },
    );
  });

  group('locale-aware measurement (MEDIUM finding)', () {
    testWidgets(
      'the measure result uses a comma decimal separator in Portuguese, not '
      'a hardcoded period',
      (tester) async {
        // Driving the locale through the stored profile (rather than
        // wrapping ApiaryMapScreen in its own standalone MaterialApp) reuses
        // the full app/_goToMap harness every other test in this file relies
        // on — the map's camera-fit position for these two markers is only
        // verified tap-reachable at THIS harness's viewport (a standalone
        // MaterialApp(home: Scaffold(body: ApiaryMapScreen())) fits the
        // markers differently at the default 800x600 test viewport, close
        // enough to the bottom measure/attribution overlay that the first
        // tap lands on the overlay instead of the marker underneath). Since
        // #340 the profile locale — not the device locale — drives the app's
        // UI language, so setting it here also exercises that wiring.
        await _goToMap(tester, profileLocale: 'pt');
        await _enableRuler(tester);

        await _tapMarker(tester, Key('apiary-marker-${_serraNorte.id}'));
        await _tapMarker(tester, Key('apiary-marker-${_valeDasEguas.id}'));

        // Compute the expected PT-formatted value directly (rather than
        // hardcoding an assumed distance) so this test doesn't depend on
        // guessing the exact haversine result to 2 decimal places.
        final km = haversineDistanceKm(
          lat1: _serraNorte.locationLat!,
          lon1: _serraNorte.locationLon!,
          lat2: _valeDasEguas.locationLat!,
          lon2: _valeDasEguas.locationLon!,
        );
        final ptFormatted = intl.NumberFormat.decimalPatternDigits(
          locale: 'pt',
          decimalDigits: 2,
        ).format(km);
        expect(
          ptFormatted,
          contains(','),
          reason: 'sanity: PT formatting must actually use a comma here',
        );

        // Was previously always km.toStringAsFixed(2), which renders a
        // literal period regardless of locale.
        expect(find.textContaining(ptFormatted), findsOneWidget);
        expect(
          find.textContaining(km.toStringAsFixed(2)),
          findsNothing,
          reason: 'the locale-unaware, period-separated form must be gone',
        );
      },
    );
  });

  group('marker rotation + badge (#383)', () {
    testWidgets('apiary pins no longer render the hive-count badge', (
      tester,
    ) async {
      await _goToMap(tester);

      final markerFinder = find.byKey(Key('apiary-marker-${_serraNorte.id}'));
      expect(
        find.descendant(
          of: markerFinder,
          matching: find.text('${_serraNorte.hiveCount}'),
        ),
        findsNothing,
      );
    });

    testWidgets('markers counter-rotate to stay upright as the map rotates', (
      tester,
    ) async {
      await _goToMap(tester);

      final layer = tester.widget<MarkerLayer>(find.byType(MarkerLayer));
      expect(layer.rotate, isTrue);
    });
  });

  group('theme-token pin styling (MEDIUM finding)', () {
    testWidgets(
      'the user-location pin label derives its style from theme.textTheme, '
      'not a hardcoded TextStyle',
      (tester) async {
        await _goToMap(
          tester,
          locationService: const _FakeDeviceLocationService(
            DeviceLocationAvailable(lon: -8.6109, lat: 41.1496),
          ),
        );

        final userMarker = find.byKey(const Key('apiary-map-user-marker'));
        final theme = Theme.of(tester.element(userMarker));
        final labelText = tester.widget<Text>(
          find.descendant(of: userMarker, matching: find.text('Your location')),
        );

        expect(
          labelText.style,
          theme.textTheme.labelSmall?.copyWith(
            color: BrandTokens.paper,
            fontWeight: FontWeight.bold,
          ),
        );
      },
    );

    // #1081: blue, so that it is not taken for an apiary's honey pin.
    testWidgets('"you are here" is blue, on grounds that show it', (
      tester,
    ) async {
      await _goToMap(
        tester,
        locationService: const _FakeDeviceLocationService(
          DeviceLocationAvailable(lon: -8.6109, lat: 41.1496),
        ),
      );

      final userMarker = find.byKey(const Key('apiary-map-user-marker'));
      Color? ground(Finder of) =>
          (tester
                      .widget<Container>(
                        find
                            .ancestor(of: of, matching: find.byType(Container))
                            .first,
                      )
                      .decoration!
                  as BoxDecoration)
              .color;
      final icon = find.descendant(of: userMarker, matching: find.byType(Icon));

      expect(ground(find.text('Your location')), BrandTokens.info);
      expect(tester.widget<Icon>(icon).color, BrandTokens.info);
      expect(ground(icon), BrandTokens.paper);
    });

    testWidgets('markers hold their text at 200% and keep their place', (
      tester,
    ) async {
      tester.platformDispatcher.textScaleFactorTestValue = 1;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      await _goToMap(
        tester,
        locationService: const _FakeDeviceLocationService(
          DeviceLocationAvailable(lon: -8.6109, lat: 41.1496),
        ),
      );
      double iconAt(Key marker) => tester
          .getCenter(
            find.descendant(
              of: find.byKey(marker),
              matching: find.byType(Icon),
            ),
          )
          .dy;
      // One marker against the other: larger text moves the map itself.
      double apart() =>
          iconAt(const Key('apiary-map-user-marker')) -
          iconAt(Key('apiary-marker-${_serraNorte.id}'));
      final before = apart();

      tester.platformDispatcher.textScaleFactorTestValue = 2;
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(apart(), moreOrLessEquals(before, epsilon: 1));
    });
  });

  group('ruler toggle + apiary info sheet (#388)', () {
    testWidgets(
      'the ruler is off by default: no measure card renders on the map',
      (tester) async {
        await _goToMap(tester);

        expect(find.byKey(const Key('apiary-map-measure-text')), findsNothing);
        expect(
          find.byKey(const Key('apiary-map-measure-overlay')),
          findsNothing,
        );
      },
    );

    testWidgets(
      'the ruler toggle meets the min tap target and has a semantics label',
      (tester) async {
        await _goToMap(tester);

        expectMinTapTarget(
          tester,
          find.byKey(const Key('apiary-map-ruler-toggle')),
        );
        expectHasSemanticsLabel(tester, const Key('apiary-map-ruler-toggle'));
      },
    );

    testWidgets(
      'tapping a pin with the ruler off opens the info sheet with the '
      'apiary name and open-todo count',
      (tester) async {
        await _goToMap(
          tester,
          todos: const [
            Todo(
              id: 't1',
              title: 'Check hives',
              priority: 'medium',
              status: 'open',
              apiaryId: 'a1',
            ),
            Todo(
              id: 't2',
              title: 'Add super',
              priority: 'low',
              status: 'open',
              apiaryId: 'a1',
            ),
            Todo(
              id: 't3',
              title: 'Already done',
              priority: 'low',
              status: 'done',
              apiaryId: 'a1',
            ),
            Todo(
              id: 't4',
              title: 'Different apiary',
              priority: 'low',
              status: 'open',
              apiaryId: 'a2',
            ),
          ],
        );

        await _tapMarker(tester, Key('apiary-marker-${_serraNorte.id}'));

        final sheet = find.byKey(const Key('apiary-map-info-sheet'));
        expect(sheet, findsOneWidget);
        expect(
          find.descendant(of: sheet, matching: find.text(_serraNorte.name)),
          findsOneWidget,
        );
        // 2 open ('t1', 't2') + 1 done ('t3', excluded) for a1; the a2 todo
        // ('t4') must not be counted against a1.
        expect(find.text('2 open todos'), findsOneWidget);
      },
    );

    testWidgets(
      "tapping the info sheet's view button navigates to the apiary's "
      'detail route',
      (tester) async {
        await _goToMap(tester);

        await _tapMarker(tester, Key('apiary-marker-${_serraNorte.id}'));
        expect(find.byKey(const Key('apiary-map-info-sheet')), findsOneWidget);

        await tester.tap(find.byKey(const Key('apiary-map-info-view-button')));
        // Not pumpAndSettle: dismissing the modal sheet and navigating away
        // in the same tap stacks the sheet's own dismiss transition with the
        // route change, which never fully quiesces within pumpAndSettle's
        // budget — the same class of issue _longPressMarker's own doc
        // comment describes for the map's residual gesture animation. A
        // couple of fixed pumps are enough for both to take effect.
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));

        final router = GoRouter.of(tester.element(find.byType(AppShell)));
        expect(
          router.routeInformationProvider.value.uri.toString(),
          '/apiaries/a1',
        );
      },
    );

    testWidgets(
      'ruler on + location available: "Use my location" measures from the '
      'current position',
      (tester) async {
        await _goToMap(
          tester,
          locationService: const _FakeDeviceLocationService(
            DeviceLocationAvailable(lon: -8.6109, lat: 41.1496),
          ),
        );
        await _enableRuler(tester);

        expect(
          find.byKey(const Key('apiary-map-measure-from-me')),
          findsOneWidget,
        );

        await tester.tap(find.byKey(const Key('apiary-map-measure-from-me')));
        await tester.pumpAndSettle();

        // The chip disappears once a user-location endpoint is selected —
        // it's already occupying one of the two slots.
        expect(
          find.byKey(const Key('apiary-map-measure-from-me')),
          findsNothing,
        );
        expect(
          find.text('Selected: Your location. Tap another apiary to measure.'),
          findsOneWidget,
        );

        await _tapMarker(tester, Key('apiary-marker-${_valeDasEguas.id}'));

        final km = haversineDistanceKm(
          lat1: 41.1496,
          lon1: -8.6109,
          lat2: _valeDasEguas.locationLat!,
          lon2: _valeDasEguas.locationLon!,
        );
        final enFormatted = intl.NumberFormat.decimalPatternDigits(
          locale: 'en',
          decimalDigits: 2,
        ).format(km);
        expect(
          find.textContaining(
            'Your location to ${_valeDasEguas.name}: $enFormatted',
          ),
          findsOneWidget,
        );
      },
    );

    testWidgets('ruler on + location unavailable: no "use my location" chip, '
        'apiary-to-apiary measuring still works', (tester) async {
      // Default fake location service reports services disabled.
      await _goToMap(tester);
      await _enableRuler(tester);

      expect(find.byKey(const Key('apiary-map-measure-from-me')), findsNothing);

      await _tapMarker(tester, Key('apiary-marker-${_serraNorte.id}'));
      await _tapMarker(tester, Key('apiary-marker-${_valeDasEguas.id}'));

      expect(
        find.textContaining('Serra Norte to Vale das Éguas: 47.'),
        findsOneWidget,
      );
    });

    testWidgets('toggling the ruler off clears an in-progress selection', (
      tester,
    ) async {
      await _goToMap(tester);
      await _enableRuler(tester);

      await _tapMarker(tester, Key('apiary-marker-${_serraNorte.id}'));
      expect(
        find.text('Selected: Serra Norte. Tap another apiary to measure.'),
        findsOneWidget,
      );

      // Off then back on: the selection must not survive the round trip.
      await tester.tap(find.byKey(const Key('apiary-map-ruler-toggle')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('apiary-map-ruler-toggle')));
      await tester.pumpAndSettle();

      expect(
        find.text('Tap two apiaries to measure the distance between them.'),
        findsOneWidget,
      );
    });
  });

  group('"my location" recenter control (#420)', () {
    testWidgets(
      'the recenter control is present, meets the min tap target, and has a '
      'semantics label',
      (tester) async {
        await _goToMap(tester);

        expect(
          find.byKey(const Key('apiary-map-recenter-button')),
          findsOneWidget,
        );
        expectMinTapTarget(
          tester,
          find.byKey(const Key('apiary-map-recenter-button')),
        );
        expectHasSemanticsLabel(
          tester,
          const Key('apiary-map-recenter-button'),
        );
      },
    );

    testWidgets(
      'tapping it moves and zooms the camera to a fresh fix at street level',
      (tester) async {
        await _goToMap(
          tester,
          locationService: const _FakeDeviceLocationService(
            DeviceLocationAvailable(lon: -8.6109, lat: 41.1496),
          ),
        );

        // The map's own controller — the exact one the recenter handler calls
        // move() on. Assert against its camera rather than a widget key so the
        // move (resolved location + street zoom) is verified, not just that a
        // button exists.
        final controller = tester
            .widget<FlutterMap>(find.byType(FlutterMap))
            .mapController!;
        // Precondition: the initial CameraFit frames the markers at a regional
        // zoom, well short of street level.
        expect(controller.camera.zoom, lessThan(16.0));

        await tester.tap(find.byKey(const Key('apiary-map-recenter-button')));
        await tester.pumpAndSettle();

        expect(controller.camera.zoom, 16.0);
        expect(controller.camera.center.latitude, closeTo(41.1496, 0.0001));
        expect(controller.camera.center.longitude, closeTo(-8.6109, 0.0001));
      },
    );

    testWidgets(
      'recenter with location unavailable surfaces a message, not a crash',
      (tester) async {
        // Default fake reports services disabled — the same graceful branch
        // the passive user-marker path already degrades to (#34 AC).
        await _goToMap(tester);

        await tester.tap(find.byKey(const Key('apiary-map-recenter-button')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));

        expect(find.byType(SnackBar), findsOneWidget);
        expect(tester.takeException(), isNull);
        // The camera was not moved to street level for an unavailable fix.
        final controller = tester
            .widget<FlutterMap>(find.byType(FlutterMap))
            .mapController!;
        expect(controller.camera.zoom, lessThan(16.0));
      },
    );
  });
}
