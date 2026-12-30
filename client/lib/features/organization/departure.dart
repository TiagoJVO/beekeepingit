/// Leaving, switching and joining an organization (#506, FR-ONB-3, D-3).
library;

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/api/api_client.dart';
import '../../core/auth/auth_controller.dart';
import '../../core/diagnostics/log.dart';
import '../../core/sync/unsent_changes.dart';
import '../../core/sync/wipe_notice.dart';
import '../../shell/sync_status.dart';
import '../sync/sync_rejected_repository.dart';
import 'organization_repository.dart';

enum DepartureResult {
  done,

  /// What leaving does, or the organization itself, is no longer what was seen.
  changed,
  invitationGone,

  /// Refused or failed, and nothing changed.
  notDone,

  /// The answer was lost and asking again failed too.
  unconfirmed,
}

class Departure {
  const Departure(this.result, {this.organization, this.error});

  final DepartureResult result;

  /// The organization the person belongs to after [DepartureResult.done].
  final Organization? organization;

  /// Why, for [DepartureResult.notDone].
  final Object? error;
}

/// The two writes, and what to believe when their answer does not arrive. The
/// device is only told it has left, or joined, on the server's word.
class DepartureService {
  DepartureService(this._ref);

  final Ref _ref;

  OrganizationRepository get _repo => _ref.read(organizationRepositoryProvider);
  OrganizationController get _controller =>
      _ref.read(organizationProvider.notifier);
  WipeNoticeController get _notice => _ref.read(wipeNoticeProvider.notifier);

  /// [discarded] is how many unsent changes the person confirmed losing.
  Future<Departure> leave(
    Organization from,
    LeaveOutcome expected, {
    required int discarded,
  }) async {
    _notice.expectDiscard(from.id, discarded);
    try {
      await _repo.leave(from.id, expected);
    } catch (e, st) {
      return _failed(e, st, from: from, joining: false);
    }
    _repo.forgetCache();
    _controller.adopt(null);
    return const Departure(DepartureResult.done);
  }

  /// Accepts [invitation]; a member says which organization they leave and what
  /// that does.
  Future<Departure> join(
    MyInvitation invitation, {
    Organization? leaving,
    LeaveOutcome? expected,
    int discarded = 0,
  }) async {
    if (leaving != null) _notice.expectDiscard(leaving.id, discarded);
    final Organization joined;
    try {
      joined = await _repo.accept(
        invitation.id,
        leaving: leaving?.id,
        expected: expected,
      );
    } catch (e, st) {
      return _failed(e, st, from: leaving, joining: true);
    }
    _controller.adopt(joined);
    return Departure(DepartureResult.done, organization: joined);
  }

  /// Asks the server where the person is now, after a write on [from] whose
  /// answer was lost. [refused] is what the write failed with.
  Future<Departure> recheck(
    Organization? from, {
    required bool joining,
    Object? refused,
  }) async {
    Organization? now;
    try {
      now = await _repo.fetchMine();
      // The cache is not the server's word.
      if (now.fromCache) return const Departure(DepartureResult.unconfirmed);
    } on ApiException catch (e) {
      if (!isNoOrganization(e)) {
        return const Departure(DepartureResult.unconfirmed);
      }
      now = null;
    } on Exception {
      return const Departure(DepartureResult.unconfirmed);
    }
    if (now?.id != from?.id) {
      _controller.adopt(now);
      if (!joining || now != null) {
        return Departure(DepartureResult.done, organization: now);
      }
    }
    _notice.forgetExpectation();
    return joining && refused is ApiException && refused.statusCode == 404
        ? const Departure(DepartureResult.invitationGone)
        : Departure(DepartureResult.notDone, error: refused);
  }

  Future<Departure> _failed(
    Object error,
    StackTrace stackTrace, {
    required Organization? from,
    required bool joining,
  }) async {
    appLog(
      joining ? 'accept failed' : 'leave failed',
      name: 'organization',
      error: error,
      stackTrace: stackTrace,
    );
    // A 404 or a server fault can follow a write that went through.
    if (error is! ApiException ||
        error.statusCode == 404 ||
        error.statusCode >= 500) {
      return recheck(from, joining: joining, refused: error);
    }
    _notice.forgetExpectation();
    if (error.statusCode == 409) {
      // Also when the server has the person in another organization.
      unawaited(_controller.confirm(now: true));
      return const Departure(DepartureResult.changed);
    }
    return Departure(DepartureResult.notDone, error: error);
  }
}

final departureServiceProvider = Provider<DepartureService>(
  DepartureService.new,
);

/// What leaving would do now. Keyed by the organization's id and by who asks, so
/// that no visit is shown the answer another one got.
final leaveCheckProvider = FutureProvider.autoDispose
    .family<LeaveOutcome, (String, Object)>(
      (ref, key) =>
          ref.watch(organizationRepositoryProvider).leaveCheck(key.$1),
      retry: (_, _) => null,
    );

/// The invitations waiting for the person's address.
final myInvitationsProvider = FutureProvider.autoDispose<List<MyInvitation>>((
  ref,
) {
  ref.watch(organizationProvider.select((answer) => answer.value?.id));
  return ref.watch(organizationRepositoryProvider).myInvitations();
}, retry: (_, _) => null);

/// What would be lost by leaving now, read again whenever syncing moves.
final departureUnsentProvider = FutureProvider.autoDispose<UnsentChanges>((
  ref,
) {
  ref.watch(syncStatusProvider);
  ref.watch(syncNeedsFixCountProvider);
  return ref.watch(unsentChangesReaderProvider)();
}, retry: (_, _) => null);

/// Another device may have left or switched: asked again when the app comes back
/// to the front, at most once a minute (`OrganizationController.confirm`).
final organizationResumeCheckProvider = Provider<void>((ref) {
  final listener = AppLifecycleListener(
    onResume: () {
      if (!ref.read(isAuthenticatedProvider)) return;
      if (ref.read(organizationProvider).value == null) return;
      unawaited(ref.read(organizationProvider.notifier).confirm());
    },
  );
  ref.onDispose(listener.dispose);
});
