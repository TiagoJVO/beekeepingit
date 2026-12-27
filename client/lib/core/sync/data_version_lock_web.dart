import 'dart:async';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';

import 'package:web/web.dart' as web;

import '../auth/auth_platform.dart';
import 'data_version_lock.dart';

DataLocks? createDataLocks() =>
    (web.window.navigator as JSObject).has('locks') ? _WebDataLocks() : null;

class _WebDataLocks implements DataLocks {
  @override
  Future<T> withDoor<T>(Future<T> Function() body) => createAuthPlatform()
      .withLock('bk-door', const Duration(seconds: 10), body);

  @override
  Future<List<String>> held() async {
    final state = await web.window.navigator.locks.query().toDart;
    return [for (final lock in state.held.toDart) lock.name];
  }

  @override
  Future<void> hold(String name) {
    final granted = Completer<void>();
    web.window.navigator.locks
        .request(
          name,
          web.LockOptions(mode: 'shared'),
          ((web.Lock? _) {
            granted.complete();
            // Never settles: the browser frees the lock when the page unloads.
            return Completer<void>().future.toJS;
          }).toJS,
        )
        .toDart
        .then(
          (_) {},
          onError: (Object _) {
            if (!granted.isCompleted) {
              granted.completeError(StateError('lock "$name" not granted'));
            }
          },
        );
    return granted.future;
  }

  @override
  void reload() => web.window.location.reload();
}
