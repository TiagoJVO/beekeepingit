// No raw exception or server text reaches a person (#1077, FR-UX-1,
// NFR-I18N-1).

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// Placeholder names that would take an error's own text.
const _banned = {'error', 'err', 'exception', 'detail', 'message', 'e'};

/// `reason` is filled with a translated delivery reason in these two only.
const _reasonKeys = {
  'membersResendStillFailing',
  'membersInviteCreatedNotSent',
};

/// The Dart files under [root], without their comment lines.
Iterable<(String, String)> _sources(String root) sync* {
  for (final file in Directory(root).listSync(recursive: true)) {
    final path = file.path.replaceAll(r'\', '/');
    if (file is! File ||
        !path.endsWith('.dart') ||
        path.startsWith('lib/l10n/gen')) {
      continue;
    }
    yield (
      path,
      file.readAsStringSync().replaceAll(
        RegExp(r'^\s*//.*$', multiLine: true),
        '',
      ),
    );
  }
}

void main() {
  test('no translated message takes a raw error', () {
    final offenders = <String>[];
    for (final file in Directory('lib/l10n/arb').listSync().cast<File>()) {
      final arb = jsonDecode(file.readAsStringSync()) as Map<String, dynamic>;
      for (final MapEntry(:key, :value) in arb.entries) {
        if (key.startsWith('@')) continue;
        for (final match in RegExp(
          r'\{\s*(\w+)\s*[,}]',
        ).allMatches(value as String)) {
          final name = match[1]!;
          if (_banned.contains(name) ||
              (name == 'reason' && !_reasonKeys.contains(key))) {
            offenders.add('${file.path}: $key takes {$name}');
          }
        }
      }
    }
    expect(offenders, isEmpty);
  });

  // The screens word a failure from its code, so they have no use for either.
  test('no feature reads an error\'s own message or detail', () {
    final read = RegExp(r'\.detail\b|\b(e|err|error|fe)\.message\b');
    final offenders = [
      for (final (path, source) in _sources('lib/features'))
        for (final match in read.allMatches(source)) '$path: ${match[0]}',
    ];
    expect(offenders, isEmpty);
  });

  test('no screen puts an error into a message, a Text or a toast', () {
    // A call to a message or widget whose arguments hold an error's text.
    final call = RegExp(
      r'(\bl10n\.\w+|\bText|\bshowAppToast|\bLoadErrorView)\s*\(',
    );
    // `$err`, `${state.error}`, `$_loadError`, and the like.
    final raw = RegExp(
      r'\$\{?(e|err|error|\w*Error)\b|\$\{[^}]*\.error\b|\.detail\b|'
      r'\b(e|err|error|\w*Error)!?\.toString\(\)|'
      r'\b(fe|e|err|error)\.message\b',
    );
    final offenders = <String>[];
    for (final (path, source) in _sources('lib')) {
      for (final match in call.allMatches(source)) {
        var depth = 1;
        var end = match.end;
        while (end < source.length && depth > 0) {
          if (source[end] == '(') depth++;
          if (source[end] == ')') depth--;
          end++;
        }
        final found = raw.firstMatch(source.substring(match.end, end));
        if (found != null) offenders.add('$path: ${match[0]}...${found[0]}');
      }
    }
    expect(offenders, isEmpty);
  });
}
