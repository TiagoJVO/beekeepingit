import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/api/api_client.dart';
import '../../core/l10n/error_messages.dart';
import '../../core/widgets/app_toast.dart';
import '../../core/widgets/field_action_button.dart';
import '../../core/widgets/revealed.dart';
import '../../l10n/gen/app_localizations.dart';
import '../../theming/brand_widgets.dart';
import 'departure.dart';
import 'organization_repository.dart';

/// The invitations waiting for the person (#506, FR-ONB-3), and nothing when
/// there is none or they cannot be asked for. A [member] goes to the
/// confirmation of the switch; on the onboarding screens nothing is left
/// behind, so the card joins at once.
class InvitationCards extends ConsumerStatefulWidget {
  const InvitationCards({required this.member, this.spacing = 16, super.key});

  final bool member;

  /// Below the cards, when there are any.
  final double spacing;

  @override
  ConsumerState<InvitationCards> createState() => _InvitationCardsState();
}

class _InvitationCardsState extends ConsumerState<InvitationCards> {
  late final AppLifecycleListener _lifecycle;
  String? _joining;
  Departure? _last;

  @override
  void initState() {
    super.initState();
    _lifecycle = AppLifecycleListener(
      onResume: () => ref.invalidate(myInvitationsProvider),
    );
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    super.dispose();
  }

  Future<void> _run(
    String id,
    Future<Departure> Function(DepartureService) ask,
  ) async {
    final l10n = AppLocalizations.of(context);
    final messenger = ScaffoldMessenger.of(context);
    final router = GoRouter.maybeOf(context);
    setState(() {
      _joining = id;
      _last = null;
    });
    final departure = await ask(ref.read(departureServiceProvider));
    if (departure.result == DepartureResult.done) {
      showAppToast(
        messenger,
        l10n.switchDone(departure.organization?.name ?? ''),
      );
      router?.go('/home');
      return;
    }
    if (!mounted) return;
    if (departure.result != DepartureResult.unconfirmed) {
      ref.invalidate(myInvitationsProvider);
    }
    setState(() {
      _joining = null;
      _last = departure;
    });
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final invitations =
        ref.watch(myInvitationsProvider).value ?? const <MyInvitation>[];
    final theme = Theme.of(context);
    final message = switch (_last?.result) {
      null || DepartureResult.done => null,
      DepartureResult.unconfirmed => l10n.joinUnconfirmed,
      DepartureResult.invitationGone => l10n.invitationGone,
      DepartureResult.changed => l10n.leaveOutcomeChanged,
      DepartureResult.notDone => switch (_last?.error) {
        ApiNetworkException() => l10n.switchOffline,
        final cause => actionErrorMessage(
          l10n,
          l10n.switchError,
          cause ?? Object(),
        ),
      },
    };
    if (invitations.isEmpty && message == null) return const SizedBox.shrink();
    return Padding(
      padding: EdgeInsets.only(bottom: widget.spacing),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 12,
        children: [
          for (final invitation in invitations)
            // Seen when it arrives, also below a focused field.
            Revealed(
              key: ValueKey('invitation-${invitation.id}'),
              text: invitation.organizationName,
              child: BrandCard(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  spacing: 12,
                  children: [
                    Text(
                      l10n.invitationCardTitle(invitation.organizationName),
                      style: theme.textTheme.titleMedium,
                    ),
                    SecondaryActionButton(
                      key: Key('invitation-button-${invitation.id}'),
                      label: widget.member
                          ? l10n.invitationCardButton
                          : l10n.invitationJoinButton(
                              invitation.organizationName,
                            ),
                      busy: _joining == invitation.id,
                      onPressed: widget.member
                          ? () => context.go(
                              '/organization/invitations/'
                              '${Uri.encodeComponent(invitation.id)}',
                            )
                          : () => _run(
                              invitation.id,
                              (service) => service.join(invitation),
                            ),
                    ),
                  ],
                ),
              ),
            ),
          if (message != null)
            Revealed(
              text: message,
              child: Semantics(
                key: const Key('invitation-message'),
                container: true,
                liveRegion: true,
                child: Text(
                  message,
                  style: theme.textTheme.bodyLarge?.copyWith(
                    color: theme.colorScheme.error,
                  ),
                ),
              ),
            ),
          if (_last?.result == DepartureResult.unconfirmed)
            SecondaryActionButton(
              key: const Key('invitation-check-again-button'),
              label: l10n.organizationWaitingCheckButton,
              busy: _joining != null,
              onPressed: () =>
                  _run('', (service) => service.recheck(null, joining: true)),
            ),
        ],
      ),
    );
  }
}
