import 'package:beekeepingit_client/core/storage/local_prefs.dart';

/// An in-memory [LocalPrefs].
class FakeLocalPrefs implements LocalPrefs {
  final Map<String, String> _store = {};

  @override
  String? read(String key) => _store[key];

  @override
  void write(String key, String value) => _store[key] = value;

  @override
  void remove(String key) => _store.remove(key);
}
