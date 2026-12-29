import 'dart:io';

import 'package:beekeepingit_client/core/widgets/actions_speed_dial.dart';
import 'package:beekeepingit_client/core/widgets/field_action_button.dart';
import 'package:beekeepingit_client/core/widgets/option_row.dart';
import 'package:beekeepingit_client/l10n/gen/app_localizations.dart';
import 'package:beekeepingit_client/theming/app_theme.dart';
import 'package:beekeepingit_client/theming/brand_tokens.dart';
import 'package:beekeepingit_client/theming/brand_widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import '../support/contrast.dart';

/// #1081 (FR-UX-1, FR-AX-1, D-18): one frame, two button styles, one selection
/// colour, and labels and controls that can be seen in the dark theme.
Future<void> _pump(WidgetTester tester, ThemeData theme, Widget child) =>
    tester.pumpWidget(
      MaterialApp(
        theme: theme,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(body: Center(child: child)),
      ),
    );

Color _fillBehind(WidgetTester tester, Finder finder) => tester
    .widget<Material>(
      find.ancestor(of: finder, matching: find.byType(Material)).first,
    )
    .color!;

Future<void> _pressBySemantics(WidgetTester tester, String label) async {
  // Exact: the text beside the button is not part of its name.
  final button = find.semantics.byLabel(label);
  expect(button, findsOne);
  tester.semantics.tap(button);
  await tester.pumpAndSettle();
}

void main() {
  final themes = {'light': AppTheme.light(), 'dark': AppTheme.dark()};

  test('the side rail is the bottom bar on its side', () {
    for (final theme in themes.values) {
      final rail = theme.navigationRailTheme;
      final bar = theme.navigationBarTheme;
      expect(rail.backgroundColor, BrandTokens.plum800);
      expect(rail.backgroundColor, bar.backgroundColor);
      expect(rail.indicatorColor, bar.indicatorColor);
      expect(rail.selectedIconTheme!.color, BrandTokens.honey);
      expect(rail.selectedLabelTextStyle!.color, BrandTokens.honey);
      expect(rail.unselectedIconTheme!.color, BrandTokens.darkOnSurfaceVariant);
      expect(
        rail.unselectedLabelTextStyle!.color,
        BrandTokens.darkOnSurfaceVariant,
      );
    }
  });

  for (final MapEntry(key: name, value: theme) in themes.entries) {
    group(name, () {
      final scheme = theme.colorScheme;
      final card = theme.cardTheme.color!;

      testWidgets('a selected chip is the selection colour, and reads', (
        tester,
      ) async {
        await _pump(
          tester,
          theme,
          BrandChip(label: 'Open', selected: true, onTap: () {}),
        );
        final fill = _fillBehind(tester, find.text('Open'));
        expect(fill, scheme.secondary);
        expect(
          contrastRatio(textColor(tester, find.text('Open')), fill),
          greaterThanOrEqualTo(4.5),
        );
        expect(contrastRatio(fill, card), greaterThanOrEqualTo(3));
      });

      testWidgets('a selected row icon is the accent, and is seen (#381)', (
        tester,
      ) async {
        await _pump(
          tester,
          theme,
          Column(
            children: [
              for (final mode in [
                OptionRowMode.singleSelect,
                OptionRowMode.multiSelect,
              ])
                OptionRow(
                  label: mode.name,
                  mode: mode,
                  selected: true,
                  onTap: () {},
                ),
            ],
          ),
        );
        for (final icon in tester.widgetList<Icon>(find.byType(Icon))) {
          expect(icon.color, scheme.tertiary);
          expect(contrastRatio(icon.color!, card), greaterThanOrEqualTo(3));
        }
      });

      testWidgets('a switch can be seen on and off', (tester) async {
        for (final on in [true, false]) {
          await _pump(tester, theme, Switch(value: on, onChanged: (_) {}));
          await tester.pumpAndSettle();
          final style = theme.switchTheme;
          final states = {if (on) WidgetState.selected};
          if (on) {
            expect(style.trackColor!.resolve(states), scheme.secondary);
            expect(style.thumbColor!.resolve(states), scheme.onSecondary);
          } else {
            // The default: the outline and the thumb on the off track.
            expect(
              contrastRatio(scheme.outline, scheme.surfaceContainerHighest),
              greaterThanOrEqualTo(3),
            );
          }
        }
      });

      testWidgets('a segmented button selects in the selection colour', (
        tester,
      ) async {
        await _pump(
          tester,
          theme,
          SegmentedButton<int>(
            segments: const [
              ButtonSegment(value: 1, label: Text('one')),
              ButtonSegment(value: 2, label: Text('two')),
            ],
            selected: const {1},
            onSelectionChanged: (_) {},
          ),
        );
        final fill = _fillBehind(tester, find.text('one'));
        expect(fill, scheme.secondary);
        expect(textColor(tester, find.text('one')), scheme.onSecondary);
      });

      testWidgets('a picked date is the selection colour', (tester) async {
        final picker = theme.datePickerTheme;
        const selected = {WidgetState.selected};
        for (final (ground, text) in [
          (picker.dayBackgroundColor, picker.dayForegroundColor),
          (picker.todayBackgroundColor, picker.todayForegroundColor),
          (picker.yearBackgroundColor, picker.yearForegroundColor),
        ]) {
          expect(ground!.resolve(selected), scheme.secondary);
          expect(text!.resolve(selected), scheme.onSecondary);
          // Otherwise Material's own.
          expect(ground.resolve({}), isNull);
          expect(text.resolve({}), isNull);
        }
      });

      test('the days inside a picked range can be read', () {
        expect(
          contrastRatio(
            scheme.onSurface,
            theme.datePickerTheme.rangeSelectionBackgroundColor!,
          ),
          greaterThanOrEqualTo(4.5),
        );
      });

      test('a field can be seen in a dialog', () {
        expect(
          contrastRatio(
            scheme.outline,
            theme.dialogTheme.backgroundColor ?? scheme.surfaceContainerHigh,
          ),
          greaterThanOrEqualTo(3),
        );
      });

      testWidgets('a row arrow can be seen on its card', (tester) async {
        await _pump(tester, theme, BrandRowCard(title: 'Row', onTap: () {}));
        final arrow = tester.widget<Icon>(find.byIcon(Icons.chevron_right));
        // Light keeps the prototype's quiet arrow.
        if (theme.brightness == Brightness.dark) {
          expect(contrastRatio(arrow.color!, card), greaterThanOrEqualTo(3));
        }
      });

      testWidgets('a tile and a badge have an edge on a dark card', (
        tester,
      ) async {
        await _pump(
          tester,
          theme,
          Builder(
            builder: (context) => Column(
              children: [
                const LeadingIconTile(
                  icon: Icons.circle,
                  color: BrandTokens.gold,
                  tint: BrandTokens.sand,
                ),
                Container(
                  key: const Key('badge'),
                  decoration: badgeDecoration(context, scheme.primaryContainer),
                  child: const Text('3'),
                ),
              ],
            ),
          ),
        );
        for (final finder in [
          find.descendant(
            of: find.byType(LeadingIconTile),
            matching: find.byType(Container),
          ),
          find.byKey(const Key('badge')),
        ]) {
          final border =
              (tester.widget<Container>(finder).decoration! as BoxDecoration)
                      .border
                  as Border?;
          if (theme.brightness == Brightness.light) {
            expect(border, isNull);
          } else {
            expect(
              contrastRatio(border!.top.color, card),
              greaterThanOrEqualTo(3),
            );
          }
        }
      });

      testWidgets('the speed dial options look like secondary buttons', (
        tester,
      ) async {
        await _pump(
          tester,
          theme,
          ActionsSpeedDial(
            actions: [
              for (final label in ['one', 'two'])
                SpeedDialAction(
                  key: Key(label),
                  label: label,
                  icon: Icons.add,
                  onPressed: () {},
                ),
            ],
          ),
        );
        await tester.tap(find.byKey(const Key('actions-speed-dial-toggle')));
        await tester.pumpAndSettle();
        final option = tester.widget<FloatingActionButton>(
          find.byKey(const Key('one')),
        );
        final outlined = theme.outlinedButtonTheme.style!;
        expect(option.backgroundColor, card);
        expect(option.foregroundColor, outlined.foregroundColor!.resolve({}));
        expect(
          (option.shape! as OutlinedBorder).side,
          outlined.side!.resolve({}),
        );
      });
    });
  }

  testWidgets('a compact empty state takes an action', (tester) async {
    await _pump(
      tester,
      AppTheme.light(),
      EmptyState(
        compact: true,
        icon: Icons.hive_outlined,
        message: 'Nothing',
        action: SecondaryActionButton(label: 'Add', onPressed: () {}),
      ),
    );
    expect(find.text('Add'), findsOneWidget);
  });

  // Otherwise the texts around a button become its name, and a screen reader
  // cannot press it.
  testWidgets('a button is a screen-reader node of its own, and can be '
      'pressed', (tester) async {
    final handle = tester.ensureSemantics();
    var pressed = 0;
    await _pump(
      tester,
      AppTheme.light(),
      Card(
        child: Column(
          children: [
            const Text('PT-111'),
            PrimaryActionButton(label: 'Save', onPressed: () => pressed++),
          ],
        ),
      ),
    );
    await _pressBySemantics(tester, 'Save');
    expect(pressed, 1);

    await _pump(
      tester,
      AppTheme.light(),
      Card(
        child: Column(
          children: [
            const Text('PT-111'),
            SecondaryActionButton(label: 'Record', onPressed: () => pressed++),
          ],
        ),
      ),
    );
    await _pressBySemantics(tester, 'Record');
    expect(pressed, 2);
    handle.dispose();
  });

  test('only the two button styles of the brand are used', () {
    final filled = RegExp(r'\bFilledButton(\.(tonal|tonalIcon|icon))?\(');
    final found = [
      for (final file in Directory(
        'lib',
      ).listSync(recursive: true).whereType<File>())
        if (file.path.endsWith('.dart') &&
            !file.path.endsWith('field_action_button.dart') &&
            filled.hasMatch(file.readAsStringSync()))
          file.path,
    ];
    expect(found, isEmpty);
  });
}
