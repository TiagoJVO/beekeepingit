import 'package:material_ui/material_ui.dart';

import '../../l10n/gen/app_localizations.dart';
import '../../theming/app_theme.dart';
import '../../theming/brand_tokens.dart';
import '../../theming/brand_widgets.dart';
import '../l10n/supported_locales.dart';

/// What a released app shows in place of a widget that failed (#1079).
///
/// It can replace any widget, so it leans on nothing above it (no
/// Directionality, Localizations, Theme or MediaQuery) and fits any box:
/// tiny, unbounded or asked for its intrinsic size.
class CrashScreen extends StatelessWidget {
  const CrashScreen({super.key});

  static const double _logoWidth = 232;

  @override
  Widget build(BuildContext context) {
    final locale =
        Localizations.maybeLocaleOf(context) ??
        WidgetsBinding.instance.platformDispatcher.locale;
    final l10n = lookupAppLocalizations(
      supportedLocaleFor(locale.toLanguageTag()) ?? kDefaultLocale,
    );
    const style = TextStyle(
      fontFamily: AppTheme.bodyFontFamily,
      fontSize: 16,
      color: BrandTokens.paper,
      decoration: TextDecoration.none,
    );
    return Directionality(
      textDirection: TextDirection.ltr,
      child: ColoredBox(
        color: BrandTokens.plum700,
        child: Center(
          child: FittedBox(
            fit: BoxFit.scaleDown,
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: SizedBox(
                width: _logoWidth,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Image.asset(
                      kProductLogoAsset,
                      width: _logoWidth,
                      height: _logoWidth / kProductLogoAspectRatio,
                      semanticLabel: l10n.brandLogoLabel,
                      errorBuilder: (context, error, stack) => Text(
                        l10n.brandLogoLabel,
                        textAlign: TextAlign.center,
                        style: style,
                      ),
                    ),
                    const SizedBox(height: 24),
                    Text(
                      l10n.crashMessage,
                      textAlign: TextAlign.center,
                      style: style,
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
