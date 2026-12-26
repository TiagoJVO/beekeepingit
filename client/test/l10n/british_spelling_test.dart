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
    // -ize verbs (but not size, prize, seize), the common -or words and
    // "center".
    final american = RegExp(
      r'\b(?![a-z]*(?:size|sized|sizes|sizing|prize|prizes|seize|seized)\b)'
      r'[a-z]{2,}iz(?:e[sd]?|er|ing|ations?)\b'
      r'|\b(?:color|favor|neighbor|behavior|flavor|harbor|honor(?!ar)|humor(?!ous)'
      r'|labor(?!a)|odor|vapor|analyz)'
      r'|center',
      caseSensitive: false,
    );
    // The pattern itself: it must see these and leave those alone.
    for (final text in ['Organization', 'Maximize map', 'Favorite color']) {
      expect(american.hasMatch(text), isTrue, reason: text);
    }
    for (final text in ['Font size', 'Resize', 'Floor editor', 'Laboratory']) {
      expect(american.hasMatch(text), isFalse, reason: text);
    }

    expect({
      for (final MapEntry(:key, :value) in arb.entries)
        if (!key.startsWith('@') && american.hasMatch(value as String))
          key: value,
    }, isEmpty);
  });
}
