import 'package:material_ui/material_ui.dart';

import '../../l10n/gen/app_localizations.dart';
import '../../theming/brand_dimens.dart';
import '../../theming/brand_icons.dart';
import '../l10n/error_messages.dart';
import 'tap_target.dart';

/// What a screen or section shows when it could not load (FR-UX-1, #1077):
/// [message], the reason when the server gave one, and "Try again".
///
/// [compact] is for a section inside a card or sheet: left-aligned, no scroll.
class LoadErrorView extends StatelessWidget {
  const LoadErrorView({
    required this.message,
    required this.onRetry,
    this.error,
    this.compact = false,
    super.key,
  });

  final String message;
  final VoidCallback onRetry;

  /// Only used for its translated reason; its own text is never shown.
  final Object? error;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final cause = error;
    var reason = cause == null ? null : serverErrorMessage(l10n, cause);
    // "Something went wrong. Try again." adds nothing above the button.
    if (reason == l10n.errorGeneric) reason = null;
    final align = compact ? TextAlign.start : TextAlign.center;
    final cross = compact
        ? CrossAxisAlignment.start
        : CrossAxisAlignment.center;

    final content = Padding(
      padding: EdgeInsets.all(compact ? 0 : 24),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: cross,
        children: [
          if (!compact) ...[
            Icon(
              BrandIcons.error,
              size: 40,
              color: theme.colorScheme.onSurfaceVariant,
            ),
            const SizedBox(height: 12),
          ],
          // The button stays outside the live region.
          Semantics(
            container: true,
            liveRegion: true,
            child: Column(
              crossAxisAlignment: cross,
              children: [
                Text(
                  message,
                  textAlign: align,
                  style: theme.textTheme.bodyLarge,
                ),
                if (reason != null) ...[
                  const SizedBox(height: 4),
                  Text(
                    reason,
                    textAlign: align,
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(height: 12),
          OutlinedButton.icon(
            key: const Key('load-error-retry'),
            // The theme's minimum width fills the row.
            style: OutlinedButton.styleFrom(
              minimumSize: const Size(
                kMinTapTarget,
                BrandDimens.heightSecondaryButton,
              ),
            ),
            onPressed: onRetry,
            icon: const Icon(Icons.refresh),
            label: Text(l10n.errorRetryAction),
          ),
        ],
      ),
    );

    if (compact) return content;
    // Centred when it fits, scrollable when it does not, like [EmptyState].
    return LayoutBuilder(
      builder: (context, constraints) {
        if (!constraints.hasBoundedHeight) return Center(child: content);
        return SingleChildScrollView(
          child: ConstrainedBox(
            constraints: BoxConstraints(minHeight: constraints.maxHeight),
            child: Center(child: content),
          ),
        );
      },
    );
  }
}
