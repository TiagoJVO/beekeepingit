import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// #1088 (FR-UX-1, FR-PL-1): the installed app and the page describe
/// themselves in plain words, in the person's language where the platform
/// allows it.
const _en =
    'Record your apiaries, activities, journeys and todos, even with no signal.';
const _pt =
    'Registe os seus apiários, atividades, jornadas e tarefas, mesmo sem rede.';

void main() {
  test('the manifest says its language and carries the Portuguese', () {
    final manifest = jsonDecode(
      File('web/manifest.json').readAsStringSync(),
    ) as Map<String, dynamic>;
    expect(manifest['lang'], 'en-GB');
    expect(manifest['description'], _en);
    expect(manifest['description_localized'], {'pt': _pt});
  });

  test('the page description follows the browser language', () {
    expect(
      File('web/index.html').readAsStringSync(),
      contains('<meta name="description" content="$_en">'),
    );
    expect(File('web/splash.js').readAsStringSync(), contains(_pt));
  });
}
