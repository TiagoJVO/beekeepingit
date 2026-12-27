import 'dart:async';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';

import 'package:web/web.dart' as web;

import '../config/app_config.dart';
import 'auth_platform.dart';

/// Web implementation of [AuthPlatform] over `package:web`.
AuthPlatform makeAuthPlatform() => _WebAuthPlatform();

class _WebAuthPlatform implements AuthPlatform {
  @override
  String get redirectUri => AppConfig.oidcRedirectUri.isNotEmpty
      ? AppConfig.oidcRedirectUri
      : web.window.location.origin;

  @override
  Uri get currentUri => Uri.parse(web.window.location.href);

  @override
  void assignLocation(String url) => web.window.location.assign(url);

  @override
  void replaceLocation(Uri uri) => web.window.history.replaceState(
    // The router's own state, which this entry may already hold.
    web.window.history.state,
    '',
    uri.toString(),
  );

  @override
  String? readSession(String key) => web.window.sessionStorage.getItem(key);

  @override
  void writeSession(String key, String value) =>
      web.window.sessionStorage.setItem(key, value);

  @override
  void removeSession(String key) => web.window.sessionStorage.removeItem(key);

  @override
  String? readLocal(String key) => web.window.localStorage.getItem(key);

  @override
  void writeLocal(String key, String value) =>
      web.window.localStorage.setItem(key, value);

  @override
  void removeLocal(String key) => web.window.localStorage.removeItem(key);

  @override
  Stream<void> get storageChanges =>
      web.EventStreamProviders.storageEvent.forTarget(web.window).map((_) {});

  @override
  Stream<void> get pageRestored => web.EventStreamProviders.pageShowEvent
      .forTarget(web.window)
      .where((event) => (event as web.PageTransitionEvent).persisted)
      .map((_) {});

  @override
  Future<T> withLock<T>(
    String name,
    Duration wait,
    Future<T> Function() body,
  ) async {
    if (!(web.window.navigator as JSObject).has('locks')) return body();
    final result = Completer<T>();
    result.future.ignore();
    // Aborting takes the request out of the queue; it does nothing once the
    // lock is granted.
    final abort = web.AbortController();
    final deadline = Timer(wait, () => abort.abort());

    Future<void> run() async {
      try {
        result.complete(await body());
      } catch (e, st) {
        result.completeError(e, st);
      }
    }

    // The browser calls back outside Dart's zone, where an uncaught error would
    // be printed with its text (#849).
    final zone = Zone.current;

    try {
      await web.window.navigator.locks
          .request(
            name,
            web.LockOptions(signal: abort.signal),
            ((web.Lock? _) {
              JSPromise? held;
              zone.runGuarded(() {
                deadline.cancel();
                held = run().toJS;
              });
              return held;
            }).toJS,
          )
          .toDart;
      // Only if the callback threw before it could run [body].
      if (!result.isCompleted) {
        throw TimeoutException('lock "$name" not used', wait);
      }
    } catch (_) {
      // What the browser throws is a JS object, not a Dart type.
      if (!result.isCompleted) {
        throw TimeoutException('lock "$name" not granted', wait);
      }
    } finally {
      deadline.cancel();
    }
    return result.future;
  }
}
