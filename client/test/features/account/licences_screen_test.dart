import 'dart:io';

import 'package:beekeepingit_client/features/account/licences_screen.dart';
import 'package:beekeepingit_client/l10n/gen/app_localizations.dart';
import 'package:beekeepingit_client/theming/app_theme.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

/// #1088: the licences of the bundled typefaces are listed in the app.
class _Bundle extends CachingAssetBundle {
  bool offline = true;

  @override
  Future<ByteData> load(String key) async {
    if (offline) throw FlutterError('Unable to load asset: $key');
    return ByteData(1);
  }
}

String _text(String path) =>
    File(path).readAsStringSync().replaceAll('\r\n', '\n');

void main() {
  test('NOTICES holds the licence of every bundled typeface', () {
    final sections = {
      for (final section in _text('NOTICES').split('\n${'-' * 80}\n'))
        section.substring(0, section.indexOf('\n\n')): section.substring(
          section.indexOf('\n\n') + 2,
        ),
    };
    const files = {
      'Archivo': 'fonts/Archivo/OFL.txt',
      'Noto Emoji': 'web/font-fallback/OFL.txt',
      'Playfair Display': 'fonts/PlayfairDisplay/OFL.txt',
      'Roboto': 'fonts/Roboto/LICENSE.txt',
    };
    expect(sections.keys, unorderedEquals(files.keys));
    for (final MapEntry(key: name, value: file) in files.entries) {
      expect(sections[name]!.trim(), _text(file).trim(), reason: name);
    }
  });

  testWidgets('with no signal it says so in plain words, and tries again', (
    tester,
  ) async {
    final bundle = _Bundle();
    await tester.pumpWidget(
      DefaultAssetBundle(
        bundle: bundle,
        child: MaterialApp(
          theme: AppTheme.light(),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: const LicencesScreen(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Could not load the licences.'), findsOneWidget);
    expect(find.textContaining('asset'), findsNothing);
    expect(find.byType(LicensePage), findsNothing);

    bundle.offline = false;
    await tester.tap(find.byKey(const Key('load-error-retry')));
    // The page reads the licences itself, which never settles under test.
    await tester.pump();
    await tester.pump();

    final page = tester.widget<LicensePage>(find.byType(LicensePage));
    expect(page.applicationName, 'BeekeepingIT');
    final name = tester.widget<Text>(find.text('BeekeepingIT'));
    expect(name.style!.fontWeight, FontWeight.w700);
  });
}
