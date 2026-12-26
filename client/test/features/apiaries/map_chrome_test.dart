import 'dart:io';

import 'package:beekeepingit_client/features/apiaries/map_chrome.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:flutter_test/flutter_test.dart';

/// #909 (FR-AP-3, D-16) — the maps keep the scrolling and background they had
/// before flutter_map 8.4, which changed both defaults.
void main() {
  test(
    'the shared map options zoom in steps, rotate at once and draw no grid',
    () {
      expect(
        mapInteractionOptions.scrollZoomOptions,
        const ScrollZoomOptions.snap(),
      );
      expect(mapInteractionOptions.rotationThreshold, 0);
      expect(mapBackgroundGridOptions, isNull);
    },
  );

  // The options only help on a map that passes them, and a map that does not
  // looks fine in review. So every screen that builds one is checked.
  test('every map screen uses the shared options', () {
    final screens = Directory('lib')
        .listSync(recursive: true)
        .whereType<File>()
        .where((file) => file.path.endsWith('.dart'))
        .where((file) => file.readAsStringSync().contains('MapOptions('))
        .toList();
    expect(screens, isNotEmpty);

    for (final screen in screens) {
      final source = screen.readAsStringSync();
      final maps = 'MapOptions('.allMatches(source).length;
      for (final option in const [
        'interactionOptions: mapInteractionOptions,',
        'backgroundGridOptions: mapBackgroundGridOptions,',
      ]) {
        expect(
          option.allMatches(source).length,
          maps,
          reason: '${screen.path} builds a map without `$option`',
        );
      }
    }
  });
}
