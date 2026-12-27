import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
// The sync worker differs when this does, so it is not kept by hand.
// ignore: implementation_imports
import 'package:powersync/src/version.dart' show libraryVersion;

import '../diagnostics/log.dart';
import 'data_version_lock_stub.dart'
    if (dart.library.js_interop) 'data_version_lock_web.dart';

/// The browser's Web Locks, shared by the tabs of one origin. A closed or
/// crashed tab frees its locks.
abstract interface class DataLocks {
  /// Runs [body] while no other tab is running one.
  Future<T> withDoor<T>(Future<T> Function() body);

  /// The names of the locks held by any tab.
  Future<List<String>> held();

  /// Takes [name], shared with other tabs, until the page unloads.
  Future<void> hold(String name);

  void reload();
}

const _prefix = 'bk-data-';

/// Keeps tabs with different versions of the sync library off the same local
/// data (#1067): they cannot safely share one sync worker.
class DataVersionGate {
  DataVersionGate(
    this._locks, {
    String version = libraryVersion,
    this.retryEvery = const Duration(seconds: 1),
  }) : _own = '$_prefix$version';

  /// Null where the browser has no locks.
  final DataLocks? _locks;
  final String _own;
  final Duration retryEvery;

  /// True while another version has the data open.
  final waiting = ValueNotifier<bool>(false);

  Timer? _retry;
  var _disposed = false;

  /// Whether this page may open the local data, asked once per page. After a
  /// "no", the page reloads when the other version is gone. Without locks, or
  /// when they fail, the answer is yes.
  late final Future<bool> _entered = _enter();
  Future<bool> enter() => _entered;

  Future<bool> _enter() async {
    final locks = _locks;
    if (locks == null) return true;
    try {
      // Looking and taking in one step, so that two versions starting together
      // cannot both pass.
      final free = await locks.withDoor(() async {
        if (await _otherHeld(locks)) return false;
        await locks.hold(_own);
        return true;
      });
      if (free) return true;
    } catch (e, st) {
      appLog(
        'data version lock failed, opening without it',
        name: 'sync',
        level: LogLevel.error,
        error: e,
        stackTrace: st,
      );
      return true;
    }
    if (!_disposed) {
      waiting.value = true;
      _lookAgain(locks);
    }
    return false;
  }

  Future<bool> _otherHeld(DataLocks locks) async => (await locks.held()).any(
    (name) => name.startsWith(_prefix) && name != _own,
  );

  // Never inside the door: a waiting tab must not hold up any other.
  void _lookAgain(DataLocks locks) {
    _retry = Timer(retryEvery, () async {
      var other = false;
      try {
        other = await _otherHeld(locks);
      } catch (_) {
        // The reloaded page decides again.
      }
      if (_disposed) return;
      other ? _lookAgain(locks) : locks.reload();
    });
  }

  void dispose() {
    _disposed = true;
    _retry?.cancel();
  }
}

/// One per page, so that rebuilds of the store share one request.
final dataVersionGateProvider = Provider<DataVersionGate>((ref) {
  final gate = DataVersionGate(createDataLocks());
  ref.onDispose(gate.dispose);
  return gate;
});
