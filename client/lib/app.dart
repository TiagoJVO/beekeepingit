import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import 'core/l10n/locale_provider.dart';
import 'core/l10n/supported_locales.dart';
import 'core/sync/local_data_purge.dart';
import 'features/notifications/notification_check_provider.dart';
import 'l10n/gen/app_localizations.dart';
import 'routing/app_router.dart';
import 'theming/app_theme.dart';

class BeekeepingitApp extends ConsumerWidget {
  const BeekeepingitApp({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final router = ref.watch(routerProvider);
    // Starts the membership-loss local-data purge (#125) as soon as the app
    // boots — a `Provider<void>` whose only job is the `ref.listen` inside
    // it (local_data_purge.dart), independent of which screen is on top.
    ref.watch(membershipLossPurgeProvider);

    // Starts the notification engine's app-open/foreground check (#82,
    // D-24) — a `Provider<void>` whose only job is wiring the check to the
    // app's own cold start and every later foreground resume
    // (notification_check_provider.dart); the actual toast display lives in
    // `shell/app_shell.dart`, wherever a `ScaffoldMessenger` is available.
    ref.watch(notificationCheckProvider);

    // The stored preferred language (NFR-I18N-1, FR-ST-1, #340). `null` while
    // unset/loading, so MaterialApp falls back to the system locale.
    final locale = ref.watch(localeProvider);

    return MaterialApp.router(
      onGenerateTitle: (context) => AppLocalizations.of(context).appTitle,
      theme: AppTheme.light(),
      darkTheme: AppTheme.dark(),
      themeMode: ThemeMode.system,
      locale: locale,
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      // The OFFERED set — European Portuguese and British English only
      // (D-34, #656). Not `AppLocalizations.supportedLocales`, which also
      // lists the generic `en`/`pt` base ARBs that `flutter gen-l10n`
      // requires behind each region variant; offering those would let a
      // `pt-BR` device resolve to Brazilian conventions again.
      supportedLocales: kSupportedLocales,
      routerConfig: router,
    );
  }
}
