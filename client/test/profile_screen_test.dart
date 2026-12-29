import 'dart:async';

import 'package:beekeepingit_client/core/api/api_client.dart';
import 'package:beekeepingit_client/core/auth/auth_controller.dart';
import 'package:beekeepingit_client/core/config/app_config.dart';
import 'package:beekeepingit_client/core/l10n/supported_locales.dart';
import 'package:beekeepingit_client/core/platform/external_link_platform.dart';
import 'package:beekeepingit_client/features/organization/organization_repository.dart';
import 'package:beekeepingit_client/features/profile/profile_repository.dart';
import 'package:beekeepingit_client/features/profile/profile_screen.dart';
import 'package:beekeepingit_client/l10n/gen/app_localizations.dart';
import 'package:beekeepingit_client/theming/brand_widgets.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import 'support/a11y_matchers.dart';
import 'support/bottom_chrome.dart';

Profile _profile({
  String name = '',
  String email = '',
  String locale = 'en',
  bool complete = false,
}) {
  return Profile(
    id: 'u1',
    name: name,
    email: email,
    locale: locale,
    profileComplete: complete,
    createdAt: DateTime.utc(2026, 1, 1),
    updatedAt: DateTime.utc(2026, 1, 1),
  );
}

/// A fake controller so tests drive [ProfileScreen] without a real
/// [ApiClient]/network call, matching widget_test.dart's
/// override-providers-not-network convention.
class _FakeProfileController extends ProfileController {
  _FakeProfileController(this._initial, {this.onUpdate});

  final Profile _initial;
  final Future<void> Function({String? name, String? email, String? locale})?
  onUpdate;

  @override
  Future<Profile> build() async => _initial;

  @override
  Future<void> submit({String? name, String? email, String? locale}) async {
    if (onUpdate != null) {
      await onUpdate!(name: name, email: email, locale: locale);
      return;
    }
    state = AsyncData(
      _profile(
        name: name ?? _initial.name,
        email: email ?? _initial.email,
        locale: locale ?? _initial.locale,
        complete: (name ?? _initial.name).isNotEmpty,
      ),
    );
  }
}

/// A controller whose [build] never resolves, so [ProfileScreen] is stuck on
/// `profileAsync`'s `loading` branch — used to verify the spinner actually
/// renders (previously unverified by any test, HIGH #3).
class _PendingProfileController extends ProfileController {
  @override
  Future<Profile> build() => Completer<Profile>().future;
}

/// Counts [build] invocations of the organization controller — a re-count is
/// the observable proof that `_save` invalidated [organizationProvider]
/// (each invalidation constructs a fresh controller and rebuilds). The
/// counter is external state because invalidation replaces the instance.
class _CountingOrganizationController extends OrganizationController {
  _CountingOrganizationController(this.counter);

  final List<int> counter;

  @override
  Future<Organization?> build() async {
    counter.add(1);
    return null;
  }
}

/// A controller whose [build] throws, so [ProfileScreen] resolves to
/// `profileAsync`'s `error` branch — used to verify that branch surfaces a
/// fixed, localized message rather than the raw exception text (HIGH #2,
/// HIGH #3).
class _ErrorProfileController extends ProfileController {
  @override
  Future<Profile> build() async {
    throw StateError("type 'Null' is not a subtype of type 'String'");
  }
}

/// Records link-outs instead of opening a browser tab. The real
/// implementation is web-only and throws on the VM, so without this seam the
/// "Manage account" affordance could not be asserted at all.
class _RecordingExternalLinkPlatform implements ExternalLinkPlatform {
  final List<String> opened = [];

  @override
  void openInNewTab(String url) => opened.add(url);
}

Widget _buildScreen(
  ProfileController controller, {
  ExternalLinkPlatform? links,
}) {
  return ProviderScope(
    overrides: [
      profileProvider.overrideWith(() => controller),
      if (links != null) externalLinkPlatformProvider.overrideWithValue(links),
    ],
    child: const MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: kSupportedLocales,
      home: ProfileScreen(),
    ),
  );
}

void main() {
  // Typing stops at the limit, but a word still being composed can run over it
  // (#1030). Set directly for that reason.
  testWidgets(
    'profile-name-field over 200 characters is not saved and says why',
    (tester) async {
      String? sent;
      final controller = _FakeProfileController(
        _profile(name: 'Ana', email: 'ana@example.com', complete: true),
        onUpdate: ({name, email, locale}) async => sent = name,
      );
      await tester.pumpWidget(_buildScreen(controller));
      await tester.pumpAndSettle();

      const field = Key('profile-name-field');
      tester.widget<TextFormField>(find.byKey(field)).controller!.text =
          '🐝' * 201;
      await tester.ensureVisible(find.byKey(const Key('profile-save-button')));
      await tester.tap(find.byKey(const Key('profile-save-button')));
      await tester.pumpAndSettle();

      expect(sent, isNull);
      expect(find.text('This text is too long.'), findsOneWidget);

      await tester.enterText(find.byKey(field), '🐝' * 200);
      await tester.pump();

      expect(find.text('This text is too long.'), findsNothing);
    },
  );

  // #629 (FR-UX-1, FR-AX-1): this form mixed the two label patterns within
  // one screen — a read-only account email already wearing its label above,
  // sandwiched between a name field and a language dropdown whose labels
  // animated into their box borders.
  group('one field-label pattern (#629, FR-UX-1)', () {
    Future<void> pumpForm(WidgetTester tester) async {
      await tester.pumpWidget(
        _buildScreen(
          _FakeProfileController(
            _profile(name: 'Ana', email: 'ana@example.com', complete: true),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    testWidgets('no field on the form paints a floating Material label', (
      tester,
    ) async {
      await pumpForm(tester);

      expectNoFloatingFieldLabels(tester, find.byType(ProfileScreen));
    });

    testWidgets('every label sits above its field, via LabeledField', (
      tester,
    ) async {
      await pumpForm(tester);

      for (final label in const [
        'Name',
        'Account email',
        'Preferred language',
      ]) {
        expect(
          find.descendant(
            of: find.byType(LabeledField),
            matching: find.text(label),
          ),
          findsOneWidget,
          reason: '"$label" must be a LabeledField label',
        );
      }
    });

    testWidgets('the fields keep the accessible name their floating labels '
        'used to give them — the registration e2e types into this very form '
        'via getByLabel("Name", exact) (FR-AX-1)', (tester) async {
      final handle = tester.ensureSemantics();
      await pumpForm(tester);

      expectFieldAccessibleName(
        tester,
        const Key('profile-name-field'),
        'Name',
      );
      expectFieldAccessibleName(
        tester,
        const Key('profile-locale-field'),
        'Preferred language',
      );
      // The read-only address opts OUT of that: it supplies its own combined
      // label, so layering the field label on top would announce it twice.
      expect(
        tester
            .getSemantics(find.byKey(const Key('profile-account-email-value')))
            .label,
        'Account email: ana@example.com',
      );
      handle.dispose();
    });
  });

  testWidgets('renders the name field and the read-only account email', (
    tester,
  ) async {
    await tester.pumpWidget(
      _buildScreen(
        _FakeProfileController(
          _profile(name: 'Ana', email: 'ana@example.com', complete: true),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('profile-name-field')), findsOneWidget);
    // The address is owned by the identity provider: shown, never editable.
    expect(find.byKey(const Key('profile-email-field')), findsNothing);
    expect(
      find.byKey(const Key('profile-account-email-value')),
      findsOneWidget,
    );
    expect(
      find.byKey(const Key('profile-manage-account-button')),
      findsOneWidget,
    );
    expect(find.text('Ana'), findsOneWidget);
    expect(find.bySemanticsLabel(RegExp('ana@example.com')), findsOneWidget);
  });

  testWidgets('the manage-account action links out to the identity provider', (
    tester,
  ) async {
    final links = _RecordingExternalLinkPlatform();
    await tester.pumpWidget(
      _buildScreen(
        _FakeProfileController(
          _profile(name: 'Ana', email: 'ana@example.com', complete: true),
        ),
        links: links,
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('profile-manage-account-button')));
    await tester.pumpAndSettle();

    // Exactly the configured provider account page (D-7: the app links out,
    // it does not own account identity) — not a hand-built URL.
    expect(links.opened, [AppConfig.oidcAccountUrl]);
  });

  testWidgets(
    'a server field error with no rendered slot still reaches the user',
    (tester) async {
      // Regression guard for `_save`'s unrendered-field filter: the email
      // field is gone, so a 422 naming `email` has no errorText slot. It must
      // surface via the snackbar rather than being silently swallowed.
      await tester.pumpWidget(
        _buildScreen(
          _FakeProfileController(
            _profile(name: 'Ana', complete: true),
            onUpdate: ({name, email, locale}) async {
              throw const ApiException(
                statusCode: 422,
                code: 'validation_failed',
                detail: 'one or more fields are invalid',
                fieldErrors: [
                  ApiFieldError(
                    field: 'email',
                    code: 'read_only',
                    message: 'email is read-only; change it at your provider',
                  ),
                ],
              );
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('profile-save-button')));
      await tester.pumpAndSettle();

      expect(
        find.text('Could not save your profile. This value is not valid.'),
        findsOneWidget,
      );
    },
  );

  testWidgets('shows onboarding intro when profile is incomplete', (
    tester,
  ) async {
    await tester.pumpWidget(_buildScreen(_FakeProfileController(_profile())));
    await tester.pumpAndSettle();

    expect(
      find.text('Tell us a bit about yourself to get started.'),
      findsOneWidget,
    );
  });

  testWidgets('validates the empty name client-side', (tester) async {
    await tester.pumpWidget(_buildScreen(_FakeProfileController(_profile())));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('profile-save-button')));
    await tester.pumpAndSettle();

    expect(find.text('Enter your name.'), findsOneWidget);
  });

  // #824: a name of characters that render as nothing is as empty as a blank one.
  testWidgets('rejects a name made only of invisible characters', (
    tester,
  ) async {
    await tester.pumpWidget(_buildScreen(_FakeProfileController(_profile())));
    await tester.pumpAndSettle();

    await tester.enterText(
      find.byKey(const Key('profile-name-field')),
      '\u200B\u202E',
    );
    await tester.tap(find.byKey(const Key('profile-save-button')));
    await tester.pumpAndSettle();

    expect(find.text('Enter your name.'), findsOneWidget);
  });

  // #649 (FR-ONB-1, FR-UX-1): a blocked save raises the required-name error,
  // and that error has to disappear the moment the field holds a valid name
  // — not survive until the next save attempt, contradicting the value the
  // user can plainly see sitting in the field.
  testWidgets('clears the name error as soon as the name becomes valid', (
    tester,
  ) async {
    await tester.pumpWidget(_buildScreen(_FakeProfileController(_profile())));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('profile-save-button')));
    await tester.pumpAndSettle();
    expect(find.text('Enter your name.'), findsOneWidget);

    await tester.enterText(
      find.byKey(const Key('profile-name-field')),
      'Beatriz',
    );
    await tester.pumpAndSettle();

    expect(find.text('Enter your name.'), findsNothing);
  });

  // #649's second criterion: a value that is still not valid (whitespace
  // only — the validator trims) keeps its error.
  testWidgets('keeps the name error while the value is still invalid', (
    tester,
  ) async {
    await tester.pumpWidget(_buildScreen(_FakeProfileController(_profile())));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('profile-save-button')));
    await tester.pumpAndSettle();
    expect(find.text('Enter your name.'), findsOneWidget);

    await tester.enterText(find.byKey(const Key('profile-name-field')), '   ');
    await tester.pumpAndSettle();

    expect(find.text('Enter your name.'), findsOneWidget);
  });

  testWidgets('the confirmation is in the language just saved', (tester) async {
    await tester.pumpWidget(
      _buildScreen(_FakeProfileController(_profile(name: 'Ana'))),
    );
    await tester.pumpAndSettle();

    final language = find.byKey(const Key('profile-locale-field'));
    await tester.ensureVisible(language);
    await tester.tap(language);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Português').last);
    await tester.pumpAndSettle();
    final save = find.byKey(const Key('profile-save-button'));
    await tester.ensureVisible(save);
    await tester.tap(save);
    await tester.pumpAndSettle();

    expect(find.text('Perfil guardado.'), findsOneWidget);
  });

  testWidgets('submits a valid name and shows success', (tester) async {
    await tester.pumpWidget(_buildScreen(_FakeProfileController(_profile())));
    await tester.pumpAndSettle();

    await tester.enterText(
      find.byKey(const Key('profile-name-field')),
      'Beatriz',
    );
    await tester.tap(find.byKey(const Key('profile-save-button')));
    await tester.pumpAndSettle();

    expect(find.text('Profile saved.'), findsOneWidget);
  });

  testWidgets(
    'a completing save re-fetches the organization state; a failed save does '
    'not (#366: the org gate must recompute once the identity row exists, so '
    'a pending invitation is claimed instead of routing to org creation)',
    (tester) async {
      final builds = <int>[];
      final controller = _FakeProfileController(_profile());
      // Unlike the other tests, this one needs the COMPLETING save path,
      // which is gated on `profileCompleteProvider` (auth-gated: false when
      // logged out) and ends in a `context.go` — so authenticate the fake
      // session and mount the screen under a minimal real GoRouter.
      final router = GoRouter(
        initialLocation: '/profile',
        routes: [
          GoRoute(path: '/profile', builder: (_, _) => const ProfileScreen()),
          // The screen's post-save hand-off target (#658, D-35: the app home
          // is /home now, not the Tasks list) — a stand-in, since this test
          // is about the org re-fetch, not about where it lands. Where it
          // lands is pinned end-to-end in app_router_test.dart.
          GoRoute(path: '/home', builder: (_, _) => const SizedBox.shrink()),
        ],
      );
      addTearDown(router.dispose);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            isAuthenticatedProvider.overrideWith((ref) => true),
            profileProvider.overrideWith(() => controller),
            organizationProvider.overrideWith(
              () => _CountingOrganizationController(builds),
            ),
          ],
          child: MaterialApp.router(
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: kSupportedLocales,
            routerConfig: router,
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Keep the provider alive so an invalidation actually rebuilds it —
      // in the app the router's own `ref.listen` plays this role.
      final container = ProviderScope.containerOf(
        tester.element(find.byType(ProfileScreen)),
      );
      final subscription = container.listen(organizationProvider, (_, _) {});
      addTearDown(subscription.close);
      await tester.pumpAndSettle();
      expect(builds.length, 1, reason: 'initial fetch only');

      // An INVALID save (client-side validation failure) must not refresh.
      await tester.tap(find.byKey(const Key('profile-save-button')));
      await tester.pumpAndSettle();
      expect(builds.length, 1, reason: 'a rejected save must not re-fetch');

      // A valid, completing save refreshes the org state exactly once.
      await tester.enterText(
        find.byKey(const Key('profile-name-field')),
        'Beatriz',
      );
      await tester.tap(find.byKey(const Key('profile-save-button')));
      await tester.pumpAndSettle();
      expect(
        builds.length,
        2,
        reason: 'a completing save re-fetches the organization state',
      );
    },
  );

  testWidgets('surfaces a mocked 422 field error from the server', (
    tester,
  ) async {
    // The semantics tree has to be alive for the announcement assertion at
    // the end — the visible-text assertion above it does not need it, but
    // the two belong in one test: they are the same server verdict, and a
    // message that is painted without being announced is exactly the #750
    // bug.
    final handle = tester.ensureSemantics();
    final controller = _FakeProfileController(
      _profile(),
      onUpdate: ({name, email, locale}) async {
        throw const ApiException(
          statusCode: 422,
          code: 'validation.failed',
          detail: 'one or more fields are invalid',
          fieldErrors: [
            ApiFieldError(
              field: 'name',
              code: 'invalid',
              message: 'name must not be empty',
            ),
          ],
        );
      },
    );
    final announced = captureAnnouncements(tester);
    await tester.pumpWidget(_buildScreen(controller));
    await tester.pumpAndSettle();

    await tester.enterText(
      find.byKey(const Key('profile-name-field')),
      'Carlos',
    );
    await tester.tap(find.byKey(const Key('profile-save-button')));
    await tester.pumpAndSettle();

    expect(find.text('This value is not valid.'), findsOneWidget);

    // Spoken once, and kept on the field's own node (#801, #802).
    expect(announced, ['Name: This value is not valid.']);
    expect(
      tester.getSemantics(find.byKey(const Key('profile-name-field'))).hint,
      'This value is not valid.',
    );
    // And it announces the MESSAGE only — not the field's name a second
    // time (#629).
    expect(
      tester.getSemantics(find.text('This value is not valid.')).label,
      'This value is not valid.',
    );
    // The other half of #750, and the reason the server message travels as
    // `forceErrorText:` rather than `InputDecoration.error:`: only
    // `forceErrorText` sets `FormFieldState._errorText`, and only that
    // drives `Semantics(validationResult:)`. Pushed in through the
    // decoration the field would stay `valid` — on web, `aria-invalid=
    // "false"` under a visibly red error, which is worse than saying
    // nothing.
    expect(
      tester
          .getSemantics(find.byKey(const Key('profile-name-field')))
          .getSemanticsData()
          .validationResult,
      SemanticsValidationResult.invalid,
    );
    handle.dispose();
  });

  // The other half of #649: a save-time verdict from the server is just as
  // stale once the user edits the value it judged, so it must go the moment
  // the field changes — the same rule apiary_form_screen.dart applies in its
  // Form.onChanged. The client can't know the new value passes, so this
  // clears on edit rather than on validity.
  testWidgets('drops a server field error once the user edits that field', (
    tester,
  ) async {
    final controller = _FakeProfileController(
      _profile(),
      onUpdate: ({name, email, locale}) async {
        throw const ApiException(
          statusCode: 422,
          code: 'validation.failed',
          detail: 'one or more fields are invalid',
          fieldErrors: [
            ApiFieldError(
              field: 'name',
              code: 'too_long',
              message: 'name must be at most 200 characters',
            ),
          ],
        );
      },
    );
    await tester.pumpWidget(_buildScreen(controller));
    await tester.pumpAndSettle();

    await tester.enterText(
      find.byKey(const Key('profile-name-field')),
      'Carlos',
    );
    await tester.tap(find.byKey(const Key('profile-save-button')));
    await tester.pumpAndSettle();
    expect(find.text('This text is too long.'), findsOneWidget);

    await tester.enterText(find.byKey(const Key('profile-name-field')), 'Ana');
    await tester.pumpAndSettle();

    expect(find.text('This text is too long.'), findsNothing);
  });

  testWidgets(
    'shows the loading spinner while the profile is still loading (HIGH #3)',
    (tester) async {
      await tester.pumpWidget(_buildScreen(_PendingProfileController()));
      // A single pump, not pumpAndSettle: the indeterminate spinner's
      // implicit animation never finishes, so pumpAndSettle would hang
      // forever (matches apiary_detail_screen_test.dart's own convention for
      // an intentionally-indefinite loading state).
      await tester.pump();

      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      expect(find.byKey(const Key('profile-name-field')), findsNothing);
    },
  );

  testWidgets('shows a fixed generic error, never the raw exception, when the '
      'profile fails to load (HIGH #2, HIGH #3)', (tester) async {
    await tester.pumpWidget(_buildScreen(_ErrorProfileController()));
    await tester.pumpAndSettle();

    expect(find.text('Could not load your profile.'), findsOneWidget);
    expect(find.textContaining('is not a subtype'), findsNothing);
    expect(find.textContaining('StateError'), findsNothing);
  });

  testWidgets(
    'shows a fixed generic error, never the raw exception, when save fails '
    'with something other than an ApiException (HIGH #2)',
    (tester) async {
      final controller = _FakeProfileController(
        _profile(),
        onUpdate: ({name, email, locale}) async {
          // A bug-shaped failure (e.g. a null-check/type error), not a
          // structured ApiException — the overly-broad `catch (e)` this
          // guards against would previously interpolate this verbatim into
          // the user-visible snackbar.
          throw Exception("type 'Null' is not a subtype of type 'String'");
        },
      );
      await tester.pumpWidget(_buildScreen(controller));
      await tester.pumpAndSettle();

      await tester.enterText(
        find.byKey(const Key('profile-name-field')),
        'Carlos',
      );
      await tester.tap(find.byKey(const Key('profile-save-button')));
      await tester.pumpAndSettle();

      expect(
        find.text('Could not save your profile. Try again.'),
        findsOneWidget,
      );
      expect(find.textContaining('is not a subtype'), findsNothing);
    },
  );

  testWidgets(
    'surfaces both a rendered (name) and an unrendered (locale) field error '
    'from a single 422 (HIGH #1, HIGH #3)',
    (tester) async {
      final controller = _FakeProfileController(
        _profile(),
        onUpdate: ({name, email, locale}) async {
          throw const ApiException(
            statusCode: 422,
            code: 'validation.failed',
            detail: 'one or more fields are invalid',
            fieldErrors: [
              ApiFieldError(
                field: 'name',
                code: 'invalid',
                message: 'name must not be empty',
              ),
              ApiFieldError(
                field: 'locale',
                code: 'unsupported',
                message: 'locale must be one of: en-GB, pt-PT',
              ),
            ],
          );
        },
      );
      await tester.pumpWidget(_buildScreen(controller));
      await tester.pumpAndSettle();

      await tester.enterText(
        find.byKey(const Key('profile-name-field')),
        'Carlos',
      );
      await tester.tap(find.byKey(const Key('profile-save-button')));
      await tester.pumpAndSettle();

      // 'name' has a dedicated field, so its error renders as that field's
      // errorText.
      expect(find.text('This value is not valid.'), findsOneWidget);
      // 'locale' has no dedicated errorText wiring on the dropdown — before
      // the fix this error was silently dropped entirely (the generic
      // snackbar was suppressed because `_fieldErrors` was non-empty). It
      // must still be visibly surfaced, via the snackbar.
      expect(
        find.text('Could not save your profile. This value is not valid.'),
        findsOneWidget,
      );
    },
  );

  group('layout at 375x812 (#630, FR-UX-1)', () {
    // The form used to hang off a plain `Center`, which splits the leftover
    // vertical space into equal bands above and below it — ~345px of dead
    // space under the header on a 375x812 phone, unlike every other list and
    // form screen in the app, which starts its content just under the header.
    testWidgets('the form starts immediately under the header', (tester) async {
      useViewport(tester);

      await tester.pumpWidget(
        _buildScreen(
          _FakeProfileController(
            _profile(name: 'Ana', email: 'ana@example.com', complete: true),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final headerBottom = tester.getRect(find.byType(AppBar)).bottom;
      final contentTop = tester.getRect(find.byType(SingleChildScrollView)).top;

      expect(
        contentTop - headerBottom,
        // Bounded at both ends: below catches the dead band, above catches
        // content rendering up over the header.
        inInclusiveRange(0.0, 1.0),
        reason:
            'the profile form must start just under the header like every '
            'other form screen; it started ${contentTop - headerBottom}px '
            'below it',
      );
    });

    // A FORWARD guard, not a reproduction: the centred layout already put
    // Save at y≈612, on screen and in the lower two thirds, so this passes
    // against the old layout too. What it protects against is the opposite
    // failure — top-aligning a short form so hard the primary action floats
    // up into the top third. The reported bug is carried entirely by the
    // "starts immediately under the header" test above.
    testWidgets('Save profile stays within comfortable thumb reach', (
      tester,
    ) async {
      useViewport(tester);

      await tester.pumpWidget(
        _buildScreen(
          _FakeProfileController(
            _profile(name: 'Ana', email: 'ana@example.com', complete: true),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expectWithinThumbReach(
        tester,
        find.byKey(const Key('profile-save-button')),
        label: 'Save profile',
      );
    });
  });

  // #789 (FR-UX-2, FR-AX-1): this form padded a flat 24 at the bottom, so the
  // "Profile saved." toast it raises landed on the Save button it was
  // reporting on — and at 200% text on a field phone the form scrolls, so the
  // button is exactly where the toast lands. Outside the shell (no bottom
  // navigation, no FAB), so the band is the toast's own height plus the
  // home-indicator inset its bar carries out here.
  group('the bottom chrome band (#789, FR-UX-2)', () {
    Future<void> pumpAtEnd(WidgetTester tester, {double textScale = 1}) async {
      useFieldPhone(tester, textScale: textScale);
      await tester.pumpWidget(
        _buildScreen(
          _FakeProfileController(
            _profile(name: 'Ana', email: 'ana@example.com', complete: true),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await scrollToEnd(tester, find.byType(SingleChildScrollView));
    }

    // 2x is where the defect actually bites, so 2x is where the assertion is
    // behavioural: at 200% this form overruns a 375x812 phone, and the toast
    // then landed on the Save button by a measured 118.
    testWidgets('a toast does not cover the Save button, at 2x text', (
      tester,
    ) async {
      await pumpAtEnd(tester, textScale: 2);

      // `profileSaveSuccess` — the copy this screen actually shows once a
      // profile edit is stored (app_en.arb).
      await showToast(tester, message: 'Profile saved.');

      expectToastClearsLastRow(
        tester,
        find.byKey(const Key('profile-save-button')),
        reason:
            'the save toast must land in the band the form reserves, not on '
            'the Save button it is reporting on',
      );
    });

    // At 1x the same form fits the viewport, so Save sits well above where any
    // bar lands and raising a toast here proves nothing — it passed against
    // the unpadded form too. The reservation is what discriminates, so that is
    // what 1x asserts: `24` before, the full band after.
    testWidgets('the form reserves the bottom chrome band under its fields', (
      tester,
    ) async {
      await pumpAtEnd(tester);

      expectReservesBottomBand(
        tester,
        lastRow: find.byKey(const Key('profile-locale-field')),
        scrollable: find.byType(SingleChildScrollView),
        reason:
            'the form must leave a toast a band of its own below its fields, '
            'not end flush against the window bottom',
      );
    });
  });
}
