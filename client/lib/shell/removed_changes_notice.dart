import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../core/auth/auth_controller.dart';
import '../core/sync/wipe_notice.dart';
import '../core/widgets/field_action_button.dart';
import '../l10n/gen/app_localizations.dart';

/// Covers the app until the person has seen that a wipe removed changes they
/// had not sent (#506, D-3). Laid over [child], which stays as it was.
class RemovedChangesNotice extends ConsumerWidget {
  const RemovedChangesNotice({required this.child, super.key});

  final Widget child;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final notice = ref.watch(isAuthenticatedProvider)
        ? ref.watch(wipeNoticeProvider)
        : null;
    return Stack(
      fit: StackFit.expand,
      children: [
        ExcludeFocus(
          excluding: notice != null,
          child: ExcludeSemantics(excluding: notice != null, child: child),
        ),
        if (notice != null) _Notice(notice),
      ],
    );
  }
}

class _Notice extends ConsumerWidget {
  const _Notice(this.notice);

  final WipeNotice notice;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    final text = Theme.of(context).textTheme;
    final name = notice.organizationName;
    return Material(
      child: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: Focus(
              autofocus: true,
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 480),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  spacing: 16,
                  children: [
                    Semantics(
                      container: true,
                      header: true,
                      liveRegion: true,
                      child: Text(
                        name == null
                            ? l10n.removedChangesTitleNoName
                            : l10n.removedChangesTitle(name),
                        style: text.headlineSmall,
                        textAlign: TextAlign.center,
                      ),
                    ),
                    Semantics(
                      container: true,
                      child: Text(
                        switch (notice.count) {
                          final count? => l10n.removedChangesBody(count),
                          null => l10n.removedChangesBodyUnknown,
                        },
                        style: text.bodyLarge,
                        textAlign: TextAlign.center,
                      ),
                    ),
                    PrimaryActionButton(
                      key: const Key('removed-changes-ok'),
                      label: MaterialLocalizations.of(context).okButtonLabel,
                      onPressed: () =>
                          ref.read(wipeNoticeProvider.notifier).dismiss(),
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
