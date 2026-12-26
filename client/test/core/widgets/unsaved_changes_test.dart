import 'package:beekeepingit_client/core/l10n/supported_locales.dart';
import 'package:beekeepingit_client/core/widgets/unsaved_changes.dart';
import 'package:beekeepingit_client/l10n/gen/app_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import '../../support/a11y_matchers.dart';

// Prompting on the way out of a form is in routing/form_exit_guard_test.dart.
void main() {
  group('DiscardChangesDialog (#345, D-18)', () {
    testWidgets('renders localized EN strings with 44x44 tap targets', (
      tester,
    ) async {
      await tester.pumpWidget(
        const ProviderScope(
          child: MaterialApp(
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: kSupportedLocales,
            home: Scaffold(body: DiscardChangesDialog()),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('discard-changes-dialog')), findsOneWidget);
      expect(find.text('Discard changes?'), findsOneWidget);
      expect(
        find.text(
          'You have unsaved changes. If you leave now, they will be lost.',
        ),
        findsOneWidget,
      );
      expect(find.text('Keep editing'), findsOneWidget);
      expect(find.text('Discard'), findsOneWidget);

      expectMinTapTarget(
        tester,
        find.byKey(const Key('discard-changes-cancel')),
      );
      expectMinTapTarget(
        tester,
        find.byKey(const Key('discard-changes-confirm')),
      );
    });

    testWidgets('renders localized PT strings', (tester) async {
      await tester.pumpWidget(
        const ProviderScope(
          child: MaterialApp(
            locale: Locale('pt'),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: kSupportedLocales,
            home: Scaffold(body: DiscardChangesDialog()),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Descartar alterações?'), findsOneWidget);
      expect(find.text('Descartar'), findsOneWidget);
      expect(find.text('Continuar a editar'), findsOneWidget);
    });
  });
}
