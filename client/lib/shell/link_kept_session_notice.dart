import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../core/auth/auth_controller.dart';
import '../core/sync/local_store_owner.dart';
import '../core/widgets/field_action_button.dart';
import '../l10n/gen/app_localizations.dart';

/// Covers the app after an emailed link left the stored session in place
/// (#1116), so nobody takes it for the link's account. Laid over [child],
/// which stays as it was.
class LinkKeptSessionNotice extends ConsumerWidget {
  const LinkKeptSessionNotice({required this.child, super.key});

  final Widget child;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final kept = ref.watch(linkKeptSessionProvider);
    final session = ref.watch(authControllerProvider).value;
    final covered = kept && session != null;
    return Stack(
      fit: StackFit.expand,
      children: [
        ExcludeFocus(
          excluding: covered,
          child: ExcludeSemantics(excluding: covered, child: child),
        ),
        if (covered) _Notice(account: oidcAccountName(session.idToken)),
      ],
    );
  }
}

class _Notice extends ConsumerWidget {
  const _Notice({required this.account});

  final String? account;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    final text = Theme.of(context).textTheme;
    final name = account;
    return Material(
      child: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            // Focus, so that the keyboard starts here and can scroll it.
            child: Focus(
              autofocus: true,
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 480),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  spacing: 16,
                  children: [
                    // Each text a node of its own, or they are read as one.
                    Semantics(
                      container: true,
                      header: true,
                      liveRegion: true,
                      child: Text(
                        name == null
                            ? l10n.linkKeptSessionTitleNoName
                            : l10n.linkKeptSessionTitle(name),
                        style: text.headlineSmall,
                        textAlign: TextAlign.center,
                      ),
                    ),
                    Semantics(
                      container: true,
                      child: Text(
                        l10n.linkKeptSessionBody,
                        style: text.bodyLarge,
                        textAlign: TextAlign.center,
                      ),
                    ),
                    Semantics(
                      container: true,
                      child: Text(
                        l10n.linkKeptSessionUnsent,
                        style: text.bodyLarge,
                        textAlign: TextAlign.center,
                      ),
                    ),
                    PrimaryActionButton(
                      label: l10n.linkKeptSessionContinue,
                      onPressed: () =>
                          ref.read(linkKeptSessionProvider.notifier).state =
                              false,
                    ),
                    SecondaryActionButton(
                      label: l10n.logout,
                      destructive: true,
                      onPressed: () =>
                          ref.read(authControllerProvider.notifier).logout(),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
