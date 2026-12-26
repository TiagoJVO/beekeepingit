import 'dart:async';
import 'dart:io';

import 'package:beekeepingit_client/main.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

/// A record name a user typed: it must never reach the released console.
const _planted = 'Colmeia do Zé';

/// What [body] writes to the console.
List<String> _printed(void Function() body) {
  final lines = <String>[];
  runZoned(
    body,
    zoneSpecification: ZoneSpecification(
      print: (_, _, _, line) => lines.add(line),
    ),
  );
  return lines;
}

void main() {
  group('release logging (#849, NFR-OBS-1, NFR-SEC-1)', () {
    late FlutterExceptionHandler? previousOnError;
    late bool Function(Object, StackTrace)? previousAsyncOnError;

    setUp(() {
      previousOnError = FlutterError.onError;
      previousAsyncOnError = PlatformDispatcher.instance.onError;
    });
    tearDown(() {
      FlutterError.onError = previousOnError;
      PlatformDispatcher.instance.onError = previousAsyncOnError;
    });

    // ErrorWidget.builder is global too, and release mode replaces it.
    void configure() {
      final builder = ErrorWidget.builder;
      configureGlobalErrorHandlers(releaseMode: true);
      ErrorWidget.builder = builder;
    }

    test('a framework error is logged without its text', () {
      FlutterError.onError = FlutterError.presentError;
      final lines = _printed(() {
        configure();
        FlutterError.onError!(
          FlutterErrorDetails(
            exception: StateError('no row for $_planted'),
            stack: StackTrace.current,
          ),
        );
      });

      expect(lines.join('\n'), contains('StateError'));
      expect(lines.join('\n'), isNot(contains(_planted)));
    });

    test('an uncaught async error is logged without its text', () {
      final lines = _printed(() {
        configure();
        PlatformDispatcher.instance.onError!(
          StateError('no row for $_planted'),
          StackTrace.fromString('Error: $_planted\n    at f (main.js:1:2)'),
        );
      });

      expect(lines.join('\n'), contains('StateError'));
      expect(lines.join('\n'), contains('main.js:1:2'));
      expect(lines.join('\n'), isNot(contains(_planted)));
    });

    // The web engine never calls PlatformDispatcher.onError: without a zone the
    // browser prints an uncaught error, text and all.
    test(
      'in release, an error nobody caught is logged without its text',
      () async {
        final lines = <String>[];
        await runZoned(
          () async {
            runGuarded(
              () => Future<void>.error(StateError('no row for $_planted')),
              releaseMode: true,
            );
            await Future<void>.delayed(Duration.zero);
          },
          zoneSpecification: ZoneSpecification(
            print: (_, _, _, line) => lines.add(line),
          ),
        );

        expect(lines.single, contains('Uncaught async error (StateError)'));
        expect(lines.single, isNot(contains(_planted)));
      },
    );

    test('a provider failure is logged without its arguments or error', () {
      final failing = Provider.family<int, String>(
        (ref, name) => throw StateError('no row for $name'),
      );
      final lines = _printed(() {
        final container = ProviderContainer(
          observers: [AppProviderObserver(releaseMode: true)],
        );
        addTearDown(container.dispose);
        expect(() => container.read(failing(_planted)), throwsA(anything));
      });

      expect(lines.join('\n'), contains('Provider failed'));
      expect(lines.join('\n'), isNot(contains(_planted)));
    });

    test('nothing in lib/ logs past core/diagnostics/log.dart', () {
      final forbidden = RegExp(
        r'''^\s*import\s+['"]dart:developer|\b(print|debugPrint)\(''',
      );
      final offenders = [
        for (final file in Directory('lib').listSync(recursive: true))
          if (file is File &&
              file.path.endsWith('.dart') &&
              !file.path
                  .replaceAll(r'\', '/')
                  .endsWith('core/diagnostics/log.dart'))
            for (final (i, line) in file.readAsLinesSync().indexed)
              if (!line.trimLeft().startsWith('//') && forbidden.hasMatch(line))
                '${file.path}:${i + 1}',
      ];
      expect(offenders, isEmpty);
    });
  });
}
