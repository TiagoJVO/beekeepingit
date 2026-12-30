import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import 'core/auth/auth_controller.dart';
import 'core/l10n/locale_provider.dart';
import 'core/l10n/supported_locales.dart';
import 'core/sync/local_data_purge.dart';
import 'core/sync/local_store_owner.dart';
import 'core/widgets/app_toast.dart';
import 'features/notifications/notification_check_provider.dart';
import 'features/notifications/notification_feed_provider.dart';
import 'features/notifications/notification_models.dart';
import 'features/organization/departure.dart';
import 'l10n/gen/app_localizations.dart';
import 'routing/app_router.dart';
import 'shell/link_kept_session_notice.dart';
import 'shell/other_version_notice.dart';
import 'shell/removed_changes_notice.dart';
import 'theming/app_theme.dart';
import 'theming/brand_tokens.dart';

/// The root messenger, held so that sign-out can take its toasts down.
final _messengerKeyProvider = Provider(
  (ref) => GlobalKey<ScaffoldMessengerState>(),
);

class BeekeepingitApp extends ConsumerWidget {
  const BeekeepingitApp({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final router = ref.watch(routerProvider);
    final messengerKey = ref.watch(_messengerKeyProvider);
    // A notice names one user's records and must not reach the next one, so
    // the end of a session drops those still queued or owed (#821, NFR-SEC-1).
    ref.listen(authControllerProvider, (previous, next) {
      final ended = previous?.value;
      if (ended == null || next.value != null) return;
      // First, so that nothing below can leave a toast up.
      final messenger = messengerKey.currentState;
      final unseen = [
        if (messenger != null)
          ...discardAppToasts(messenger).whereType<AppNotification>(),
        ...ref.read(notificationFeedProvider),
      ];
      ref.read(notificationFeedProvider.notifier).drain();
      // A deliberate sign-out has already removed the whole record. A session
      // that ends on its own keeps it, so that only what was never seen is
      // raised again (D-24). The tabs share it: once another person has signed
      // in, it is theirs.
      final auth = ref.read(authControllerProvider.notifier);
      if (auth.isStoredForAnother(oidcSubject(ended.idToken))) return;
      ref.read(notificationDedupStoreProvider).forget(unseen);
    });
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

    // Asks for the organization again on resume (#506).
    ref.watch(organizationResumeCheckProvider);

    // The stored preferred language (NFR-I18N-1, FR-ST-1, #340). `null` while
    // unset/loading, so MaterialApp falls back to the system locale.
    final locale = ref.watch(localeProvider);

    return MaterialApp.router(
      scaffoldMessengerKey: messengerKey,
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
      // For the screens without a header, all on this plum (sign-in, leaving,
      // crash). Without a colour, Flutter removes the page's `theme-color`.
      // A header's own wins over it.
      builder: (context, child) => AnnotatedRegion(
        value: AppTheme.statusBar(BrandTokens.plum700),
        child: OtherVersionNotice(
          child: LinkKeptSessionNotice(
            child: RemovedChangesNotice(child: child!),
          ),
        ),
      ),
    );
  }
}
