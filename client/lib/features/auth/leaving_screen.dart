import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/auth/auth_controller.dart';
import '../../l10n/gen/app_localizations.dart';
import '../../theming/app_theme.dart';
import '../../theming/brand_theme.dart';
import '../../theming/brand_widgets.dart';

/// Shown instead of every other screen while the browser is on its way to the
/// provider, and while the code it came back with is exchanged (#1105, #1106). It reads no session and no stored data: a sign-out
/// clears both behind it.
class LeavingScreen extends ConsumerStatefulWidget {
  const LeavingScreen({super.key});

  @override
  ConsumerState<LeavingScreen> createState() => _LeavingScreenState();
}

class _LeavingScreenState extends ConsumerState<LeavingScreen> {
  /// Kept, so the words do not change while the screen animates away.
  Leaving? _why;

  @override
  void initState() {
    super.initState();
    // A toast of the screen left behind could name the person's records.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) ScaffoldMessenger.of(context).clearSnackBars();
    });
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final brand = context.brand;
    _why = ref.watch(leavingForProviderProvider) ?? _why;
    final message = _why == Leaving.signingOut
        ? l10n.leavingSigningOut
        : l10n.leavingSigningIn;
    return Scaffold(
      backgroundColor: brand.heroSurface,
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(32),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 280),
                  child: const ProductLogo(),
                ),
                const SizedBox(height: 32),
                CircularProgressIndicator(color: brand.onHeroSurface),
                const SizedBox(height: 16),
                Semantics(
                  liveRegion: true,
                  child: Text(
                    message,
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontFamily: AppTheme.bodyFontFamily,
                      fontSize: 16,
                      color: brand.onHeroSurface,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
