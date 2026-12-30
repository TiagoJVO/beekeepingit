import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/widgets/field_action_button.dart';
import '../../l10n/gen/app_localizations.dart';
import 'invitation_cards.dart';

/// Account > Organization: the invitations received and leaving (#506,
/// FR-ONB-3, D-3).
class OrganizationDepartureSection extends StatelessWidget {
  const OrganizationDepartureSection({super.key});

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      const SizedBox(height: 16),
      const InvitationCards(member: true),
      SecondaryActionButton(
        key: const Key('account-leave-button'),
        label: AppLocalizations.of(context).leaveOrganizationButton,
        destructive: true,
        onPressed: () => context.go('/organization/leave'),
      ),
    ],
  );
}
