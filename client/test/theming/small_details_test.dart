import 'package:beekeepingit_client/app.dart';
import 'package:beekeepingit_client/core/auth/auth_controller.dart';
import 'package:beekeepingit_client/core/widgets/field_action_button.dart';
import 'package:beekeepingit_client/features/auth/login_screen.dart';
import 'package:beekeepingit_client/theming/app_theme.dart';
import 'package:beekeepingit_client/theming/brand_dimens.dart';
import 'package:beekeepingit_client/theming/brand_tokens.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

/// #1088 (FR-UX-1, D-18): the small measures of the brand guide.
void main() {
  // Flutter's own default has no colour, and then the browser's is removed.
  testWidgets('a screen without a header keeps the plum status bar', (
    tester,
  ) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [isAuthenticatedProvider.overrideWithValue(false)],
        child: const BeekeepingitApp(),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byType(LoginScreen), findsOneWidget);
    expect(SystemChrome.latestStyle?.statusBarColor, BrandTokens.plum700);
  });

  for (final (name, theme, header) in [
    ('light', AppTheme.light(), BrandTokens.plum700),
    ('dark', AppTheme.dark(), BrandTokens.plum800),
  ]) {
    group(name, () {
      test('dialogs, pickers and sheets have the large card corners', () {
        const card = RoundedRectangleBorder(
          borderRadius: BrandDimens.borderCardLarge,
        );
        expect(theme.dialogTheme.shape, card);
        expect(theme.datePickerTheme.shape, card);
        expect(theme.timePickerTheme.shape, card);
        expect(
          theme.bottomSheetTheme.shape,
          const RoundedRectangleBorder(
            borderRadius: BorderRadius.vertical(
              top: Radius.circular(BrandDimens.radiusCardLarge),
            ),
          ),
        );
      });

      test('the status bar takes the colour of the header', () {
        expect(
          theme.appBarTheme.systemOverlayStyle,
          SystemUiOverlayStyle(
            statusBarColor: header,
            statusBarIconBrightness: Brightness.light,
            statusBarBrightness: Brightness.dark,
          ),
        );
      });

      testWidgets('the header keeps its colour when scrolled under', (
        tester,
      ) async {
        await tester.pumpWidget(
          MaterialApp(
            theme: theme,
            home: Scaffold(
              appBar: AppBar(),
              body: ListView(children: const [SizedBox(height: 2000)]),
            ),
          ),
        );
        await tester.drag(find.byType(ListView), const Offset(0, -500));
        await tester.pumpAndSettle();

        final bar = tester.widget<Material>(
          find
              .descendant(
                of: find.byType(AppBar),
                matching: find.byType(Material),
              )
              .first,
        );
        expect(bar.color, header);
        expect(bar.elevation, 0);
        expect(bar.surfaceTintColor, Colors.transparent);
      });

      testWidgets('buttons have the brand heights', (tester) async {
        await tester.pumpWidget(
          MaterialApp(
            theme: theme,
            home: Scaffold(
              body: Column(
                children: [
                  PrimaryActionButton(label: 'one', onPressed: () {}),
                  SecondaryActionButton(label: 'two', onPressed: () {}),
                ],
              ),
            ),
          ),
        );
        expect(
          tester.getSize(find.byType(FilledButton)).height,
          BrandDimens.heightPrimaryButton,
        );
        expect(
          tester.getSize(find.byType(OutlinedButton)).height,
          BrandDimens.heightSecondaryButton,
        );
      });
    });
  }
}
