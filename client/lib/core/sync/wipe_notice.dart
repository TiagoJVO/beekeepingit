import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../auth/auth_controller.dart';
import '../diagnostics/log.dart';
import '../storage/local_prefs.dart';
import 'local_store.dart';
import 'local_store_owner.dart' show oidcSubject;
import 'powersync_service.dart';
import 'unsent_changes.dart';

/// Unsent changes a wipe removed, to be said once (#506, D-3).
class WipeNotice {
  const WipeNotice({required this.count, this.organizationName});

  /// Null when they could not be counted: there may have been some.
  final int? count;
  final String? organizationName;
}

/// Raised by the wipes of an organization the person no longer belongs to. Kept
/// on the device until dismissed, so that a reload does not swallow it.
class WipeNoticeController extends Notifier<WipeNotice?> {
  /// The organization being left, and how many unsent changes the person
  /// confirmed losing with it.
  (String, int)? _confirmed;

  LocalPrefs get _prefs => ref.read(localPrefsProvider);

  /// Who is signed in, or null. A session can end without a sign-out, which
  /// would have forgotten the stored notice, so it is shown to its owner only.
  String? _subject;

  @override
  WipeNotice? build() {
    _subject = ref.watch(
      authControllerProvider.select((auth) => oidcSubject(auth.value?.idToken)),
    );
    try {
      final stored = _prefs.read(kRemovedChangesKey);
      if (stored == null) return null;
      final json = jsonDecode(stored) as Map<String, dynamic>;
      if (json['subject'] != _subject) return null;
      return WipeNotice(
        count: json['count'] as int?,
        organizationName: json['name'] as String?,
      );
    } on Exception {
      return null;
    }
  }

  void expectDiscard(String organizationId, int count) =>
      _confirmed = (organizationId, count);

  void forgetExpectation() => _confirmed = null;

  /// [removed] changes (null: unknown) went with the store of
  /// [organizationId]. Nothing is said of those the person confirmed losing.
  void report(String? organizationId, String? name, int? removed) {
    final confirmed = _confirmed;
    if (confirmed != null && confirmed.$1 == organizationId) {
      _confirmed = null;
      if (removed == null || removed <= confirmed.$2) return;
    }
    if (removed == 0) return;
    // Whose the wiped store was.
    final owner = _prefs.read(kLocalStoreSubjectKey) ?? _subject;
    if (owner == _subject) {
      state = WipeNotice(count: removed, organizationName: name);
    }
    _quietly(
      () => _prefs.write(
        kRemovedChangesKey,
        jsonEncode({'count': removed, 'name': name, 'subject': owner}),
      ),
    );
  }

  void dismiss() {
    state = null;
    _quietly(() => _prefs.remove(kRemovedChangesKey));
  }
}

final wipeNoticeProvider = NotifierProvider<WipeNoticeController, WipeNotice?>(
  WipeNoticeController.new,
);

/// Runs [wipe] on the organization [store] was filled for, and reports what
/// went with it. Counting never stands in the way of the wipe.
Future<void> wipeReporting({
  required LocalStoreEngine store,
  required Future<void> Function() wipe,
  required LocalPrefs prefs,
  required WipeNoticeController notice,
}) async {
  final organizationId = prefs.read(kLocalStoreOrgKey);
  final name = prefs.read(kLocalStoreOrgNameKey);
  int? removed;
  try {
    removed = (await readUnsentChanges(store)).total;
  } catch (e, st) {
    appLog(
      'unsent changes not counted before a wipe',
      name: 'sync',
      level: LogLevel.error,
      error: e,
      stackTrace: st,
    );
  }
  await wipe();
  notice.report(organizationId, name, removed);
  // A switch: the store is the cached organization's now.
  _rememberName(prefs);
}

void _rememberName(LocalPrefs prefs) => _quietly(() {
  final cached = jsonDecode(prefs.read(kOrganizationCacheKey) ?? 'null');
  final name = cached is Map ? cached['name'] : null;
  if (name is String) prefs.write(kLocalStoreOrgNameKey, name);
});

/// Storage that refuses (blocked, or full) must not turn a finished wipe into a
/// failed one, which would keep the person out.
void _quietly(void Function() write) {
  try {
    write();
  } on Object catch (e, st) {
    if (e is Error) rethrow;
    appLog(
      'the wipe notice could not be stored',
      name: 'sync',
      level: LogLevel.error,
      error: e,
      stackTrace: st,
    );
  }
}
