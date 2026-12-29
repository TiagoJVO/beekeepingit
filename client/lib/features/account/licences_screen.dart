import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/widgets/load_error_view.dart';
import '../../l10n/gen/app_localizations.dart';
import '../../theming/brand_widgets.dart';

/// The licences of what the app is built from, the typefaces of
/// `client/NOTICES` among them (#1088).
///
/// Flutter's [LicensePage] reads them from a file that is not kept for offline
/// use, and shows a raw exception when it cannot. So the file is asked for
/// here first.
class LicencesScreen extends StatefulWidget {
  const LicencesScreen({super.key});

  @override
  State<LicencesScreen> createState() => _LicencesScreenState();
}

class _LicencesScreenState extends State<LicencesScreen> {
  Future<void>? _available;

  Future<void> _check() async {
    // The name Flutter itself reads it by.
    await DefaultAssetBundle.of(context).load(kIsWeb ? 'NOTICES' : 'NOTICES.Z');
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    return FutureBuilder<void>(
      future: _available ??= _check(),
      builder: (context, snapshot) {
        final done = snapshot.connectionState == ConnectionState.done;
        if (done && !snapshot.hasError) {
          final title = theme.textTheme.headlineSmall;
          return Theme(
            // The product name has one weight wherever it is written.
            data: theme.copyWith(
              textTheme: theme.textTheme.copyWith(
                headlineSmall: title?.copyWith(fontWeight: FontWeight.w700),
              ),
            ),
            child: const LicensePage(applicationName: 'BeekeepingIT'),
          );
        }
        return Scaffold(
          appBar: AppBar(title: ScreenTitle(l10n.accountLicencesButton)),
          body: done
              ? LoadErrorView(
                  message: l10n.licencesLoadError,
                  error: snapshot.error,
                  onRetry: () => setState(() {
                    _available = _check();
                  }),
                )
              : const Center(child: CircularProgressIndicator()),
        );
      },
    );
  }
}
