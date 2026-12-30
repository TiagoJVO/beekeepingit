/// The CSV of the organization export (#69, FR-IE-1), as
/// `docs/architecture/export.md` describes it.
library;

import 'dart:convert';
import 'dart:typed_data';

/// What a spreadsheet would run as a formula, and the quote that says a cell
/// was guarded.
final _guarded = RegExp('^[=+\\-@\t\r\']');

/// UTF-8 with a BOM, CRLF between rows. In Portuguese `;` separates the cells
/// and a comma the decimals, as a Portuguese spreadsheet reads them. A [String]
/// cell is guarded against formulas, a [num] is not, and a map or a list is
/// written as JSON (whose decimals keep the point).
Uint8List csvBytes(
  List<String> header,
  Iterable<List<Object?>> rows, {
  required bool portuguese,
}) {
  final delimiter = portuguese ? ';' : ',';

  String quoted(String text) =>
      text.contains(delimiter) ||
          text.contains('"') ||
          text.contains('\r') ||
          text.contains('\n')
      ? '"${text.replaceAll('"', '""')}"'
      : text;

  String cell(Object? value) => switch (value) {
    null => '',
    num() => portuguese ? '$value'.replaceAll('.', ',') : '$value',
    String() => quoted(_guarded.hasMatch(value) ? "'$value" : value),
    _ => quoted(jsonEncode(value)),
  };

  final lines = [
    header.map(quoted).join(delimiter),
    for (final row in rows) row.map(cell).join(delimiter),
  ];
  return utf8.encode('\uFEFF${lines.join('\r\n')}');
}
