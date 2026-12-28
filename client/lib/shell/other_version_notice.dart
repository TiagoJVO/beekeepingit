import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../core/auth/auth_controller.dart';
import '../core/sync/data_version_lock.dart';
import '../l10n/gen/app_localizations.dart';

/// Covers the app while this tab waits for another version to be closed
/// (#1067). Laid over [child], which stays as it was.
class OtherVersionNotice extends ConsumerWidget {
  const OtherVersionNotice({required this.child, super.key});

  final Widget child;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final gate = ref.watch(dataVersionGateProvider);
    final signedIn = ref.watch(authControllerProvider).value != null;
    return ValueListenableBuilder(
      valueListenable: gate.waiting,
      child: child,
      builder: (context, waiting, child) {
        final covered = waiting && signedIn;
        return Stack(
          fit: StackFit.expand,
          children: [
            ExcludeFocus(
              excluding: covered,
              child: ExcludeSemantics(excluding: covered, child: child),
            ),
            if (covered) const _Notice(),
          ],
        );
      },
    );
  }
}

class _Notice extends StatelessWidget {
  const _Notice();

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final text = Theme.of(context).textTheme;
    return Material(
      child: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            // Focus, so that the keyboard can scroll it.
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
                        l10n.otherVersionTitle,
                        style: text.headlineSmall,
                        textAlign: TextAlign.center,
                      ),
                    ),
                    Semantics(
                      container: true,
                      child: Text(
                        l10n.otherVersionBody,
                        style: text.bodyLarge,
                        textAlign: TextAlign.center,
                      ),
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
