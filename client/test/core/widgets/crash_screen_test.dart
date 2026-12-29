import 'package:beekeepingit_client/core/widgets/crash_screen.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

/// The crash screen stands in for whatever widget failed (#1079), so it is
/// tested bare: no app, theme, localizations or media query around it.
void main() {
  Widget boxed(Widget child) => Directionality(
    textDirection: TextDirection.ltr,
    child: Align(alignment: Alignment.topLeft, child: child),
  );

  testWidgets('shows the brand and the message with nothing above it', (
    tester,
  ) async {
    await tester.pumpWidget(const CrashScreen());

    expect(tester.takeException(), isNull);
    expect(find.text('Something went wrong.'), findsOneWidget);
    expect(
      tester.widget<Image>(find.byType(Image)).semanticLabel,
      'BeekeepingIT by Melargil',
    );
  });

  for (final (name, child) in <(String, Widget)>[
    (
      'a 48 px row',
      const SizedBox(height: 48, child: Row(children: [CrashScreen()])),
    ),
    ('IntrinsicHeight', const IntrinsicHeight(child: CrashScreen())),
    ('unbounded space', const UnconstrainedBox(child: CrashScreen())),
    ('a tiny box', const SizedBox(width: 10, height: 10, child: CrashScreen())),
  ]) {
    testWidgets('survives $name', (tester) async {
      await tester.pumpWidget(boxed(child));

      expect(tester.takeException(), isNull);
      expect(find.text('Something went wrong.'), findsOneWidget);
    });
  }

  for (final (locale, message) in <(Locale, String)>[
    (const Locale('en', 'GB'), 'Something went wrong.'),
    (const Locale('pt', 'PT'), 'Ocorreu um erro.'),
    (const Locale('pt', 'BR'), 'Ocorreu um erro.'),
    (const Locale('fr', 'FR'), 'Something went wrong.'),
  ]) {
    testWidgets('speaks ${locale.toLanguageTag()} from the device', (
      tester,
    ) async {
      tester.platformDispatcher.localeTestValue = locale;
      addTearDown(tester.platformDispatcher.clearLocaleTestValue);
      await tester.pumpWidget(const CrashScreen());

      expect(find.text(message), findsOneWidget);
    });
  }
}
