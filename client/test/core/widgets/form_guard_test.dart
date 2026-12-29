// Every form must be an AnnouncedForm with InputDecorator's own error text, or
// errors are spoken twice (#802) or leave the field's node (#801).

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  test('no bare Form( and no errorBuilder: in lib', () {
    // An image's errorBuilder takes three arguments; a field's takes two.
    final banned = RegExp(
      r'(?<![A-Za-z_])Form\(|errorBuilder:(?! \(\w+, \w+, \w+\))',
    );
    final offenders = <String>[];
    for (final file in Directory('lib').listSync(recursive: true)) {
      final path = file.path.replaceAll(r'\', '/');
      if (file is! File || !path.endsWith('.dart')) continue;
      if (path.endsWith('core/widgets/field_error.dart')) continue;
      final lines = file.readAsLinesSync();
      for (var i = 0; i < lines.length; i++) {
        final line = lines[i].trimLeft();
        if (line.startsWith('//')) continue;
        if (banned.hasMatch(line)) offenders.add('$path:${i + 1}: $line');
      }
    }
    expect(offenders, isEmpty);
  });
}
