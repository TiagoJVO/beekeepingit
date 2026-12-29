import 'package:beekeepingit_client/core/geo/device_location.dart';
import 'package:beekeepingit_client/core/l10n/supported_locales.dart';
import 'package:beekeepingit_client/features/apiaries/apiaries_list_screen.dart';
import 'package:beekeepingit_client/features/apiaries/apiaries_repository.dart';
import 'package:beekeepingit_client/l10n/gen/app_localizations.dart';
import 'package:beekeepingit_client/theming/brand_dimens.dart';
import 'package:beekeepingit_client/theming/brand_widgets.dart';
import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

/// A fake that never touches the real `geolocator` platform channel — see
/// device_location.dart's own doc comment on why [DeviceLocationService] is
/// behind an overridable provider. [result] is returned from every
/// [current] call, letting a test fix the location outcome (available,
/// denied, disabled, ...) deterministically.
class _FakeDeviceLocationService implements DeviceLocationService {
  const _FakeDeviceLocationService(this.result);
  final DeviceLocation result;

  @override
  Future<DeviceLocation> current() async => result;
}

/// Like [_FakeDeviceLocationService] but counts every [current] call and lets
/// the test mutate [result] between calls — so the periodic (#422) and
/// pull-to-refresh re-fetches can be asserted (the timer actually fired a new
/// fetch) and the re-sort verified (moving the device flips the order).
class _CountingDeviceLocationService implements DeviceLocationService {
  _CountingDeviceLocationService(this.result);
  DeviceLocation result;
  int callCount = 0;

  @override
  Future<DeviceLocation> current() async {
    callCount++;
    return result;
  }
}

/// The apiary titles in their current rendered order — several tests assert
/// on the nearest-first ordering, so factor the extraction out.
List<String> _cardTitles(WidgetTester tester) => tester
    .widgetList<BrandRowCard>(find.byType(BrandRowCard))
    .map((c) => c.title)
    .toList(growable: false);

/// Drive the app to the background through the valid intermediate lifecycle
/// states — Flutter's [AppLifecycleListener] asserts on illegal jumps (e.g.
/// resumed straight to paused), so send the real sequence a real backgrounding
/// would.
Future<void> _backgroundApp(WidgetTester tester) async {
  for (final state in const [
    AppLifecycleState.inactive,
    AppLifecycleState.hidden,
    AppLifecycleState.paused,
  ]) {
    tester.binding.handleAppLifecycleStateChanged(state);
  }
  await tester.pump();
}

/// Drive the app back to the foreground through the valid intermediate
/// lifecycle states (the reverse of [_backgroundApp]).
Future<void> _foregroundApp(WidgetTester tester) async {
  for (final state in const [
    AppLifecycleState.hidden,
    AppLifecycleState.inactive,
    AppLifecycleState.resumed,
  ]) {
    tester.binding.handleAppLifecycleStateChanged(state);
  }
  await tester.pump();
}

/// Wraps [ApiariesListScreen] with just enough scaffolding (router for the
/// row-tap navigation, l10n, a ProviderScope with the apiaries stream and
/// device-location fixed) to test it in isolation — this screen has no own
/// AppBar/Scaffold (it's embedded in the app shell), so tests give it a
/// minimal Scaffold host, matching how the shell renders it.
Widget _buildScreen({
  required List<Apiary> apiaries,
  DeviceLocation location = const DeviceLocationUnavailable(),
  DeviceLocationService? service,
  ValueListenable<bool>? tabVisible,
  Locale? locale,
}) {
  final router = GoRouter(
    initialLocation: '/apiaries',
    routes: [
      GoRoute(
        path: '/apiaries',
        // When [tabVisible] is supplied, wrap the screen in a toggleable
        // [TickerMode] — exactly how StatefulShellRoute.indexedStack disables
        // the ticker on offstage branches (go_router route.dart), the signal
        // the screen gates its periodic refresh on (#422). Flipping the
        // listenable simulates switching to/from the Apiaries tab.
        builder: (context, state) {
          const screen = Scaffold(body: ApiariesListScreen());
          if (tabVisible == null) return screen;
          return ValueListenableBuilder<bool>(
            valueListenable: tabVisible,
            builder: (context, visible, child) =>
                TickerMode(enabled: visible, child: child!),
            child: screen,
          );
        },
      ),
      GoRoute(
        path: '/apiaries/:id',
        builder: (context, state) =>
            Scaffold(body: Text('detail-${state.pathParameters['id']}')),
      ),
    ],
  );
  return ProviderScope(
    overrides: [
      apiariesStreamProvider.overrideWith((ref) => Stream.value(apiaries)),
      deviceLocationServiceProvider.overrideWithValue(
        service ?? _FakeDeviceLocationService(location),
      ),
    ],
    child: MaterialApp.router(
      // Null by default, so the pre-existing cases keep resolving through the
      // test binding's own locale; cases that assert on wording pin it
      // explicitly, since the empty-state copy (#636) has to be right in both
      // languages.
      locale: locale,
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: kSupportedLocales,
      routerConfig: router,
    ),
  );
}

Apiary _apiary(
  String id,
  String name, {
  int hiveCount = 0,
  double? lon,
  double? lat,
  String? placeLabel,
}) => Apiary(
  id: id,
  name: name,
  hiveCount: hiveCount,
  locationLon: lon,
  locationLat: lat,
  placeLabel: placeLabel,
);

void main() {
  group('search (FR-AP-6, D-17)', () {
    testWidgets('an empty query shows every apiary', (tester) async {
      await tester.pumpWidget(
        _buildScreen(
          apiaries: [_apiary('a1', 'Serra Norte'), _apiary('a2', 'Vale Sul')],
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Serra Norte'), findsOneWidget);
      expect(find.text('Vale Sul'), findsOneWidget);
    });

    testWidgets('typing a query filters by name, case-insensitively', (
      tester,
    ) async {
      await tester.pumpWidget(
        _buildScreen(
          apiaries: [_apiary('a1', 'Serra Norte'), _apiary('a2', 'Vale Sul')],
        ),
      );
      await tester.pumpAndSettle();

      await tester.enterText(
        find.byKey(const Key('apiaries-search-field')),
        'serra',
      );
      await tester.pumpAndSettle();

      expect(find.text('Serra Norte'), findsOneWidget);
      expect(find.text('Vale Sul'), findsNothing);
    });

    testWidgets('a substring match (not just prefix) finds the apiary', (
      tester,
    ) async {
      await tester.pumpWidget(
        _buildScreen(apiaries: [_apiary('a1', 'Encosta Norte')]),
      );
      await tester.pumpAndSettle();

      await tester.enterText(
        find.byKey(const Key('apiaries-search-field')),
        'orte',
      );
      await tester.pumpAndSettle();

      expect(find.text('Encosta Norte'), findsOneWidget);
    });

    testWidgets('a query matching nothing shows the no-results empty state', (
      tester,
    ) async {
      await tester.pumpWidget(
        _buildScreen(apiaries: [_apiary('a1', 'Serra Norte')]),
      );
      await tester.pumpAndSettle();

      await tester.enterText(
        find.byKey(const Key('apiaries-search-field')),
        'nonexistent',
      );
      await tester.pumpAndSettle();

      expect(find.text('Serra Norte'), findsNothing);
      expect(find.text('No apiaries match your search.'), findsOneWidget);
    });

    testWidgets('the clear button resets the query and restores the list', (
      tester,
    ) async {
      await tester.pumpWidget(
        _buildScreen(
          apiaries: [_apiary('a1', 'Serra Norte'), _apiary('a2', 'Vale Sul')],
        ),
      );
      await tester.pumpAndSettle();

      await tester.enterText(
        find.byKey(const Key('apiaries-search-field')),
        'serra',
      );
      await tester.pumpAndSettle();
      expect(find.text('Vale Sul'), findsNothing);

      await tester.tap(find.byKey(const Key('apiaries-search-clear-button')));
      await tester.pumpAndSettle();

      expect(find.text('Serra Norte'), findsOneWidget);
      expect(find.text('Vale Sul'), findsOneWidget);
    });

    testWidgets(
      'a query matching only the place label (not the name) still finds the '
      'apiary (#252/#254)',
      (tester) async {
        await tester.pumpWidget(
          _buildScreen(
            apiaries: [
              _apiary('a1', 'Colmeia 3', placeLabel: 'Montargil'),
              _apiary('a2', 'Colmeia 4', placeLabel: 'Alcácer'),
            ],
          ),
        );
        await tester.pumpAndSettle();

        await tester.enterText(
          find.byKey(const Key('apiaries-search-field')),
          'montargil',
        );
        await tester.pumpAndSettle();

        expect(find.text('Colmeia 3'), findsOneWidget);
        expect(find.text('Colmeia 4'), findsNothing);
      },
    );

    testWidgets(
      'the place label match is diacritic-insensitive (PT "São" ≈ "sao", #254 AC)',
      (tester) async {
        await tester.pumpWidget(
          _buildScreen(
            apiaries: [_apiary('a1', 'Colmeia 1', placeLabel: 'São Domingos')],
          ),
        );
        await tester.pumpAndSettle();

        await tester.enterText(
          find.byKey(const Key('apiaries-search-field')),
          'sao domingos',
        );
        await tester.pumpAndSettle();

        expect(find.text('Colmeia 1'), findsOneWidget);
      },
    );
  });

  group('proximity ordering (FR-AP-2, #33)', () {
    testWidgets(
      'apiaries are ordered nearest-first when location is available',
      (tester) async {
        // Reference point near (0,0); "Far" is much further east than "Near".
        await tester.pumpWidget(
          _buildScreen(
            apiaries: [
              _apiary('far', 'Far', lon: 10.0, lat: 0.0),
              _apiary('near', 'Near', lon: 0.01, lat: 0.0),
            ],
            location: const DeviceLocationAvailable(lon: 0.0, lat: 0.0),
          ),
        );
        await tester.pumpAndSettle();

        final cards = tester
            .widgetList<BrandRowCard>(find.byType(BrandRowCard))
            .toList();
        final titles = cards.map((c) => c.title).toList(growable: false);
        expect(titles, ['Near', 'Far']);
      },
    );

    testWidgets(
      'falls back to alphabetical order with a banner when location is denied',
      (tester) async {
        await tester.pumpWidget(
          _buildScreen(
            apiaries: [_apiary('z', 'Zulu'), _apiary('a', 'Alpha')],
            location: const DeviceLocationPermissionDenied(),
          ),
        );
        await tester.pumpAndSettle();

        final cards = tester
            .widgetList<BrandRowCard>(find.byType(BrandRowCard))
            .toList();
        final titles = cards.map((c) => c.title).toList(growable: false);
        expect(titles, ['Alpha', 'Zulu']);

        expect(
          find.byKey(const Key('apiaries-location-fallback-banner')),
          findsOneWidget,
        );
        expect(
          find.text('Location access denied — showing apiaries by name.'),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'falls back to alphabetical order with a banner when location services are disabled',
      (tester) async {
        await tester.pumpWidget(
          _buildScreen(
            apiaries: [_apiary('z', 'Zulu'), _apiary('a', 'Alpha')],
            location: const DeviceLocationServicesDisabled(),
          ),
        );
        await tester.pumpAndSettle();

        expect(
          find.byKey(const Key('apiaries-location-fallback-banner')),
          findsOneWidget,
        );
        expect(
          find.text('Location services are off — showing apiaries by name.'),
          findsOneWidget,
        );
      },
    );

    testWidgets('no fallback banner is shown once location is available', (
      tester,
    ) async {
      await tester.pumpWidget(
        _buildScreen(
          apiaries: [_apiary('a1', 'Serra Norte', lon: 0, lat: 0)],
          location: const DeviceLocationAvailable(lon: 0, lat: 0),
        ),
      );
      await tester.pumpAndSettle();

      expect(
        find.byKey(const Key('apiaries-location-fallback-banner')),
        findsNothing,
      );
    });

    testWidgets(
      'an apiary without a location sorts after every located apiary',
      (tester) async {
        await tester.pumpWidget(
          _buildScreen(
            apiaries: [
              _apiary('none', 'No Location'),
              _apiary('near', 'Near', lon: 0.01, lat: 0.0),
            ],
            location: const DeviceLocationAvailable(lon: 0.0, lat: 0.0),
          ),
        );
        await tester.pumpAndSettle();

        final cards = tester
            .widgetList<BrandRowCard>(find.byType(BrandRowCard))
            .toList();
        final titles = cards.map((c) => c.title).toList(growable: false);
        expect(titles, ['Near', 'No Location']);
      },
    );
  });

  group('distance display (FR-AP-2, #253)', () {
    testWidgets(
      'a located apiary shows its distance from the device location',
      (tester) async {
        // ~1.1km east at the equator (0.01° longitude ≈ 1.11km).
        await tester.pumpWidget(
          _buildScreen(
            apiaries: [_apiary('near', 'Near', lon: 0.01, lat: 0.0)],
            location: const DeviceLocationAvailable(lon: 0.0, lat: 0.0),
          ),
        );
        await tester.pumpAndSettle();

        final card = tester.widget<BrandRowCard>(find.byType(BrandRowCard));
        final subtitle = card.subtitle!;
        expect(subtitle, contains('km away'));
        // Also still shows the hive count (distance is appended, not
        // replacing the existing subtitle content, #253 AC).
        expect(subtitle, contains('hives'));
      },
    );

    testWidgets(
      'the displayed distance uses latitude and longitude the right way round '
      '(#445)',
      (tester) async {
        // The fixture above is on the equator and only asserts the "km away"
        // suffix, so interchanging latitude and longitude would leave it
        // passing. This one is deliberately off-equator and asymmetric
        // (1° of latitude, 2° of longitude): the correct reading is ~200.3km,
        // while feeding the same four numbers in swapped as lat/lon gives
        // ~248.3km — a difference the rendered figure shows plainly.
        await tester.pumpWidget(
          _buildScreen(
            apiaries: [_apiary('far', 'Longe', lon: -6.0, lat: 42.0)],
            location: const DeviceLocationAvailable(lon: -8.0, lat: 41.0),
          ),
        );
        await tester.pumpAndSettle();

        final card = tester.widget<BrandRowCard>(find.byType(BrandRowCard));
        expect(card.subtitle, contains('200.3'));
      },
    );

    testWidgets(
      'an apiary without a location shows no distance (no placeholder noise, #253 AC)',
      (tester) async {
        await tester.pumpWidget(
          _buildScreen(
            apiaries: [_apiary('none', 'No Location')],
            location: const DeviceLocationAvailable(lon: 0.0, lat: 0.0),
          ),
        );
        await tester.pumpAndSettle();

        final card = tester.widget<BrandRowCard>(find.byType(BrandRowCard));
        final subtitle = card.subtitle!;
        expect(subtitle, isNot(contains('km away')));
      },
    );

    testWidgets(
      'no distance is shown when the device location is unavailable (#253 AC)',
      (tester) async {
        await tester.pumpWidget(
          _buildScreen(
            apiaries: [_apiary('a1', 'Serra Norte', lon: 0.01, lat: 0.0)],
            location: const DeviceLocationPermissionDenied(),
          ),
        );
        await tester.pumpAndSettle();

        final card = tester.widget<BrandRowCard>(find.byType(BrandRowCard));
        final subtitle = card.subtitle!;
        expect(subtitle, isNot(contains('km away')));
      },
    );
  });

  group('list/map toggle (FR-AP-4, #35)', () {
    testWidgets('the list view is active by default and the map is hidden', (
      tester,
    ) async {
      await tester.pumpWidget(
        _buildScreen(apiaries: [_apiary('a1', 'Serra Norte')]),
      );
      await tester.pumpAndSettle();

      expect(find.text('Serra Norte'), findsOneWidget);
      expect(find.byKey(const Key('apiary-map')), findsNothing);

      expect(
        tester.getSemantics(find.byKey(const Key('apiaries-view-list-button'))),
        matchesSemantics(
          isButton: true,
          isSelected: true,
          hasSelectedState: true,
          isFocusable: true,
          hasTapAction: true,
          hasFocusAction: true,
          label: 'List view',
        ),
      );
    });

    testWidgets(
      'tapping the map segment shows the map, hides the list, and marks the map segment active',
      (tester) async {
        await tester.pumpWidget(
          _buildScreen(apiaries: [_apiary('a1', 'Serra Norte')]),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const Key('apiaries-view-map-button')));
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('apiary-map')), findsOneWidget);

        expect(
          tester.getSemantics(
            find.byKey(const Key('apiaries-view-map-button')),
          ),
          matchesSemantics(
            isButton: true,
            isSelected: true,
            hasSelectedState: true,
            isFocusable: true,
            hasTapAction: true,
            hasFocusAction: true,
            label: 'Map view',
          ),
        );
        // On the web a tooltip is spoken after the label: "Map view Map view".
        expect(
          tester
              .getSemantics(find.byKey(const Key('apiaries-view-map-button')))
              .tooltip,
          isEmpty,
        );
        expect(
          tester.getSemantics(
            find.byKey(const Key('apiaries-view-list-button')),
          ),
          matchesSemantics(
            isButton: true,
            isSelected: false,
            hasSelectedState: true,
            isFocusable: true,
            hasTapAction: true,
            hasFocusAction: true,
            label: 'List view',
          ),
        );
      },
    );

    testWidgets(
      'switching to map and back to list preserves the typed search query',
      (tester) async {
        await tester.pumpWidget(
          _buildScreen(
            apiaries: [_apiary('a1', 'Serra Norte'), _apiary('a2', 'Vale Sul')],
          ),
        );
        await tester.pumpAndSettle();

        await tester.enterText(
          find.byKey(const Key('apiaries-search-field')),
          'serra',
        );
        await tester.pumpAndSettle();
        expect(find.text('Vale Sul'), findsNothing);

        await tester.tap(find.byKey(const Key('apiaries-view-map-button')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('apiaries-view-list-button')));
        await tester.pumpAndSettle();

        // The search field still shows what was typed, and the list is
        // still filtered by it — the query wasn't reset by switching views
        // (#35 AC: "switching views preserves relevant context").
        expect(find.text('serra'), findsOneWidget);
        expect(find.text('Serra Norte'), findsOneWidget);
        expect(find.text('Vale Sul'), findsNothing);
      },
    );

    testWidgets('each toggle segment meets the 44x44 minimum tap target size', (
      tester,
    ) async {
      await tester.pumpWidget(
        _buildScreen(apiaries: [_apiary('a1', 'Serra Norte')]),
      );
      await tester.pumpAndSettle();

      for (final key in [
        'apiaries-view-list-button',
        'apiaries-view-map-button',
      ]) {
        final size = tester.getSize(find.byKey(Key(key)));
        expect(size.width, greaterThanOrEqualTo(44));
        expect(size.height, greaterThanOrEqualTo(44));
      }
    });

    testWidgets(
      'each toggle segment also shows a tooltip, for pointer users hovering/long-pressing it',
      (tester) async {
        await tester.pumpWidget(
          _buildScreen(apiaries: [_apiary('a1', 'Serra Norte')]),
        );
        await tester.pumpAndSettle();

        final tooltips = tester
            .widgetList<Tooltip>(find.byType(Tooltip))
            .map((t) => t.message)
            .toList();
        expect(tooltips, containsAll(['List view', 'Map view']));
      },
    );
  });

  group('pure sort/filter helpers', () {
    test('filterApiariesByQuery matches name case-insensitively', () {
      final apiaries = [_apiary('a', 'Serra Norte'), _apiary('b', 'Vale Sul')];
      expect(filterApiariesByQuery(apiaries, 'SERRA').map((a) => a.id), ['a']);
      expect(filterApiariesByQuery(apiaries, ''), apiaries);
      expect(filterApiariesByQuery(apiaries, '   '), apiaries);
      expect(filterApiariesByQuery(apiaries, 'zzz'), isEmpty);
    });

    test(
      'filterApiariesByQuery also matches place_label, diacritic-insensitively '
      '(FR-AP-6, #252/#254)',
      () {
        final apiaries = [
          _apiary('a', 'Colmeia 1', placeLabel: 'Montargil'),
          _apiary('b', 'Colmeia 2', placeLabel: 'São Domingos'),
          _apiary('c', 'Colmeia 3'), // no place_label
        ];
        expect(filterApiariesByQuery(apiaries, 'montargil').map((a) => a.id), [
          'a',
        ]);
        // PT "São" ≈ "sao" — case AND diacritic-insensitive (#254 AC).
        expect(
          filterApiariesByQuery(apiaries, 'sao domingos').map((a) => a.id),
          ['b'],
        );
        expect(filterApiariesByQuery(apiaries, 'SÃO').map((a) => a.id), ['b']);
        // An apiary with no place_label never throws/matches spuriously.
        expect(filterApiariesByQuery(apiaries, 'zzz'), isEmpty);
      },
    );

    test('filterApiariesByQuery matches either name OR place_label — a query '
        'need not appear in both', () {
      final apiaries = [_apiary('a', 'Encosta Norte', placeLabel: 'Alcácer')];
      expect(filterApiariesByQuery(apiaries, 'encosta').map((a) => a.id), [
        'a',
      ], reason: 'name-only match still works');
      expect(filterApiariesByQuery(apiaries, 'alcacer').map((a) => a.id), [
        'a',
      ], reason: 'place_label-only match, diacritic-folded');
    });

    test('sortApiariesByDistance orders ascending and puts no-location entries last', () {
      final apiaries = [
        _apiary('far', 'Far', lon: 10, lat: 0),
        _apiary('none', 'No Location'),
        _apiary('near', 'Near', lon: 0.01, lat: 0),
      ];
      final sorted = sortApiariesByDistance(
        apiaries,
        originLat: 0,
        originLon: 0,
      );
      expect(sorted.map((a) => a.id).toList(), ['near', 'far', 'none']);
    });

    test('sortApiariesByDistance passes latitude and longitude to the '
        'haversine primitive the right way round (#445)', () {
      // The fixture above sits entirely on the equator, where interchanging
      // latitude and longitude leaves both the distances and the ordering
      // unchanged — so it cannot catch the characteristic bug of the #445
      // consolidation (core/geo/distance.dart took its named arguments
      // lon-first, core/geo/haversine.dart takes them lat-first, and every
      // argument is a `double`, so a swapped binding still compiles).
      //
      // At 60°N/60°E a one-degree step east is only ~55.7km (shrunk by
      // cos(60°) = 0.5) while a one-degree step north is the full ~111.2km,
      // so 'east' must sort first. Swapping latitude and longitude at the
      // call site inverts exactly that relationship and reverses the order.
      final apiaries = [
        _apiary('north', 'Norte', lon: 60, lat: 61),
        _apiary('east', 'Leste', lon: 61, lat: 60),
      ];
      final sorted = sortApiariesByDistance(
        apiaries,
        originLat: 60,
        originLon: 60,
      );
      expect(sorted.map((a) => a.id).toList(), ['east', 'north']);
    });

    test('sortApiariesByName orders alphabetically', () {
      final apiaries = [_apiary('z', 'Zulu'), _apiary('a', 'Alpha')];
      final sorted = sortApiariesByName(apiaries);
      expect(sorted.map((a) => a.id).toList(), ['a', 'z']);
    });
  });

  group('apiariesViewModelProvider memoization (HIGH #2)', () {
    test('an unrelated provider change (the list/map view toggle) does not '
        'recompute the filtered/sorted list — only the actual inputs '
        '(stream, query, location) do', () async {
      final container = ProviderContainer(
        overrides: [
          apiariesStreamProvider.overrideWith(
            (ref) =>
                Stream.value([_apiary('z', 'Zulu'), _apiary('a', 'Alpha')]),
          ),
          // Avoids touching the real geolocator plugin (no platform
          // channel under a plain test(), unlike testWidgets()) — this
          // test only cares about apiariesViewModelProvider's own caching
          // behavior, not the resolved location value.
          deviceLocationServiceProvider.overrideWithValue(
            const _FakeDeviceLocationService(DeviceLocationUnavailable()),
          ),
        ],
      );
      addTearDown(container.dispose);

      // Establish a listener so the stream provider is actually evaluated
      // (a bare container.read of a StreamProvider's own .future can hang
      // without an active listener keeping it subscribed), then let its
      // first emission flow through the event queue before reading —
      // otherwise the first read could observe AsyncLoading, which is a
      // different AsyncValue instance every time regardless of
      // memoization. Mirrors apiaries_repository_test.dart's own
      // listen()+pumpEventQueue() pattern for watch()-backed streams.
      container.listen(apiariesStreamProvider, (previous, next) {});
      await pumpEventQueue();

      final first = container.read(apiariesViewModelProvider);

      // Before the fix, this computation ran straight inside build(), so
      // ANY rebuild of ApiariesListScreen — including one triggered by an
      // unrelated provider like this view toggle — redid the O(n)
      // filter+haversine-sort. Hoisted into its own Provider, Riverpod
      // caches the result: reading it again without touching one of its
      // three real inputs (stream/query/location) must return the exact
      // same object.
      container.read(apiariesViewProvider.notifier).state = ApiariesView.map;
      final second = container.read(apiariesViewModelProvider);

      expect(
        identical(first, second),
        isTrue,
        reason:
            'unrelated apiariesViewProvider change must not recompute '
            'apiariesViewModelProvider',
      );

      // Changing an actual input (the search query) DOES recompute.
      container.read(apiariesSearchQueryProvider.notifier).state = 'zulu';
      final third = container.read(apiariesViewModelProvider);

      expect(
        identical(first, third),
        isFalse,
        reason: 'a real input change (search query) must recompute it',
      );
    });
  });

  group('error state (HIGH #4: no test previously drove the error branch)', () {
    testWidgets(
      'shows an error state (not a crash) when the apiaries stream errors',
      (tester) async {
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              apiariesStreamProvider.overrideWith(
                (ref) => Stream<List<Apiary>>.error('boom'),
              ),
              deviceLocationServiceProvider.overrideWithValue(
                const _FakeDeviceLocationService(
                  DeviceLocationServicesDisabled(),
                ),
              ),
            ],
            child: const MaterialApp(
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: kSupportedLocales,
              home: Scaffold(body: ApiariesListScreen()),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.textContaining('Could not load apiaries'), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );
  });

  group('location refresh (#422)', () {
    // A device that starts east of centre — nearest to "East" — then moves
    // west; used to prove a re-fetch actually re-sorts the list, not just
    // that current() was called again.
    List<Apiary> eastWestApiaries() => [
      _apiary('east', 'East', lon: 10.0, lat: 0.0),
      _apiary('west', 'West', lon: -10.0, lat: 0.0),
    ];

    testWidgets(
      'the periodic timer re-acquires the location about every 10s and re-sorts',
      (tester) async {
        final service = _CountingDeviceLocationService(
          const DeviceLocationAvailable(lon: 9.0, lat: 0.0),
        );
        await tester.pumpWidget(
          _buildScreen(apiaries: eastWestApiaries(), service: service),
        );
        await tester.pumpAndSettle();

        // Device starts east, so East sorts first.
        expect(_cardTitles(tester), ['East', 'West']);
        final fetchesBeforeTick = service.callCount;

        // The user walks west; the next ~10s tick must re-fetch and re-sort.
        service.result = const DeviceLocationAvailable(lon: -9.0, lat: 0.0);
        await tester.pump(const Duration(seconds: 11));
        await tester.pumpAndSettle();

        expect(service.callCount, greaterThan(fetchesBeforeTick));
        expect(_cardTitles(tester), ['West', 'East']);

        // Dispose so the still-live periodic timer doesn't outlive the test.
        await tester.pumpWidget(const SizedBox());
      },
    );

    testWidgets(
      'the periodic refresh timer is cancelled when the screen is disposed',
      (tester) async {
        final service = _CountingDeviceLocationService(
          const DeviceLocationAvailable(lon: 0.0, lat: 0.0),
        );
        await tester.pumpWidget(
          _buildScreen(
            apiaries: [_apiary('a1', 'Serra Norte')],
            service: service,
          ),
        );
        await tester.pumpAndSettle();
        final fetchesBeforeDispose = service.callCount;

        // Tearing down the screen must cancel the timer in State.dispose —
        // if it didn't, flutter_test would itself fail the test for a pending
        // timer, and the later tick would push callCount up.
        await tester.pumpWidget(const SizedBox());
        await tester.pump(const Duration(seconds: 30));

        expect(service.callCount, fetchesBeforeDispose);
      },
    );

    testWidgets('pull-to-refresh re-acquires the location and re-sorts', (
      tester,
    ) async {
      final service = _CountingDeviceLocationService(
        const DeviceLocationAvailable(lon: 9.0, lat: 0.0),
      );
      await tester.pumpWidget(
        _buildScreen(apiaries: eastWestApiaries(), service: service),
      );
      await tester.pumpAndSettle();
      expect(_cardTitles(tester), ['East', 'West']);

      // Move west, then pull down on the list to force a refresh.
      service.result = const DeviceLocationAvailable(lon: -9.0, lat: 0.0);
      await tester.fling(
        find.byKey(const Key('apiaries-list-refresh-indicator')),
        const Offset(0, 300),
        1000,
      );
      await tester.pumpAndSettle();

      expect(service.callCount, greaterThan(1));
      expect(_cardTitles(tester), ['West', 'East']);

      await tester.pumpWidget(const SizedBox());
    });

    testWidgets(
      'polling is suspended while the tab is offstage and resumes with a '
      'catch-up fetch when it becomes visible again',
      (tester) async {
        final visible = ValueNotifier<bool>(true);
        addTearDown(visible.dispose);
        final service = _CountingDeviceLocationService(
          const DeviceLocationAvailable(lon: 0.0, lat: 0.0),
        );
        await tester.pumpWidget(
          _buildScreen(
            apiaries: [_apiary('a1', 'Serra Norte')],
            service: service,
            tabVisible: visible,
          ),
        );
        await tester.pumpAndSettle();

        // Switch away from the Apiaries tab: its indexedStack branch goes
        // offstage (TickerMode disabled). The screen stays mounted, but must
        // stop polling — no new fetch, no matter how much time elapses.
        visible.value = false;
        await tester.pump();
        final countWhileHidden = service.callCount;
        await tester.pump(const Duration(seconds: 30));
        expect(service.callCount, countWhileHidden);

        // Return to the Apiaries tab: an immediate catch-up fetch, then the
        // ~10s polling resumes.
        visible.value = true;
        await tester.pump();
        expect(
          service.callCount,
          greaterThan(countWhileHidden),
          reason: 'a catch-up fetch fires when the tab becomes visible',
        );
        final countAfterReturn = service.callCount;

        await tester.pump(const Duration(seconds: 11));
        await tester.pumpAndSettle();
        expect(
          service.callCount,
          greaterThan(countAfterReturn),
          reason: 'the periodic timer resumed once the tab is visible again',
        );

        await tester.pumpWidget(const SizedBox());
      },
    );

    testWidgets(
      'polling stops when the app is backgrounded and resumes with a catch-up '
      'fetch when it is foregrounded',
      (tester) async {
        final service = _CountingDeviceLocationService(
          const DeviceLocationAvailable(lon: 0.0, lat: 0.0),
        );
        await tester.pumpWidget(
          _buildScreen(
            apiaries: [_apiary('a1', 'Serra Norte')],
            service: service,
          ),
        );
        await tester.pumpAndSettle();

        // Background the app: the timer must stop firing.
        await _backgroundApp(tester);
        final countWhilePaused = service.callCount;
        await tester.pump(const Duration(seconds: 30));
        expect(service.callCount, countWhilePaused);

        // Foreground again: an immediate catch-up fetch, then polling resumes.
        await _foregroundApp(tester);
        expect(
          service.callCount,
          greaterThan(countWhilePaused),
          reason: 'a catch-up fetch fires on foreground',
        );
        final countAfterResume = service.callCount;

        await tester.pump(const Duration(seconds: 11));
        await tester.pumpAndSettle();
        expect(
          service.callCount,
          greaterThan(countAfterResume),
          reason: 'the periodic timer resumed once foregrounded',
        );

        await tester.pumpWidget(const SizedBox());
      },
    );
  });

  // #636 (FR-UX-1): the empty state used to read `Tap "Add apiary" to create
  // one.`, naming a control that isn't on screen — the Apiaries tab has two
  // quick actions (#52), so the shell renders them behind the collapsed
  // "Actions" speed dial (#347), which must not change. The copy now
  // describes the action instead of naming a control, which also stays true
  // if the tab ever drops back to a single, directly-labelled FAB.
  group('empty state copy (#636, FR-UX-1)', () {
    /// Labels of the quick-add options the shell hides behind the Apiaries
    /// tab's collapsed "Actions" toggle. This asserts on the COPY, not on the
    /// shell (which this screen-level harness doesn't mount): whatever the
    /// empty-state wording becomes, it must never quote one of these, because
    /// none of them is on screen until the toggle is expanded.
    List<String> hiddenControlLabels(AppLocalizations l10n) => [
      l10n.addApiary,
      l10n.addTodo,
    ];

    for (final (locale, expected) in const [
      (Locale('en'), 'No apiaries yet. Add your first apiary to get started.'),
      (
        Locale('pt'),
        'Ainda não há apiários. Adicione o seu primeiro apiário para começar.',
      ),
    ]) {
      testWidgets(
        'in ${locale.languageCode} it describes the action without naming a '
        'control that is not on screen',
        (tester) async {
          await tester.pumpWidget(_buildScreen(apiaries: [], locale: locale));
          await tester.pumpAndSettle();

          final context = tester.element(find.byType(EmptyState));
          final l10n = AppLocalizations.of(context);
          expect(l10n.apiariesEmpty, expected);
          expect(find.text(expected), findsOneWidget);

          for (final label in hiddenControlLabels(l10n)) {
            expect(
              find.textContaining(label),
              findsNothing,
              reason:
                  '"$label" labels an action hidden behind the collapsed '
                  '"Actions" speed dial, so the empty state must not tell the '
                  'user to tap it',
            );
          }
        },
      );
    }
  });

  // #650: at a wide desktop viewport the list content is capped at
  // BrandDimens.maxWidthList instead of stretching across the whole window,
  // while the map view stays full-bleed by design (its own doc comment,
  // apiaries_list_screen.dart).
  group('content width at a wide viewport (#650)', () {
    for (final locale in const [Locale('en'), Locale('pt')]) {
      testWidgets(
        'in ${locale.languageCode} a row stays within maxWidthList and the '
        'map view still renders full-bleed',
        (tester) async {
          tester.view.physicalSize = const Size(1280, 800);
          tester.view.devicePixelRatio = 1.0;
          addTearDown(tester.view.resetPhysicalSize);
          addTearDown(tester.view.resetDevicePixelRatio);

          // Deliberately no device location fixture here (defaults to
          // [DeviceLocationUnavailable]): this group is only about the
          // content-width cap, and an available location draws the map's
          // own user-location pin, which is unrelated pre-existing overflow
          // territory (`_UserPin`, apiary_map_screen.dart) this PR does not
          // touch.
          await tester.pumpWidget(
            _buildScreen(
              apiaries: [_apiary('a1', 'Serra Norte', lat: 40.0, lon: -8.0)],
              locale: locale,
            ),
          );
          await tester.pumpAndSettle();

          final rowWidth = tester
              .getSize(find.byType(BrandRowCard).first)
              .width;
          expect(rowWidth, lessThanOrEqualTo(BrandDimens.maxWidthList));

          // Switch to the map view — it must still span the full viewport
          // rather than being clamped to the same column.
          await tester.tap(find.byKey(const Key('apiaries-view-map-button')));
          await tester.pumpAndSettle();

          final mapWidth = tester.getSize(find.byKey(const Key('apiary-map')));
          expect(mapWidth.width, greaterThan(BrandDimens.maxWidthList));
        },
      );
    }
  });
}
