/// Text limits count characters (Unicode code points), as the services, the
/// database and JSON Schema's `maxLength` do (#1002). Flutter's `maxLength`
/// counts grapheme clusters, so an emoji family is one there and five here.
///
/// A limited field keeps `maxLength`, turns Flutter's own limiter off and adds
/// the two below. Keep one formatter per field, in the `State`: it remembers
/// what the field held before the keyboard started composing a word.
///
/// ```dart
/// final _nameLimit = CharacterLimitFormatter(200);
///
/// TextFormField(
///   maxLength: 200,
///   maxLengthEnforcement: MaxLengthEnforcement.none,
///   inputFormatters: [_nameLimit],
///   buildCounter: characterCounter(controller),
///   errorBuilder: announcedFieldError,
///   validator: characterLimitValidator(200, message),
/// )
/// ```
library;

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'field_error.dart';

/// Stops typing and pasting at [max] code points, without splitting an emoji.
/// A word still being composed is left whole and cut once it ends.
class CharacterLimitFormatter extends TextInputFormatter {
  CharacterLimitFormatter(this.max);

  final int max;

  TextEditingValue? _beforeComposing;

  @override
  TextEditingValue formatEditUpdate(
    TextEditingValue oldValue,
    TextEditingValue newValue,
  ) {
    final before = oldValue.composing.isValid
        ? _beforeComposing ?? oldValue
        : oldValue;
    if (newValue.composing.isValid) {
      _beforeComposing = before;
      return newValue;
    }
    _beforeComposing = null;

    final length = newValue.text.runes.length;
    final previous = before.text.runes.length;
    // A value already over the limit can still be shortened.
    if (length <= max || length <= previous) return newValue;
    if (previous >= max) return before.copyWith(composing: TextRange.empty);

    final kept = StringBuffer();
    var count = 0;
    for (final character in newValue.text.characters) {
      count += character.runes.length;
      if (count > max) break;
      kept.write(character);
    }
    final text = kept.toString();
    return TextEditingValue(
      text: text,
      selection: TextSelection.collapsed(
        offset: newValue.selection.end.clamp(0, text.length),
      ),
    );
  }
}

/// The save-time check for a limited field: [CharacterLimitFormatter] lets a
/// word still being composed run over [max]. Counts the trimmed text, which is
/// what gets saved.
FormFieldValidator<String> characterLimitValidator(int max, String message) =>
    (value) => (value ?? '').trim().runes.length > max ? message : null;

/// [fieldCounter], counting what [CharacterLimitFormatter] counts.
InputCounterWidgetBuilder characterCounter(TextEditingController controller) =>
    (
      context, {
      required currentLength,
      required maxLength,
      required isFocused,
    }) => fieldCounter(
      context,
      currentLength: controller.text.runes.length,
      maxLength: maxLength,
      isFocused: isFocused,
    );
