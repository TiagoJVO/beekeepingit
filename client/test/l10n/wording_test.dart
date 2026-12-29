// The wording rules of #1085 (NFR-I18N-1, FR-UX-1, D-34).

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

Map<String, String> _arb(String locale) => {
  for (final MapEntry(:key, :value) in (jsonDecode(
    File('lib/l10n/arb/app_$locale.arb').readAsStringSync(),
  ) as Map<String, dynamic>).entries)
    if (!key.startsWith('@')) key: value as String,
};

/// A message under a key that ends like this is a sentence.
final _sentenceKey = RegExp(
  r'(Success|Error|Required|Invalid|Empty|TooLong|NoResults)$',
);

/// Sentences whose key does not say so.
const _sentences = {
  'organizationDetailsSaved',
  'organizationDetailsNoChanges',
  'organizationDetailsSaveFailed',
  'stockDeclarationSaved',
  'historySupersededDetail',
  'apiaryFormLocationNotSet',
  'journeyAttachmentAutoSelectedHint',
  'offlineBannerMessage',
};

/// Labels, not sentences.
const _labels = {'syncStatusError'};

/// Whether the text, or the last branch of its plural, ends a sentence.
bool _ends(String text) =>
    RegExp(r'[.?!…]$').hasMatch(text.replaceAll(RegExp(r'\}+$'), ''));

void main() {
  final en = _arb('en');
  final pt = _arb('pt');

  test('every sentence ends with a full stop', () {
    final missing = [
      for (final arb in [en, pt])
        for (final MapEntry(:key, :value) in arb.entries)
          if ((_sentenceKey.hasMatch(key) || _sentences.contains(key)) &&
              !_labels.contains(key) &&
              !_ends(value))
            '$key: $value',
    ];
    expect(missing, isEmpty);
  });

  test('Portuguese ends a message the way English does', () {
    final different = [
      for (final key in en.keys)
        if (_ends(en[key]!) != _ends(pt[key]!)) key,
    ];
    expect(different, isEmpty);
  });

  test('English adds a thing, it does not make a "new" one', () {
    // "Add a new journey" sits below the existing ones in the journey picker.
    const allowed = {'journeyPickerCreateNewAction'};
    final words = RegExp(
      r'\bnew (apiary|activity|journey|todo)\b',
      caseSensitive: false,
    );
    final found = [
      for (final MapEntry(:key, :value) in en.entries)
        if (words.hasMatch(value) && !allowed.contains(key)) '$key: $value',
    ];
    expect(found, isEmpty);
  });

  test('neither language uses the words it replaced', () {
    final banned = {
      'en': RegExp(
        r'\b(tasks?|to-dos?|sign-in provider)\b',
        caseSensitive: false,
      ),
      'pt': RegExp(
        r'\b(você|app|aba|marcador|fornecedor|neste ambiente)\b',
        caseSensitive: false,
        unicode: true,
      ),
    };
    final found = [
      for (final MapEntry(key: locale, value: words) in banned.entries)
        for (final MapEntry(:key, :value) in _arb(locale).entries)
          if (words.hasMatch(value)) '$locale $key: $value',
    ];
    expect(found, isEmpty);
  });
}
