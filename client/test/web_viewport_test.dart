import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// #909 (FR-UX-1) — the app stays inside the phone's safe area.
///
/// Since Flutter 3.50 the engine honours `viewport-fit=cover` from `index.html`
/// and draws under the notch and the home indicator. The screens are not laid
/// out for that, and neither widget tests nor desktop Chrome have such insets
/// to show it. Going edge to edge needs the layouts checked on a real phone.
void main() {
  test('index.html does not ask for an edge-to-edge viewport', () {
    final html = File('web/index.html').readAsStringSync();
    final viewports = RegExp('<meta name="viewport"[^>]*>').allMatches(html);

    expect(viewports, hasLength(1));
    expect(viewports.single.group(0), isNot(contains('viewport-fit')));
  });
}
