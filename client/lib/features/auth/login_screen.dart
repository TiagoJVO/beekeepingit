import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/auth/auth_controller.dart';
import '../../core/widgets/field_action_button.dart';
import '../../l10n/gen/app_localizations.dart';
import '../../theming/app_theme.dart';
import '../../theming/brand_theme.dart';
import '../../theming/brand_tokens.dart';
import '../../theming/brand_widgets.dart';

/// Login entry point: a single "sign in" action that starts the OIDC
/// Authorization Code + PKCE redirect to the identity provider (auth.md §3.2).
///
/// Styled as the prototype's plum hero (docs/design/prototype.md, and the
/// as-built docs/design/melargil-flutter-style.md): a full-bleed plum ground
/// with the brand mark, the Playfair wordmark, the tagline, and the single
/// honey sign-in action — no app chrome (this route sits outside the shell).
class LoginScreen extends ConsumerWidget {
  const LoginScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    final brand = context.brand;
    // Non-null when the last login attempt failed (e.g. OIDC discovery
    // unreachable while offline, #HIGH-2) — surfaced through
    // [loginErrorProvider] rather than an unhandled thrown Future. Tapping
    // "Sign in" again is the retry affordance: login() resets this to null
    // at the start of every attempt.
    final loginError = ref.watch(loginErrorProvider);
    // From a press until the browser has left, or could not (#1108).
    final leaving = ref.watch(leavingForProviderProvider);
    String? busyLabel(Leaving action, String label) =>
        leaving == action ? l10n.loginActionBusy(label) : null;
    return Scaffold(
      backgroundColor: brand.heroSurface,
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            // No bottom chrome band here, deliberately (#789, FR-UX-2). Two
            // independent reasons, either one sufficient.
            //
            // There is nothing to clear: this route sits outside the shell,
            // so no FAB and no bottom navigation, and it raises no toast —
            // a failed sign-in surfaces inline under the button
            // ([loginErrorProvider]), not through `ScaffoldMessenger`. It is
            // also the first screen of a cold boot, so no earlier screen's
            // bar can be re-presented over it.
            //
            // And `BrandDimens.scrollBottomInsetOf` would be the wrong call
            // even if it did. The only context this screen has to read is its
            // own `build` context, which sits ABOVE the `SafeArea` wrapping
            // this scroll view — and that `SafeArea` has already consumed the
            // window's bottom inset, so the padding would count the home
            // indicator a second time. See that helper's second precondition.
            padding: const EdgeInsets.all(32),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 360),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  // The one brand mark (#686) — the same Melargil bee the
                  // installed app shows in its title bar, from a bundled asset
                  // (no runtime image fetch, so an offline cold boot paints
                  // it). See theming/brand_widgets.dart.
                  const BrandMark(),
                  const SizedBox(height: 20),
                  Text(
                    l10n.appTitle,
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontFamily: AppTheme.displayFontFamily,
                      fontWeight: FontWeight.w600,
                      fontSize: 40,
                      color: brand.onHeroSurface,
                    ),
                  ),
                  const SizedBox(height: 28),
                  Text(
                    l10n.loginPrompt,
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontFamily: AppTheme.bodyFontFamily,
                      fontSize: 16,
                      height: 1.5,
                      color: brand.onHeroSurfaceMuted,
                    ),
                  ),
                  const SizedBox(height: 32),
                  // Large, gloves-friendly honey primary action (WCAG 2.2 AA
                  // target size) — see core/widgets/field_action_button.dart.
                  // The dark theme for the actions: they sit on the plum hero
                  // in both themes, where the light one draws the outlined
                  // actions plum on plum.
                  Theme(
                    data: _onHeroTheme(),
                    child: Column(
                      children: [
                        Semantics(
                          liveRegion: leaving == Leaving.signIn,
                          child: PrimaryActionButton(
                            key: const Key('login-button'),
                            label: l10n.loginButton,
                            semanticsLabel: busyLabel(
                              Leaving.signIn,
                              l10n.loginButton,
                            ),
                            icon: Icons.login,
                            busy: leaving == Leaving.signIn,
                            onPressed: leaving != null
                                ? null
                                : () => ref
                                      .read(authControllerProvider.notifier)
                                      .login(),
                          ),
                        ),
                        const SizedBox(height: 12),
                        // Federated sign-in (#363, FR-ONB-1). Starts the SAME OIDC
                        // Authorization Code + PKCE redirect as the primary action,
                        // adding only the `beekeepingit_idp` hint so the provider
                        // sends the user straight to Google instead of showing its
                        // own login form (auth.md §8.13). Secondary emphasis: the
                        // password path stays the primary action, and both carry the
                        // same 56px gloves-friendly target and semantics wrapper
                        // (D-18, WCAG 2.2 AA) from core/widgets/field_action_button.
                        // If this deployment has no Google source configured, the
                        // provider ignores the hint and the user simply lands on the
                        // normal login page — never a dead end.
                        Semantics(
                          liveRegion: leaving == Leaving.googleSignIn,
                          child: SecondaryActionButton(
                            key: const Key('login-google-button'),
                            label: l10n.loginWithGoogleButton,
                            semanticsLabel: busyLabel(
                              Leaving.googleSignIn,
                              l10n.loginWithGoogleButton,
                            ),
                            icon: Icons.account_circle_outlined,
                            busy: leaving == Leaving.googleSignIn,
                            onPressed: leaving != null
                                ? null
                                : () => ref
                                      .read(authControllerProvider.notifier)
                                      .login(idpHint: kIdpHintGoogle),
                          ),
                        ),
                        // The second entry point the prototype specifies ("Criar
                        // conta") — #647, FR-ONB-1/FR-UX-1. It replaces the copy
                        // that told a new user to press "Sign in", the button
                        // labelled the opposite of what they want, and then hunt
                        // for a small "Sign up." link on the provider's page.
                        //
                        // Hierarchy: "Sign in" keeps the screen's ONE honey primary
                        // action; creating an account is the rarer, one-time
                        // intent, so it is secondary — same 56px gloves-friendly
                        // target and semantics wrapper as every other action here
                        // (D-18, WCAG 2.2 AA), never a small text link. It sits
                        // after both sign-in actions so the reading (and focus)
                        // order is "sign in, two ways — or make an account".
                        //
                        // Hidden when the deployment configures no account-creation
                        // entry point: no action beats one that dead-ends.
                        if (ref.watch(registrationUrlProvider).isNotEmpty) ...[
                          const SizedBox(height: 12),
                          Semantics(
                            liveRegion: leaving == Leaving.createAccount,
                            child: SecondaryActionButton(
                              key: const Key('login-create-account-button'),
                              label: l10n.loginCreateAccountButton,
                              semanticsLabel: busyLabel(
                                Leaving.createAccount,
                                l10n.loginCreateAccountButton,
                              ),
                              icon: Icons.person_add_alt,
                              busy: leaving == Leaving.createAccount,
                              onPressed: leaving != null
                                  ? null
                                  : () => ref
                                        .read(authControllerProvider.notifier)
                                        .register(),
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                  // An offline sign-out is only half done: say so, because the
                  // user can act on it before handing the device over (#830).
                  if (ref.watch(revocationPendingProvider)) ...[
                    const SizedBox(height: 16),
                    Text(
                      key: const Key('login-revocation-pending'),
                      l10n.loginRevocationPending,
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        fontFamily: AppTheme.bodyFontFamily,
                        fontSize: 14,
                        color: brand.onHeroSurfaceMuted,
                      ),
                    ),
                  ],
                  if (loginError != null) ...[
                    const SizedBox(height: 16),
                    Text(
                      key: const Key('login-error-message'),
                      l10n.loginError,
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                        fontFamily: AppTheme.bodyFontFamily,
                        fontSize: 14,
                        color: BrandTokens.dangerDark,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// The dark theme, with the outlined border of the sign-in pages: its own
/// plum 500 is only 2.38:1 on the plum 700 hero.
ThemeData _onHeroTheme() {
  final dark = AppTheme.dark();
  return dark.copyWith(
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: dark.outlinedButtonTheme.style?.copyWith(
        side: const WidgetStatePropertyAll(
          BorderSide(color: BrandTokens.trailingMuted, width: 1.5),
        ),
      ),
    ),
  );
}
