/// Text limits count characters (Unicode code points), as the services, the
/// database and JSON Schema's `maxLength` do (#1002). Flutter's `maxLength`
/// counts grapheme clusters, so an emoji family is one there and five here.
///
/// A limited field keeps `maxLength` and adds both of these:
///
/// ```dart
/// TextFormField(
///   maxLength: 200,
///   inputFormatters: [CharacterLimitFormatter(200)],
///   buildCounter: characterCounter(controller),
/// )
/// ```
library;

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'field_error.dart';

/// Stops typing and pasting at [max] code points, without splitting an emoji.
class CharacterLimitFormatter extends TextInputFormatter {
  CharacterLimitFormatter(this.max);

  final int max;

  @override
  TextEditingValue formatEditUpdate(
    TextEditingValue oldValue,
    TextEditingValue newValue,
  ) {
    final length = newValue.text.runes.length;
    final oldLength = oldValue.text.runes.length;
    // A value already over the limit can still be shortened.
    if (length <= max || length < oldLength) return newValue;
    if (newValue.text == oldValue.text) return newValue;
    if (oldLength >= max) return oldValue;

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
