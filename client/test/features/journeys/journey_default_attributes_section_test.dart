import 'package:beekeepingit_client/core/l10n/supported_locales.dart';
import 'package:beekeepingit_client/features/activities/activity_types.dart';
import 'package:beekeepingit_client/features/journeys/journey_default_attributes_section.dart';
import 'package:beekeepingit_client/l10n/gen/app_localizations.dart';
import 'package:beekeepingit_client/theming/brand_widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import '../../support/a11y_matchers.dart';
import '../../support/reveal_order_matchers.dart';

/// The controlled vocabularies render in the ACTIVE language while the value
/// the section builds stays the stored/wire string (#625, NFR-I18N-1,
/// FR-AC-1, D-19).
void main() {
  // Wrapped in a StatefulBuilder so `onChanged` actually rebuilds the
  // section — mirrors journey_form_screen.dart's own `onChanged: () =>
  // setState(() {})` (this widget is Stateless; without a rebuild trigger
  // here, selecting a dropdown option would never reveal a conditional
  // field like `journey-default-disease-field` in a test).
  Widget host({
    required String type,
    required JourneyDefaultAttributesController controller,
    required Locale locale,
  }) => MaterialApp(
    locale: locale,
    localizationsDelegates: AppLocalizations.localizationsDelegates,
    supportedLocales: kSupportedLocales,
    home: Scaffold(
      body: SingleChildScrollView(
        child: StatefulBuilder(
          builder: (context, setState) => JourneyDefaultAttributesSection(
            type: type,
            controller: controller,
            onChanged: () => setState(() {}),
          ),
        ),
      ),
    ),
  );

  // #629 (FR-UX-1, FR-AX-1): this section renders INSIDE the journey form,
  // whose own fields already wear their labels above — so its floating
  // labels were a mixed pattern within one screen.
  group('one field-label pattern (#629, FR-UX-1)', () {
    for (final entry in const {
      activityTypeTreatment: [
        'journey-default-treatment-context-field',
        'journey-default-treatment-type-field',
      ],
      activityTypeFeeding: ['journey-default-feed-type-field'],
      activityTypeHarvest: ['journey-default-lot-batch-field'],
    }.entries) {
      testWidgets('no ${entry.key} default paints a floating Material label', (
        tester,
      ) async {
        final controller = JourneyDefaultAttributesController();
        addTearDown(controller.dispose);
        final handle = tester.ensureSemantics();
        await tester.pumpWidget(
          host(
            type: entry.key,
            controller: controller,
            locale: const Locale('en'),
          ),
        );

        expectNoFloatingFieldLabels(
          tester,
          find.byType(JourneyDefaultAttributesSection),
        );
        // Each label above its field, and still the field's own accessible
        // name (FR-AX-1).
        for (final key in entry.value) {
          expect(
            find.ancestor(
              of: find.byKey(Key(key)),
              matching: find.byType(LabeledField),
            ),
            findsOneWidget,
            reason: '$key must sit under a LabeledField',
          );
          expect(
            tester.getSemantics(find.byKey(Key(key))).label.trim(),
            isNotEmpty,
            reason: '$key lost its accessible name',
          );
        }
        handle.dispose();
      });
    }
  });

  group('the revealed disease default sits directly under its trigger, not '
      'after treatment-type (#637 twin site)', () {
    for (final locale in const [Locale('en'), Locale('pt')]) {
      testWidgets('locale: ${locale.languageCode}', (tester) async {
        final controller = JourneyDefaultAttributesController();
        addTearDown(controller.dispose);
        await tester.pumpWidget(
          host(
            type: activityTypeTreatment,
            controller: controller,
            locale: locale,
          ),
        );

        expect(
          find.byKey(const Key('journey-default-disease-field')),
          findsNothing,
        );

        await tester.tap(
          find.byKey(const Key('journey-default-treatment-context-field')),
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find
              .text(
                locale.languageCode == 'pt'
                    ? 'Doença/condição específica'
                    : 'Specific disease/condition',
              )
              .last,
        );
        await tester.pumpAndSettle();

        expectRevealedDirectlyBelow(
          tester,
          revealed: find.byKey(const Key('journey-default-disease-field')),
          trigger: find.byKey(
            const Key('journey-default-treatment-context-field'),
          ),
          notBetween: [
            find.byKey(const Key('journey-default-treatment-type-field')),
          ],
          reason:
              'the journey default disease field must render directly '
              'below the treatment-context dropdown that reveals it, not '
              'below treatment-type (#637 twin site) — locale '
              '${locale.languageCode}',
        );
      });
    }
  });

  testWidgets('English renders English treatment-product options (#625)', (
    tester,
  ) async {
    final controller = JourneyDefaultAttributesController();
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      host(
        type: activityTypeTreatment,
        controller: controller,
        locale: const Locale('en'),
      ),
    );

    await tester.tap(
      find.byKey(const Key('journey-default-treatment-type-field')),
    );
    await tester.pumpAndSettle();

    expect(find.text('Oxalic acid').last, findsOneWidget);
    expect(find.text('Thymol').last, findsOneWidget);
    expect(find.text('Ácido oxálico'), findsNothing);
    expect(find.text('Timol'), findsNothing);
  });

  testWidgets('Portuguese still renders the Portuguese options (#625)', (
    tester,
  ) async {
    final controller = JourneyDefaultAttributesController();
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      host(
        type: activityTypeTreatment,
        controller: controller,
        locale: const Locale('pt'),
      ),
    );

    await tester.tap(
      find.byKey(const Key('journey-default-treatment-type-field')),
    );
    await tester.pumpAndSettle();

    expect(find.text('Ácido oxálico').last, findsOneWidget);
    expect(find.text('Timol').last, findsOneWidget);
    expect(find.text('Oxalic acid'), findsNothing);
  });

  testWidgets(
    'picking an English label stores the Portuguese wire value (#625)',
    (tester) async {
      final controller = JourneyDefaultAttributesController();
      addTearDown(controller.dispose);
      await tester.pumpWidget(
        host(
          type: activityTypeFeeding,
          controller: controller,
          locale: const Locale('en'),
        ),
      );

      await tester.tap(
        find.byKey(const Key('journey-default-feed-type-field')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('1:1 syrup').last);
      await tester.pumpAndSettle();

      expect(controller.feedType, 'Xarope 1:1');
      expect(controller.build(activityTypeFeeding), {
        'feed_type': 'Xarope 1:1',
      });
    },
  );

  group('a disease does not outlive the context that asked for it (#780)', () {
    Future<void> pick(WidgetTester tester, String field, String option) async {
      await tester.tap(find.byKey(Key(field)));
      await tester.pumpAndSettle();
      await tester.tap(find.text(option).last);
      await tester.pumpAndSettle();
    }

    Future<void> pickContext(WidgetTester tester, String option) =>
        pick(tester, 'journey-default-treatment-context-field', option);

    Future<JourneyDefaultAttributesController> pumpTreatment(
      WidgetTester tester, {
      Map<String, dynamic> stored = const {},
    }) async {
      final controller = JourneyDefaultAttributesController()
        ..populate(activityTypeTreatment, stored);
      addTearDown(controller.dispose);
      await tester.pumpWidget(
        host(
          type: activityTypeTreatment,
          controller: controller,
          locale: const Locale('en'),
        ),
      );
      return controller;
    }

    testWidgets('switching to general drops it, and switching back shows an '
        'empty field', (tester) async {
      final controller = await pumpTreatment(tester);
      await pickContext(tester, 'Specific disease/condition');
      await pick(tester, 'journey-default-disease-field', 'Varroosis');

      await pickContext(tester, 'General / preventive');

      expect(controller.build(activityTypeTreatment), {
        'treatment_context': 'general_preventive',
      });

      await pickContext(tester, 'Specific disease/condition');

      expect(controller.disease, isNull);
      expect(find.text('Varroosis'), findsNothing);
    });

    testWidgets('a stored stale disease is dropped on load', (tester) async {
      const stale = {
        'treatment_context': 'general_preventive',
        'disease': 'Varroose',
      };
      final controller = await pumpTreatment(tester, stored: stale);

      expect(controller.build(activityTypeTreatment), {
        'treatment_context': 'general_preventive',
      });

      await pickContext(tester, 'Specific disease/condition');

      expect(find.text('Varroosis'), findsNothing);
    });
  });
}
