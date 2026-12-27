/// The "a floating button never covers content" contract (#777, FR-UX-1,
/// FR-UX-2).
///
/// A bottom inset inside a scroll view only clears the button at the END of the
/// scroll, so this scrolls [target] into the button's own band — the worst
/// offset — and asserts they still do not overlap.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

/// A short 375px-wide handset, where the content overflows the body.
void useShortPhone(WidgetTester tester) {
  tester.view.physicalSize = const Size(375, 600);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
}

Future<void> expectFabNeverCovers(
  WidgetTester tester, {
  required Finder fab,
  required Finder target,
}) async {
  final position = tester
      .state<ScrollableState>(
        find.ancestor(of: target, matching: find.byType(Scrollable)).first,
      )
      .position;
  final wanted =
      position.pixels + tester.getCenter(target).dy - tester.getCenter(fab).dy;
  position.jumpTo(
    wanted.clamp(position.minScrollExtent, position.maxScrollExtent),
  );
  await tester.pumpAndSettle();

  final button = tester.getRect(fab);
  final viewport = tester.getRect(
    find.ancestor(of: target, matching: find.byType(Scrollable)).first,
  );
  // Only what the viewport paints can be under the button.
  final visible = tester.getRect(target).intersect(viewport);
  expect(
    visible.overlaps(button),
    isFalse,
    reason:
        'the floating button covers content\nbutton: $button\n'
        'content: $visible',
  );
  expect(
    viewport.overlaps(button),
    isFalse,
    reason: 'nothing may scroll under the button (viewport: $viewport)',
  );
}
