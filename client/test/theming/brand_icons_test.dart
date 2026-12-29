import 'dart:io';

import 'package:beekeepingit_client/features/activities/activity_list_widgets.dart';
import 'package:beekeepingit_client/features/activities/activity_types.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

/// #1080 (FR-UX-1, FR-AX-1, D-18): one icon for each meaning, as
/// docs/brand/icons.md lists them, defined once in `brand_icons.dart`.
const _definitions = 'lib/theming/brand_icons.dart';

/// The icon names in the second column of the list's tables.
Set<String> _listed() => {
  for (final line in File('../docs/brand/icons.md').readAsLinesSync())
    ?RegExp(r'^\|[^|]+\|\s*`([a-z0-9_]+)`\s*\|').firstMatch(line)?.group(1),
};

/// Generated files hold no icons.
Iterable<File> _sources() =>
    Directory('lib')
        .listSync(recursive: true)
        .whereType<File>()
        .where((f) => f.path.endsWith('.dart'));

void main() {
  test('every listed icon is defined', () {
    final source = File(_definitions).readAsStringSync();
    expect(_listed(), isNotEmpty);
    for (final name in _listed()) {
      expect(source, contains(RegExp('Icons\\.$name\\b')), reason: name);
    }
  });

  test('a listed meaning is named only in brand_icons.dart', () {
    final stems = {
      for (final name in _listed())
        name.replaceFirst(RegExp(r'_(outlined|outline)$'), ''),
      // What the list replaced.
      'clear',
      'add_circle',
      'checklist',
    };
    final forbidden = RegExp(
      '\\bIcons\\.(${stems.join('|')})(_outlined|_outline|_rounded|_sharp)?\\b',
    );
    final found = [
      for (final file in _sources())
        if (!file.path.replaceAll(r'\', '/').endsWith(_definitions))
          for (final match in forbidden.allMatches(file.readAsStringSync()))
            '${file.path}: ${match.group(0)}',
    ];
    expect(found, isEmpty);
  });

  test('every IconButton has a tooltip', () {
    final opening = RegExp(r'\bIconButton(\.\w+)?\(');
    final found = <String>[];
    for (final file in _sources()) {
      final source = file.readAsStringSync();
      for (final match in opening.allMatches(source)) {
        // `IconButton.styleFrom(` is a style, not a button.
        if (match.group(1) == '.styleFrom') continue;
        var depth = 1;
        var end = match.end;
        for (; depth > 0; end++) {
          if (source[end] == '(') depth++;
          if (source[end] == ')') depth--;
        }
        if (!source.substring(match.end, end).contains('tooltip:')) {
          final line = '\n'.allMatches(source.substring(0, match.start)).length;
          found.add('${file.path}:${line + 1}');
        }
      }
    }
    expect(found, isEmpty);
  });

  test('a harvest and an apiary do not look the same', () {
    expect(activityTypeIcon(activityTypeHarvest), Icons.agriculture_outlined);
    expect(activityTypeIcon('other'), Icons.edit_note_outlined);
  });
}
