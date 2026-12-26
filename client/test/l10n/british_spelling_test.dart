import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// D-34, #753: English copy is British. Values only — keys, placeholders and
/// identifiers keep the domain spelling (`organizationTitle`).
void main() {
  test('no English text uses an American spelling', () {
    final arb = jsonDecode(
      File('lib/l10n/arb/app_en.arb').readAsStringSync(),
    ) as Map<String, dynamic>;
    final american = RegExp('organiz|center', caseSensitive: false);

    expect({
      for (final MapEntry(:key, :value) in arb.entries)
        if (!key.startsWith('@') && american.hasMatch(value as String))
          key: value,
    }, isEmpty);
  });
}
