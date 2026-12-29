import 'dart:async';

import 'package:beekeepingit_client/core/auth/auth_controller.dart';
import 'package:beekeepingit_client/core/l10n/supported_locales.dart';
import 'package:beekeepingit_client/core/widgets/field_action_button.dart';
import 'package:beekeepingit_client/features/auth/login_screen.dart';
import 'package:beekeepingit_client/l10n/gen/app_localizations.dart';
import 'package:beekeepingit_client/theming/app_theme.dart';
import 'package:beekeepingit_client/theming/brand_tokens.dart';
import 'package:beekeepingit_client/theming/brand_widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openid_client/openid_client.dart';

import '../../core/auth/auth_controller_test.dart'
    show FakeAuthPlatform, fakeIssuer;
import '../../support/contrast.dart';
import '../../support/image_asset.dart';

/// [LoginScreen] rendered on its own (no router/onboarding gates) with a
/// controllable [oidcIssuerProvider] override, so a discovery/network
/// failure on tapping "Sign in" can be exercised without a real `.well-known`
/// fetch and without any other app machinery (matches
/// auth_controller_test.dart's own no-network-fixture approach).
Widget _buildLoginScreen({required List<Override> overrides}) {
  return ProviderScope(
    overrides: overrides,
    child: const MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: kSupportedLocales,
      home: LoginScreen(),
    ),
  );
}

void main() {
  testWidgets(
    'the sign-in screen shows the SAME brand mark the app icon ships — the '
    'bee, not the honeycomb glyph it used to draw (#686)',
    (tester) async {
      await tester.pumpWidget(
        _buildLoginScreen(
          overrides: [
            oidcIssuerProvider.overrideWith(
              (ref) => Future<Issuer>.error(Exception('not reached')),
            ),
          ],
        ),
      );
      await tester.pumpAndSettle();

      // The mark on this screen is the bundled copy of web/icons/Icon-512.png
      // (byte-identity pinned by test/brand_mark_asset_test.dart), so the
      // installed app's title bar and the screen under it cannot disagree.
      expect(find.byType(BrandMark), findsOneWidget);
      final image = tester.widget<Image>(
        find.descendant(
          of: find.byType(BrandMark),
          matching: find.byType(Image),
        ),
      );
      expect(assetNameOf(image), kBrandMarkAsset);
      // The pre-#686 mark: a Material honeycomb on a honey tile.
      expect(find.byIcon(Icons.hive_rounded), findsNothing);
      // Decorative-but-named: a screen reader announces the brand, from the
      // ARB files, never a literal (FR-AX-1, NFR-I18N-1).
      expect(find.bySemanticsLabel('BeekeepingIT logo'), findsOneWidget);
    },
  );

  testWidgets(
    'tapping "Sign in" while offline (discovery fails) shows an error '
    'instead of an unhandled exception',
    (tester) async {
      await tester.pumpWidget(
        _buildLoginScreen(
          overrides: [
            oidcIssuerProvider.overrideWith(
              (ref) => Future<Issuer>.error(
                Exception('discovery unreachable while offline'),
              ),
            ),
          ],
        ),
      );
      await tester.pumpAndSettle();

      // No error surfaced yet — the attempt hasn't been made.
      expect(find.byKey(const Key('login-error-message')), findsNothing);

      await tester.tap(find.byKey(const Key('login-button')));
      await tester.pumpAndSettle();

      // The discovery failure must not escape as an unhandled zone error —
      // it should be caught and surfaced as visible, actionable UI state.
      expect(tester.takeException(), isNull);
      expect(find.byKey(const Key('login-error-message')), findsOneWidget);
      // The "Sign in" button remains — tapping it again is the retry
      // affordance (login() resets the error at the start of each attempt).
      expect(find.byKey(const Key('login-button')), findsOneWidget);
    },
  );

  testWidgets('says so while a sign-out is still unconfirmed by the server, '
      'and only then (#830)', (tester) async {
    await tester.pumpWidget(_buildLoginScreen(overrides: const []));
    final notice = find.byKey(const Key('login-revocation-pending'));
    expect(notice, findsNothing);

    ProviderScope.containerOf(tester.element(find.byType(LoginScreen)))
            .read(revocationPendingProvider.notifier)
            .state =
        true;
    await tester.pump();

    expect(notice, findsOneWidget);
    expect(find.byKey(const Key('login-button')), findsOneWidget);
  });

  group('Continue with Google (#363)', () {
    testWidgets('the sign-in screen offers a federated action alongside the '
        'primary one', (tester) async {
      await tester.pumpWidget(
        _buildLoginScreen(
          overrides: [
            oidcIssuerProvider.overrideWith(
              (ref) => Future<Issuer>.error(Exception('not reached')),
            ),
          ],
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('login-button')), findsOneWidget);
      expect(find.byKey(const Key('login-google-button')), findsOneWidget);
      // AC: the label is the externalized EN string, never a literal.
      expect(find.text('Continue with Google'), findsOneWidget);
    });

    testWidgets(
      'tapping it while offline surfaces the same error affordance as '
      '"Sign in" rather than an unhandled exception',
      (tester) async {
        await tester.pumpWidget(
          _buildLoginScreen(
            overrides: [
              oidcIssuerProvider.overrideWith(
                (ref) => Future<Issuer>.error(
                  Exception('discovery unreachable while offline'),
                ),
              ),
            ],
          ),
        );
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('login-error-message')), findsNothing);

        await tester.tap(find.byKey(const Key('login-google-button')));
        await tester.pumpAndSettle();

        expect(tester.takeException(), isNull);
        expect(find.byKey(const Key('login-error-message')), findsOneWidget);
        // Both actions stay available — either one is the retry affordance.
        expect(find.byKey(const Key('login-google-button')), findsOneWidget);
        expect(find.byKey(const Key('login-button')), findsOneWidget);
      },
    );
  });

  // #647 (FR-ONB-1, FR-UX-1). The screen used to paper over the missing
  // control with instructional copy ("New here? Tap Sign in — you can create
  // your account on the next screen"), sending a new user to press the button
  // labelled the opposite of what they want and then hunt for a small link on
  // the provider's page. The prototype specifies TWO entry points.
  group('Create account (#647)', () {
    testWidgets('the sign-in screen offers a distinct create-account action, '
        'and the instructional workaround copy is gone', (tester) async {
      await tester.pumpWidget(
        _buildLoginScreen(
          overrides: [
            oidcIssuerProvider.overrideWith(
              (ref) => Future<Issuer>.error(Exception('not reached')),
            ),
          ],
        ),
      );
      await tester.pumpAndSettle();

      expect(
        find.byKey(const Key('login-create-account-button')),
        findsOneWidget,
      );
      // AC: the label is the externalized EN string, never a literal.
      expect(find.text('Create account'), findsOneWidget);
      // AC: the copy that told the user to press the wrong button is gone.
      expect(find.textContaining('New here?'), findsNothing);
      expect(find.textContaining('next screen'), findsNothing);
      // The one honey primary action on the screen is still "Sign in" —
      // the new entry point is deliberately secondary (D-18, prototype).
      expect(find.byType(PrimaryActionButton), findsOneWidget);
    });

    testWidgets(
      'tapping it while offline surfaces the same error affordance as '
      '"Sign in" rather than an unhandled exception',
      (tester) async {
        await tester.pumpWidget(
          _buildLoginScreen(
            overrides: [
              oidcIssuerProvider.overrideWith(
                (ref) => Future<Issuer>.error(
                  Exception('discovery unreachable while offline'),
                ),
              ),
            ],
          ),
        );
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('login-error-message')), findsNothing);

        await tester.tap(find.byKey(const Key('login-create-account-button')));
        await tester.pumpAndSettle();

        expect(tester.takeException(), isNull);
        expect(find.byKey(const Key('login-error-message')), findsOneWidget);
        // Every action stays available — any of them is the retry affordance.
        expect(
          find.byKey(const Key('login-create-account-button')),
          findsOneWidget,
        );
        expect(find.byKey(const Key('login-button')), findsOneWidget);
      },
    );

    testWidgets(
      'a deployment with no account-creation entry point configured offers no '
      'button rather than one that dead-ends',
      (tester) async {
        await tester.pumpWidget(
          _buildLoginScreen(
            overrides: [
              oidcIssuerProvider.overrideWith(
                (ref) => Future<Issuer>.error(Exception('not reached')),
              ),
              registrationUrlProvider.overrideWithValue(''),
            ],
          ),
        );
        await tester.pumpAndSettle();

        expect(
          find.byKey(const Key('login-create-account-button')),
          findsNothing,
        );
        // Sign-in is unaffected.
        expect(find.byKey(const Key('login-button')), findsOneWidget);
      },
    );
  });

  // A slow connection leaves the page up for a while after a press (#1108).
  group('after a press (#1108)', () {
    const keys = [
      Key('login-button'),
      Key('login-google-button'),
      Key('login-create-account-button'),
    ];

    Finder spinnerIn(Key button) => find.descendant(
      of: find.byKey(button),
      matching: find.byType(CircularProgressIndicator),
    );

    bool enabled(WidgetTester tester, Key button) => tester
        .widget<ButtonStyleButton>(
          find.descendant(
            of: find.byKey(button),
            matching: find.byWidgetPredicate((w) => w is ButtonStyleButton),
          ),
        )
        .enabled;

    for (final (pressed, label) in const [
      (Key('login-button'), 'Sign in'),
      (Key('login-google-button'), 'Continue with Google'),
      (Key('login-create-account-button'), 'Create account'),
    ]) {
      testWidgets('$label: every action is off, this one spins, and all come '
          'back when the browser cannot leave', (tester) async {
        final semantics = tester.ensureSemantics();
        final discovery = Completer<Issuer>();
        var lookups = 0;
        await tester.pumpWidget(
          _buildLoginScreen(
            overrides: [
              authControllerProvider.overrideWith(
                () => AuthController(platform: FakeAuthPlatform()),
              ),
              registrationUrlProvider.overrideWithValue(
                'https://idp.example/enroll',
              ),
              oidcIssuerProvider.overrideWith((ref) {
                lookups++;
                return discovery.future;
              }),
            ],
          ),
        );
        await tester.pump();

        await tester.tap(find.byKey(pressed));
        await tester.pump();

        for (final button in keys) {
          expect(enabled(tester, button), isFalse, reason: '$button');
          expect(
            spinnerIn(button),
            button == pressed ? findsOneWidget : findsNothing,
          );
        }
        expect(
          tester.getSemantics(find.bySemanticsLabel('$label, please wait')),
          isSemantics(isLiveRegion: true),
        );
        for (final button in keys) {
          await tester.tap(find.byKey(button), warnIfMissed: false);
        }
        await tester.pump();
        expect(lookups, 1);

        discovery.completeError(Exception('offline'));
        await tester.pump();
        await tester.pump();

        for (final button in keys) {
          expect(enabled(tester, button), isTrue, reason: '$button');
          expect(spinnerIn(button), findsNothing);
        }
        expect(find.byKey(const Key('login-error-message')), findsOneWidget);
        semantics.dispose();
      });
    }

    testWidgets('a discovery that never answers gives the buttons back with '
        'the error, and a late answer goes nowhere', (tester) async {
      final platform = FakeAuthPlatform();
      final discoveries = <Completer<Issuer>>[];
      await tester.pumpWidget(
        _buildLoginScreen(
          overrides: [
            authControllerProvider.overrideWith(
              () => AuthController(platform: platform),
            ),
            oidcIssuerProvider.overrideWith((ref) {
              discoveries.add(Completer<Issuer>());
              return discoveries.last.future;
            }),
          ],
        ),
      );
      await tester.pump();

      await tester.tap(find.byKey(const Key('login-button')));
      await tester.pump(const Duration(seconds: 20));
      await tester.pump();

      expect(enabled(tester, const Key('login-button')), isTrue);
      expect(find.byKey(const Key('login-error-message')), findsOneWidget);
      discoveries.first.complete(fakeIssuer());
      await tester.pump();
      expect(platform.assignedLocations, isEmpty);

      // The next press asks again instead of waiting for the same answer.
      discoveries.clear();
      await tester.tap(find.byKey(const Key('login-button')));
      expect(discoveries, hasLength(1));
      await tester.pump(const Duration(seconds: 20));
      await tester.pump();
      expect(enabled(tester, const Key('login-button')), isTrue);
    });

    testWidgets('the buttons stay off once the browser is leaving, and work '
        'again when the page is shown again', (tester) async {
      final platform = FakeAuthPlatform();
      await tester.pumpWidget(
        _buildLoginScreen(
          overrides: [
            authControllerProvider.overrideWith(
              () => AuthController(platform: platform),
            ),
            oidcIssuerProvider.overrideWith((ref) async => fakeIssuer()),
          ],
        ),
      );
      await tester.pump();

      await tester.tap(find.byKey(const Key('login-button')));
      await tester.pump();
      await tester.pump();

      expect(platform.assignedLocations, hasLength(1));
      expect(enabled(tester, const Key('login-button')), isFalse);

      platform.restoredPages.add(null);
      await tester.pump();
      await tester.pump();

      expect(enabled(tester, const Key('login-button')), isTrue);
    });
  });

  for (final (name, theme) in [
    ('light', AppTheme.light()),
    ('dark', AppTheme.dark()),
  ]) {
    testWidgets('the outlined actions and the error are readable on the plum '
        'hero in $name (#1076)', (tester) async {
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            oidcIssuerProvider.overrideWith(
              (ref) => Future<Issuer>.error(Exception('offline')),
            ),
            registrationUrlProvider.overrideWithValue(
              'https://example.test/up',
            ),
          ],
          child: MaterialApp(
            theme: theme,
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: kSupportedLocales,
            home: const LoginScreen(),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('login-button')));
      await tester.pumpAndSettle();

      final hero = tester
          .widget<Scaffold>(find.byType(Scaffold))
          .backgroundColor!;
      expect(hero, BrandTokens.plum700);
      for (final key in [
        'login-google-button',
        'login-create-account-button',
      ]) {
        final button = find.descendant(
          of: find.byKey(Key(key)),
          matching: find.byType(OutlinedButton),
        );
        final label = find.descendant(of: button, matching: find.byType(Text));
        expect(
          contrastRatio(textColor(tester, label), hero),
          greaterThanOrEqualTo(4.5),
          reason: '$key label',
        );
        final shape =
            tester
                    .widget<Material>(
                      find.descendant(
                        of: button,
                        matching: find.byType(Material),
                      ),
                    )
                    .shape!
                as OutlinedBorder;
        expect(
          contrastRatio(shape.side.color, hero),
          greaterThanOrEqualTo(3),
          reason: '$key border',
        );
      }
      expect(
        contrastRatio(
          textColor(tester, find.byKey(const Key('login-error-message'))),
          hero,
        ),
        greaterThanOrEqualTo(4.5),
        reason: 'error text',
      );
    });
  }
}
