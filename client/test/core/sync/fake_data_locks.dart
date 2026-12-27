import 'package:beekeepingit_client/core/sync/data_version_lock.dart';

/// The Web Locks of one origin, shared by the [FakeTab]s of one browser.
class FakeOrigin {
  final held = <(FakeTab, String)>[];
  Future<void> door = Future.value();
}

class FakeTab implements DataLocks {
  FakeTab(this.origin);

  final FakeOrigin origin;
  int reloads = 0;
  bool failing = false;

  /// Closing a tab frees its locks.
  void close() => origin.held.removeWhere((lock) => lock.$1 == this);

  @override
  Future<T> withDoor<T>(Future<T> Function() body) {
    final result = origin.door.then((_) => body());
    origin.door = result.then((_) {}, onError: (_) {});
    return result;
  }

  @override
  Future<List<String>> held() async {
    await Future<void>.delayed(Duration.zero);
    if (failing) throw StateError('locks');
    return [for (final (_, name) in origin.held) name];
  }

  @override
  Future<void> hold(String name) async => origin.held.add((this, name));

  @override
  void reload() {
    reloads++;
    close();
  }
}
