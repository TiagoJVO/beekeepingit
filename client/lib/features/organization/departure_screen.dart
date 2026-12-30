import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/api/api_client.dart';
import '../../core/diagnostics/log.dart';
import '../../core/l10n/error_messages.dart';
import '../../core/sync/unsent_changes.dart';
import '../../core/widgets/app_toast.dart';
import '../../core/widgets/field_action_button.dart';
import '../../core/widgets/revealed.dart';
import '../../core/widgets/tap_target.dart';
import '../../l10n/gen/app_localizations.dart';
import '../../shell/sync_status.dart';
import '../../theming/brand_dimens.dart';
import '../../theming/brand_icons.dart';
import '../../theming/brand_widgets.dart';
import 'departure.dart';
import 'organization_repository.dart';

/// The one confirmation of leaving the organization and, with [invitationId],
/// of switching to another one (#506, FR-ONB-3, D-3). The last member's also
/// deletes the organization, after the export offer and a tick.
class DepartureScreen extends ConsumerStatefulWidget {
  const DepartureScreen({this.invitationId, super.key});

  final String? invitationId;

  @override
  ConsumerState<DepartureScreen> createState() => _DepartureScreenState();
}

class _DepartureScreenState extends ConsumerState<DepartureScreen> {
  /// This visit's own [leaveCheckProvider].
  final _visit = Object();

  /// The organization the box was ticked for.
  String? _tickedFor;
  bool _busy = false;
  Departure? _last;

  /// What is being left, held while the request runs: the answer changes it.
  Organization? _from;
  MyInvitation? _joining;
  LeaveOutcome? _outcome;

  Future<void> _confirm(
    Organization from,
    LeaveOutcome outcome,
    MyInvitation? invitation,
  ) async {
    final deletes = outcome == LeaveOutcome.deleteOrganization;
    // Read again: what was on the screen may be old.
    UnsentChanges? unsent;
    try {
      unsent = await ref.read(unsentChangesReaderProvider)();
    } catch (e, st) {
      appLog(
        'unsent changes not read before leaving',
        name: 'organization',
        error: e,
        stackTrace: st,
      );
    }
    if (!mounted) return;
    if (unsent == null || unsent.total > 0) {
      final discard = await showDialog<bool>(
        context: context,
        builder: (context) => _DiscardDialog(unsent: unsent, deletes: deletes),
      );
      if (!mounted) return;
      if (discard != true) {
        ref.invalidate(departureUnsentProvider);
        return;
      }
    }
    // Only now, with the question answered: the spinner is the request.
    setState(() {
      _busy = true;
      _last = null;
      _from = from;
      _joining = invitation;
      _outcome = outcome;
    });
    final service = ref.read(departureServiceProvider);
    final finish = _finisher(from, outcome);
    final discarded = unsent?.total ?? 0;
    final departure = invitation == null
        ? await service.leave(from, outcome, discarded: discarded)
        : await service.join(
            invitation,
            leaving: from,
            expected: outcome,
            discarded: discarded,
          );
    finish(departure);
  }

  Future<void> _recheck() async {
    final from = _from!;
    setState(() => _busy = true);
    final finish = _finisher(from, _outcome);
    finish(
      await ref
          .read(departureServiceProvider)
          .recheck(from, joining: _joining != null),
    );
  }

  /// What to do with the answer. Built before asking: a done departure can take
  /// the screen away first.
  void Function(Departure) _finisher(Organization from, LeaveOutcome? outcome) {
    final l10n = AppLocalizations.of(context);
    final messenger = ScaffoldMessenger.of(context);
    final router = GoRouter.maybeOf(context);
    return (departure) {
      if (departure.result == DepartureResult.done) {
        final now = departure.organization;
        showAppToast(
          messenger,
          now != null
              ? l10n.switchDone(now.name)
              : outcome == LeaveOutcome.deleteOrganization
              ? l10n.leaveDeletedDone(from.name)
              : l10n.leaveDone(from.name),
        );
        router?.go(now == null ? '/organization/new' : '/home');
        return;
      }
      if (!mounted) return;
      if (departure.result == DepartureResult.changed ||
          departure.result == DepartureResult.notDone) {
        ref.invalidate(leaveCheckProvider((from.id, _visit)));
      }
      if (departure.result == DepartureResult.invitationGone) {
        ref.invalidate(myInvitationsProvider);
      }
      setState(() {
        _busy = false;
        _tickedFor = null;
        _last = departure;
      });
    };
  }

  void _checkAgain(String organizationId) {
    ref.invalidate(leaveCheckProvider((organizationId, _visit)));
    ref.invalidate(myInvitationsProvider);
    // Another device may have left meanwhile.
    _askWhereTheyAre();
    setState(() {
      _last = null;
      _tickedFor = null;
    });
  }

  void _askWhereTheyAre() =>
      unawaited(ref.read(organizationProvider.notifier).confirm(now: true));

  Future<void> _sendNow() async {
    final l10n = AppLocalizations.of(context);
    final messenger = ScaffoldMessenger.of(context);
    try {
      await ref.read(syncNowProvider)();
      if (!mounted) return;
      showAppToast(messenger, l10n.accountSyncNowTriggered);
      ref.invalidate(departureUnsentProvider);
    } catch (e, st) {
      appLog('sync now failed', name: 'organization', error: e, stackTrace: st);
      showAppToast(messenger, l10n.accountSyncNowError);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final current = ref.watch(organizationProvider).value;
    final held = _busy || _last?.result == DepartureResult.unconfirmed;
    final organization = held ? _from : current;

    final id = widget.invitationId;
    final invitations = id == null ? null : ref.watch(myInvitationsProvider);
    final invitation = held
        ? _joining
        : invitations?.value?.where((i) => i.id == id).firstOrNull;

    // Short: the bar shrinks a long name past reading. The body names them.
    final title = id == null
        ? l10n.leaveOrganizationButton
        : l10n.organizationWaitingTitle;

    return Scaffold(
      appBar: AppBar(
        // Outside the shell, so it carries its own way back (#820).
        leading: IconButton(
          key: const Key('departure-back-button'),
          icon: const Icon(Icons.arrow_back),
          tooltip: MaterialLocalizations.of(context).backButtonTooltip,
          onPressed: () => context.go('/account'),
        ),
        title: ScreenTitle(title),
      ),
      body: Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
          constraints: const BoxConstraints(
            maxWidth: BrandDimens.maxWidthContent,
          ),
          child: SingleChildScrollView(
            padding: EdgeInsets.fromLTRB(
              24,
              24,
              24,
              BrandDimens.scrollBottomInsetOf(context),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: organization == null
                  ? const [Center(child: CircularProgressIndicator())]
                  : _content(organization, invitations, invitation),
            ),
          ),
        ),
      ),
    );
  }

  List<Widget> _content(
    Organization organization,
    AsyncValue<List<MyInvitation>>? invitations,
    MyInvitation? invitation,
  ) {
    final l10n = AppLocalizations.of(context);
    final body = Theme.of(context).textTheme.bodyLarge;
    final joining = widget.invitationId != null;

    if (_last?.result == DepartureResult.unconfirmed) {
      return _stopped(
        joining ? l10n.switchUnconfirmed : l10n.leaveUnconfirmed,
        busy: _busy,
        onCheckAgain: _recheck,
      );
    }
    if (_last?.result == DepartureResult.changed) {
      return _stopped(
        l10n.leaveOutcomeChanged,
        onCheckAgain: () => _checkAgain(organization.id),
      );
    }
    if (_last?.result == DepartureResult.invitationGone) {
      return [_announced(l10n.invitationGone)];
    }

    final asked = leaveCheckProvider((organization.id, _visit));
    // "Not found": they are no longer a member of it.
    ref.listen(asked, (_, next) {
      if (next.error case final ApiException e when e.statusCode == 404) {
        _askWhereTheyAre();
      }
    });
    final check = ref.watch(asked);
    final failure = invitations?.error ?? check.error;
    if (failure != null && !_busy) {
      return _stopped(
        failure is ApiNetworkException
            ? (joining ? l10n.switchOffline : l10n.leaveOffline)
            : actionErrorMessage(l10n, l10n.leaveCouldNotCheck, failure),
        onCheckAgain: () => _checkAgain(organization.id),
      );
    }
    final outcome = check.value;
    if (outcome == null || (joining && invitations?.value == null)) {
      return const [Center(child: CircularProgressIndicator())];
    }
    if (joining && invitation == null) {
      return [_announced(l10n.invitationGone)];
    }
    if (outcome == LeaveOutcome.handOverFirst) {
      return [
        Text(l10n.leaveHandOverFirst, style: body),
        const SizedBox(height: 24),
        PrimaryActionButton(
          key: const Key('departure-members-button'),
          label: l10n.manageMembers,
          icon: BrandIcons.member,
          onPressed: () => context.go('/organization/members'),
        ),
      ];
    }

    final deletes = outcome == LeaveOutcome.deleteOrganization;
    final unsentRead = ref.watch(departureUnsentProvider);
    final unsent = unsentRead.value ?? const UnsentChanges();
    final error = _last?.result == DepartureResult.notDone ? _last : null;
    final errorText = switch (error?.error) {
      null when error == null => null,
      ApiNetworkException() => joining ? l10n.switchOffline : l10n.leaveOffline,
      final cause => actionErrorMessage(
        l10n,
        joining ? l10n.switchError : l10n.leaveError,
        cause ?? Object(),
      ),
    };
    final name = organization.name;
    final newName = invitation?.organizationName ?? '';
    final label = switch ((joining, deletes)) {
      (false, false) => l10n.leaveConfirmButton,
      (false, true) => l10n.leaveDeleteButton,
      (true, false) => l10n.switchButton(name, newName),
      (true, true) => l10n.switchDeleteButton(name, newName),
    };

    return [
      // First: what only this device has, before anything can be tapped.
      if (unsentRead.hasError) ...[
        NotesCard(icon: BrandIcons.warning, text: l10n.leaveUnchecked),
        const SizedBox(height: 16),
      ],
      if (unsent.queued > 0) ...[
        NotesCard(
          icon: BrandIcons.warning,
          text: l10n.leaveUnsent(unsent.queued),
        ),
        const SizedBox(height: 8),
        SecondaryActionButton(
          key: const Key('departure-send-button'),
          label: l10n.accountSyncNowButton,
          icon: BrandIcons.syncing,
          onPressed: _busy ? null : _sendNow,
        ),
        const SizedBox(height: 16),
      ],
      if (unsent.refused > 0) ...[
        NotesCard(
          icon: BrandIcons.rejected,
          text: l10n.leaveRefused(unsent.refused),
        ),
        const SizedBox(height: 8),
        SecondaryActionButton(
          key: const Key('departure-fix-button'),
          label: l10n.syncNeedsFixCount(unsent.refused),
          icon: BrandIcons.rejected,
          onPressed: _busy
              ? null
              : () => context.go(_fromHere('/sync-needs-fix')),
        ),
        const SizedBox(height: 16),
      ],
      if (joining) ...[
        Text(l10n.switchBody(name, newName), style: body),
        const SizedBox(height: 12),
      ],
      if (deletes) ...[
        Semantics(
          header: true,
          child: Text(
            l10n.leaveDeletesTitle(name),
            style: Theme.of(context).textTheme.titleLarge,
          ),
        ),
        const SizedBox(height: 12),
        Text(l10n.leaveDeletesBody, style: body),
        const SizedBox(height: 12),
        Text(l10n.leaveDeletesRecords, style: body),
      ] else
        Text(l10n.leaveBody(name), style: body),
      const SizedBox(height: 12),
      Text(l10n.leaveOtherDevices, style: body),
      const SizedBox(height: 24),
      if (deletes) ...[
        SecondaryActionButton(
          key: const Key('departure-export-button'),
          label: l10n.exportTitle,
          icon: BrandIcons.exportData,
          onPressed: _busy
              ? null
              : () => context.go(_fromHere('/organization/export')),
        ),
        const SizedBox(height: 16),
        CheckboxListTile(
          key: const Key('departure-tick'),
          contentPadding: EdgeInsets.zero,
          controlAffinity: ListTileControlAffinity.leading,
          title: Text(l10n.leaveDeletesTick),
          value: _tickedFor == organization.id,
          onChanged: _busy
              ? null
              : (value) => setState(
                  () => _tickedFor = value == true ? organization.id : null,
                ),
        ),
        const SizedBox(height: 16),
      ],
      SecondaryActionButton(
        key: const Key('departure-confirm-button'),
        label: label,
        destructive: true,
        busy: _busy,
        onPressed: deletes && _tickedFor != organization.id
            ? null
            // Its future keeps a second tap out while the question is open.
            : () => _confirm(organization, outcome, invitation),
      ),
      if (errorText != null) ...[
        const SizedBox(height: 16),
        Revealed(text: errorText, child: _announced(errorText, error: true)),
      ],
    ];
  }

  /// [path], told to come back to this screen.
  String _fromHere(String path) => Uri(
    path: path,
    queryParameters: {'from': 'leave', 'invitation': ?widget.invitationId},
  ).toString();

  Widget _announced(String text, {bool error = false}) {
    final theme = Theme.of(context);
    return Semantics(
      key: const Key('departure-message'),
      container: true,
      liveRegion: true,
      child: Text(
        text,
        style: theme.textTheme.bodyLarge?.copyWith(
          color: error ? theme.colorScheme.error : null,
        ),
      ),
    );
  }

  /// A state with nothing to confirm: what happened, and asking again.
  List<Widget> _stopped(
    String text, {
    required VoidCallback onCheckAgain,
    bool busy = false,
  }) => [
    _announced(text),
    const SizedBox(height: 24),
    PrimaryActionButton(
      key: const Key('departure-check-again-button'),
      label: AppLocalizations.of(context).organizationWaitingCheckButton,
      busy: busy,
      onPressed: onCheckAgain,
    ),
  ];
}

/// The second question, when changes on this device would be lost.
class _DiscardDialog extends StatelessWidget {
  const _DiscardDialog({required this.unsent, required this.deletes});

  /// Null when they could not be counted.
  final UnsentChanges? unsent;
  final bool deletes;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final changes = unsent;
    final theme = Theme.of(context);
    ButtonStyle style([Color? color]) => TextButton.styleFrom(
      foregroundColor: color,
      minimumSize: const Size(kMinTapTarget, kMinTapTarget),
    );
    return AlertDialog(
      scrollable: true,
      icon: Icon(BrandIcons.warning, color: theme.colorScheme.error),
      title: Text(l10n.discardChangesTitle),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: 12,
        children: [
          if (changes == null)
            Text(l10n.leaveUnchecked)
          else ...[
            if (changes.queued > 0) Text(l10n.leaveUnsent(changes.queued)),
            if (changes.refused > 0) Text(l10n.leaveRefused(changes.refused)),
          ],
          // First: it is what the export offered above does not save.
          if (deletes) Text(l10n.leaveDiscardNotExported),
          Text(l10n.leaveDiscardConfirm),
        ],
      ),
      actions: [
        TextButton(
          key: const Key('departure-discard-cancel'),
          style: style(),
          onPressed: () => Navigator.of(context).pop(false),
          child: Text(l10n.leaveCancelButton),
        ),
        TextButton(
          key: const Key('departure-discard-confirm'),
          style: style(theme.colorScheme.error),
          onPressed: () => Navigator.of(context).pop(true),
          child: Text(
            deletes ? l10n.leaveDeleteDiscardButton : l10n.leaveDiscardButton,
          ),
        ),
      ],
    );
  }
}
