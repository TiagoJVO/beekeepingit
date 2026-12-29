import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// The start-up screen lives in `web/`, before Flutter runs (#1079).
void main() {
  final html = File('web/index.html').readAsStringSync();
  final script = File('web/splash.js').readAsStringSync();

  test('index.html paints the logo with a text alternative and a line', () {
    expect(html, contains('<html lang="en-GB">'));
    expect(
      html,
      contains('src="assets/assets/brand/beekeepingit-on-dark.png"'),
    );
    expect(html, contains('alt="BeekeepingIT by Melargil"'));
    expect(html, contains('Starting…'));
  });

  test('the script is external, since the CSP refuses inline ones', () {
    expect(html, contains('<script src="splash.js"></script>'));
    expect(RegExp(r'<script(?![^>]*\bsrc=)').hasMatch(html), isFalse);
  });

  test('the script speaks Portuguese and leaves on the first frame', () {
    expect(script, contains('pt-PT'));
    expect(script, contains('A iniciar…'));
    expect(script, contains('flutter-first-frame'));
  });
}
