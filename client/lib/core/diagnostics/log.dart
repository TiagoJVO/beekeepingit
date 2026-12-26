/// The one way `lib/` logs (#849, NFR-OBS-1). `dart:developer`'s `log` prints
/// nothing in a dart2js build, so the released app prints warnings and errors
/// to the browser's console. Nothing is sent anywhere.
///
/// In release a line holds [appLog]'s message, the error's type and an
/// [ApiException]'s status and code, never the error's text, which can hold a
/// record (NFR-SEC-1). So a message must not hold organization data either.
library;

import 'dart:developer' as developer;

import 'package:flutter/foundation.dart';

import '../api/api_client.dart';

/// [info] is dropped in release.
enum LogLevel { info, warning, error }

/// Lets a test read what code that does not pass `releaseMode` would print.
@visibleForTesting
bool? debugLogReleaseMode;

void appLog(
  String message, {
  required String name,
  LogLevel level = LogLevel.warning,
  Object? error,
  StackTrace? stackTrace,
  bool? releaseMode,
}) {
  if (!(releaseMode ?? debugLogReleaseMode ?? kReleaseMode)) {
    developer.log(message, name: name, error: error, stackTrace: stackTrace);
    return;
  }
  if (level == LogLevel.info) return;
  final line = StringBuffer('${level.name.toUpperCase()} [$name] $message');
  if (error != null) line.write(' (${error.runtimeType})');
  if (error is ApiException) {
    line.write(' status=${error.statusCode} code=${error.code}');
  }
  if (level == LogLevel.error && stackTrace != null) {
    for (final frame in stackTrace.toString().split('\n')) {
      if (_stackFrame.hasMatch(frame)) line.write('\n$frame');
    }
  }
  // ignore: avoid_print
  print(line.toString());
}

/// A browser's stack can start with the error's text, so only lines shaped like
/// a frame are kept (V8, Firefox/Safari, Dart VM).
final _stackFrame = RegExp(
  r'^(\s*at .*:\d+:\d+\)?|[^\s@]*@\S+:\d+:\d+|#\d+\s+.*:\d+\))$',
);
