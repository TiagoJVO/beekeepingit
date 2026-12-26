import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import 'app.dart';
import 'core/diagnostics/log.dart';

void main() {
  configureGlobalErrorHandlers();
  runApp(
    ProviderScope(
      observers: [AppProviderObserver()],
      child: const BeekeepingitApp(),
    ),
  );
}

/// Minimal global error capture (MEDIUM-4): no dedicated crash-reporting
/// backend/telemetry pipeline is wired for the client yet — `NFR-OBS-1`
/// (requirements/non-functional-requirements.md) covers the *server-side*
/// OTel → Loki/Tempo/Grafana stack (docs/architecture/platform.md §…), and
/// nothing in `requirements/` defers a client-side equivalent, so rather than
/// leave framework/async errors entirely uncaptured (or half-wire a real
/// reporting SDK this task isn't scoped to add), this wires the cheapest
/// correct thing: log them through [appLog], which the released app prints to
/// the browser's console (#849).
///
/// [releaseMode] is a seam for tests — production always uses [kReleaseMode].
@visibleForTesting
void configureGlobalErrorHandlers({bool releaseMode = kReleaseMode}) {
  // In debug, chain to whatever was registered before (the framework's console
  // dump). Not in release: that dump prints the error's text (#849).
  final previousOnError = FlutterError.onError;
  FlutterError.onError = (FlutterErrorDetails details) {
    appLog(
      releaseMode
          ? 'Flutter framework error'
          : 'FlutterError: ${details.exceptionAsString()}',
      name: 'app',
      level: LogLevel.error,
      error: details.exception,
      stackTrace: details.stack,
      releaseMode: releaseMode,
    );
    if (!releaseMode) {
      (previousOnError ?? FlutterError.presentError)(details);
    }
  };

  // Uncaught errors *outside* the Flutter widget error boundary — e.g. an
  // unhandled Future rejection (the exact shape of bug HIGH-2 fixed for
  // login()) — otherwise fall through to the platform's default zone error
  // handling with no application-level visibility at all.
  PlatformDispatcher.instance.onError = (Object error, StackTrace stack) {
    appLog(
      'Uncaught async error',
      name: 'app',
      level: LogLevel.error,
      error: error,
      stackTrace: stack,
      releaseMode: releaseMode,
    );
    return true; // handled — don't crash the isolate.
  };

  if (releaseMode) {
    // The default ErrorWidget renders the raw exception/stack trace, which
    // is useful in debug but not something a beekeeper in the field should
    // ever see. A release build shows a plain, translated-later-if-needed
    // fallback instead.
    ErrorWidget.builder = (FlutterErrorDetails details) => const ColoredBox(
      color: Colors.black,
      child: Center(
        child: Padding(
          padding: EdgeInsets.all(24),
          child: Text(
            'Something went wrong.',
            style: TextStyle(color: Colors.white),
            textAlign: TextAlign.center,
          ),
        ),
      ),
    );
  }
}

/// Minimal `ProviderObserver` (MEDIUM-4): logs a provider's own
/// initialization/rebuild failures through [appLog] — the Riverpod-level
/// counterpart to [configureGlobalErrorHandlers]' Flutter/Zone-level hooks,
/// for failures Riverpod catches internally (e.g. a `FutureProvider`/
/// `AsyncNotifier.build()` throwing) that would otherwise only surface as an
/// `AsyncError` state with no separate log trail.
base class AppProviderObserver extends ProviderObserver {
  AppProviderObserver({this.releaseMode = kReleaseMode});

  final bool releaseMode;

  @override
  void providerDidFail(
    ProviderObserverContext context,
    Object error,
    StackTrace stackTrace,
  ) {
    appLog(
      // A family's arguments can hold what a user typed.
      releaseMode ? 'Provider failed' : 'Provider failed: ${context.provider}',
      name: 'app',
      level: LogLevel.error,
      error: error,
      stackTrace: stackTrace,
      releaseMode: releaseMode,
    );
  }
}
