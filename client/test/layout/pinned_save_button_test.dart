import 'package:beekeepingit_client/core/auth/auth_controller.dart';
import 'package:beekeepingit_client/core/l10n/supported_locales.dart';
import 'package:beekeepingit_client/features/account/account_screen.dart';
import 'package:beekeepingit_client/features/notifications/notification_preferences_repository.dart';
import 'package:beekeepingit_client/features/organization/organization_details_screen.dart';
import 'package:beekeepingit_client/features/organization/organization_repository.dart';
import 'package:beekeepingit_client/features/organization/organization_screen.dart';
import 'package:beekeepingit_client/features/profile/profile_repository.dart';
import 'package:beekeepingit_client/features/profile/profile_screen.dart';
import 'package:beekeepingit_client/features/settings/notification_settings_repository.dart';
import 'package:beekeepingit_client/features/settings/sync_settings_repository.dart';
import 'package:beekeepingit_client/features/sync/sync_rejected_repository.dart';
import 'package:beekeepingit_client/l10n/gen/app_localizations.dart';
import 'package:beekeepingit_client/shell/sync_status.dart';
import 'package:beekeepingit_client/theming/app_theme.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import '../support/bottom_chrome.dart';
import '../support/fake_local_prefs.dart';

/// #1042 (FR-UX-1, FR-AX-1): the save button of the profile, account and
/// organization forms stays in sight, on a small phone with the keyboard open.
const _screen = Size(360, 640);
const _keyboard = 300.0;

final _date = DateTime.utc(2026, 1, 1);

class _Profile extends ProfileController {
  _Profile(this.locale);

  final String locale;

  @override
  Future<Profile> build() async => Profile(
    id: 'u1',
    name: 'Ana',
    email: 'ana@example.com',
    locale: locale,
    profileComplete: true,
    createdAt: _date,
    updatedAt: _date,
  );
}

class _Organization extends OrganizationController {
  _Organization(this.role);

  final String role;

  @override
  Future<Organization?> build() async => Organization(
    id: 'org-1',
    name: 'Apiário',
    address: '',
    createdBy: 'u1',
    role: role,
    createdAt: _date,
    updatedAt: _date,
  );
}

Future<void> _pump(
  WidgetTester tester,
  Widget screen, {
  Locale locale = const Locale('en', 'GB'),
  double textScale = 1,
  double keyboard = _keyboard,
  String role = 'admin',
}) async {
  tester.view.physicalSize = _screen;
  tester.view.devicePixelRatio = 1;
  tester.view.viewInsets = FakeViewPadding(bottom: keyboard);
  tester.platformDispatcher.textScaleFactorTestValue = textScale;
  addTearDown(tester.view.reset);
  addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
  final prefs = FakeLocalPrefs();
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        profileProvider.overrideWith(() => _Profile(locale.toLanguageTag())),
        isAuthenticatedProvider.overrideWithValue(true),
        organizationProvider.overrideWith(() => _Organization(role)),
        syncStatusProvider.overrideWithValue(
          const SyncStatus(
            connectivity: SyncConnectivity.online,
            pendingCount: 0,
          ),
        ),
        syncNeedsFixCountProvider.overrideWith((ref) => Stream.value(0)),
        syncSettingsRepositoryProvider.overrideWithValue(
          SyncSettingsRepository(prefs: prefs),
        ),
        notificationSettingsRepositoryProvider.overrideWithValue(
          NotificationSettingsRepository(prefs: prefs),
        ),
        notificationPreferencesRepositoryProvider.overrideWithValue(
          NotificationPreferencesRepository(prefs: prefs),
        ),
      ],
      child: MaterialApp(
        theme: AppTheme.light(),
        locale: locale,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: kSupportedLocales,
        home: screen,
      ),
    ),
  );
  await tester.pumpAndSettle();
}

typedef _Form = ({Widget screen, Key save, Key lastField, String invalid});

const Map<String, _Form> _forms = {
  'profile': (
    screen: ProfileScreen(),
    save: Key('profile-save-button'),
    lastField: Key('profile-name-field'),
    invalid: '',
  ),
  'account': (
    screen: AccountScreen(),
    save: Key('account-save-button'),
    lastField: Key('account-name-field'),
    invalid: '',
  ),
  'new organization': (
    screen: OrganizationScreen(),
    save: Key('organization-save-button'),
    lastField: Key('organization-address-field'),
    invalid: 'x',
  ),
  'organization details': (
    screen: OrganizationDetailsScreen(),
    save: Key('organization-details-save-button'),
    lastField: Key('organization-details-registration-number-field'),
    invalid: 'x',
  ),
};

void main() {
  for (final MapEntry(key: name, value: form) in _forms.entries) {
    for (final locale in kSupportedLocales) {
      for (final textScale in [1.0, 2.0]) {
        testWidgets('$name, $locale at ${textScale}x: Save stays in sight', (
          tester,
        ) async {
          await _pump(
            tester,
            form.screen,
            locale: locale,
            textScale: textScale,
          );
          final field = find.byKey(form.lastField);
          await tester.ensureVisible(field);
          await tester.showKeyboard(
            find.descendant(of: field, matching: find.byType(EditableText)),
          );
          // Account shows its button from the first edit.
          await tester.enterText(field, 'Rui');
          // Over every limit, or empty: either way the field shows an error.
          tester.widget<TextFormField>(field).controller!.text =
              form.invalid * 501;
          await tester.enterText(field, form.invalid * 501);
          await tester.pumpAndSettle();

          const above = 640 - _keyboard;
          final save = tester.getRect(find.byKey(form.save));
          expect(save.top, greaterThanOrEqualTo(0));
          expect(save.bottom, lessThanOrEqualTo(above));
          expect(save.left, greaterThanOrEqualTo(0));
          expect(save.right, lessThanOrEqualTo(360));

          await tester.tap(find.byKey(form.save));
          await tester.pumpAndSettle();
          final error = find.descendant(
            of: field,
            matching: find.byWidgetPredicate(
              (w) => w is Semantics && (w.properties.liveRegion ?? false),
            ),
          );
          expect(error, findsWidgets);
          await tester.ensureVisible(error.last);
          await tester.pumpAndSettle();
          final barTop = tester.getRect(find.byKey(form.save)).top;
          expect(tester.getRect(error.last).bottom, lessThanOrEqualTo(barTop));
          expect(
            tester.getRect(error.last).top,
            greaterThanOrEqualTo(tester.getRect(find.byType(AppBar)).bottom),
          );

          await showToast(tester, message: 'Saved.');
          expect(
            toastRect(tester).overlaps(tester.getRect(find.byKey(form.save))),
            isFalse,
          );
          expect(tester.takeException(), isNull);
        });
      }
    }
  }

  testWidgets('account: no bar until something changes', (tester) async {
    await _pump(tester, const AccountScreen(), keyboard: 0);
    final save = find.byKey(const Key('account-save-button'));
    expect(save, findsNothing);

    await tester.enterText(find.byKey(const Key('account-name-field')), 'Rui');
    await tester.pumpAndSettle();
    expect(save, findsOneWidget);
  });

  testWidgets('organization details: no bar for a member', (tester) async {
    await _pump(tester, const OrganizationDetailsScreen(), role: 'user');
    expect(
      find.byKey(const Key('organization-details-save-button')),
      findsNothing,
    );
  });
}
