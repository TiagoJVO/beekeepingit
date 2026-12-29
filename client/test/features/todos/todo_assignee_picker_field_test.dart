import 'package:beekeepingit_client/core/api/api_client.dart';
import 'package:beekeepingit_client/core/l10n/supported_locales.dart';
import 'package:beekeepingit_client/features/members/members_repository.dart';
import 'package:beekeepingit_client/features/todos/todo_assignee_picker_field.dart';
import 'package:beekeepingit_client/l10n/gen/app_localizations.dart';
import 'package:beekeepingit_client/theming/app_theme.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

const _roster = {'m1': 'Maria Silva', 'm2': 'Joao Costa'};

/// A small stateful host so the picker's own `onChanged` callback genuinely
/// drives its `selectedAssigneeId` prop back in, exactly as the real form
/// (todo_form_screen.dart) does — mirrors
/// todo_apiary_picker_field_test.dart's own `_Harness`.
class _Harness extends StatefulWidget {
  const _Harness({
    required this.initial,
    required this.onChanged,
    this.memberNames = _roster,
  });

  final String? initial;
  final ValueChanged<String?> onChanged;
  final Map<String, String> memberNames;

  @override
  State<_Harness> createState() => _HarnessState();
}

class _HarnessState extends State<_Harness> {
  String? _selected;

  @override
  void initState() {
    super.initState();
    _selected = widget.initial;
  }

  @override
  Widget build(BuildContext context) {
    return ProviderScope(
      overrides: [
        memberNamesProvider.overrideWith((ref) async => widget.memberNames),
      ],
      child: MaterialApp(
        theme: AppTheme.light(),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: kSupportedLocales,
        home: Scaffold(
          body: TodoAssigneePickerField(
            selectedAssigneeId: _selected,
            onChanged: (v) {
              widget.onChanged(v);
              setState(() => _selected = v);
            },
          ),
        ),
      ),
    );
  }
}

Icon _trailingIcon(WidgetTester tester, Key key) => tester.widget<Icon>(
  find.descendant(of: find.byKey(key), matching: find.byType(Icon)),
);

void main() {
  // #1077: offline, the roster is not empty, it could not be read.
  testWidgets('a roster that fails to load says so and keeps the list', (
    tester,
  ) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          memberNamesProvider.overrideWith(
            (ref) async => throw const ApiNetworkException('x'),
          ),
        ],
        child: MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: kSupportedLocales,
          home: Scaffold(
            body: TodoAssigneePickerField(
              selectedAssigneeId: null,
              onChanged: (_) {},
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Could not load the list of members.'), findsOneWidget);
    expect(find.byKey(const Key('todo-assignee-option-none')), findsOneWidget);
    expect(find.byKey(const Key('todo-assignee-empty')), findsNothing);
  });

  group('TodoAssigneePickerField (#293, FR-TD-1)', () {
    testWidgets('lists every org member as a selectable row', (tester) async {
      await tester.pumpWidget(_Harness(initial: null, onChanged: (_) {}));
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('todo-assignee-option-m1')), findsOneWidget);
      expect(find.byKey(const Key('todo-assignee-option-m2')), findsOneWidget);
      expect(find.text('Maria Silva'), findsOneWidget);
      expect(find.text('Joao Costa'), findsOneWidget);
    });

    testWidgets(
      'the "Unassigned" clear row is always shown and starts selected when '
      'there is no current assignee',
      (tester) async {
        await tester.pumpWidget(_Harness(initial: null, onChanged: (_) {}));
        await tester.pumpAndSettle();

        expect(
          find.byKey(const Key('todo-assignee-option-none')),
          findsOneWidget,
        );
        expect(find.text('Unassigned'), findsOneWidget);
        expect(
          _trailingIcon(tester, const Key('todo-assignee-option-none')).icon,
          Icons.radio_button_checked,
        );
      },
    );

    testWidgets(
      'tapping a different member REPLACES the prior selection (single-'
      'select, not additive)',
      (tester) async {
        final changes = <String?>[];
        await tester.pumpWidget(
          _Harness(initial: 'm1', onChanged: changes.add),
        );
        await tester.pumpAndSettle();

        expect(
          _trailingIcon(tester, const Key('todo-assignee-option-m1')).icon,
          Icons.radio_button_checked,
        );

        await tester.tap(find.byKey(const Key('todo-assignee-option-m2')));
        await tester.pumpAndSettle();

        expect(changes, ['m2']);
        expect(
          _trailingIcon(tester, const Key('todo-assignee-option-m2')).icon,
          Icons.radio_button_checked,
        );
        expect(
          _trailingIcon(tester, const Key('todo-assignee-option-m1')).icon,
          Icons.radio_button_unchecked,
        );
      },
    );

    testWidgets('tapping "Unassigned" clears an existing assignee', (
      tester,
    ) async {
      final changes = <String?>[];
      await tester.pumpWidget(_Harness(initial: 'm1', onChanged: changes.add));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('todo-assignee-option-none')));
      await tester.pumpAndSettle();

      expect(changes, [null]);
    });

    testWidgets(
      'the selected row icon uses the accent (tertiary) color, not the '
      'muted secondary color that reads as disabled (#381)',
      (tester) async {
        await tester.pumpWidget(_Harness(initial: 'm1', onChanged: (_) {}));
        await tester.pumpAndSettle();

        final scheme = AppTheme.light().colorScheme;
        final selectedIcon = _trailingIcon(
          tester,
          const Key('todo-assignee-option-m1'),
        );
        expect(selectedIcon.color, scheme.tertiary);
        expect(selectedIcon.color, isNot(scheme.secondary));
      },
    );

    testWidgets(
      'an empty roster (offline / org not loaded yet) still shows the '
      'Unassigned clear row plus a "none available" message',
      (tester) async {
        await tester.pumpWidget(
          _Harness(initial: null, onChanged: (_) {}, memberNames: const {}),
        );
        await tester.pumpAndSettle();

        expect(
          find.byKey(const Key('todo-assignee-option-none')),
          findsOneWidget,
        );
        expect(find.byKey(const Key('todo-assignee-empty')), findsOneWidget);
      },
    );

    testWidgets(
      'offline: clearing an already-assigned todo still works even though '
      'the roster is empty (only the assignee\'s own fallback row and the '
      'Unassigned row render)',
      (tester) async {
        final changes = <String?>[];
        await tester.pumpWidget(
          _Harness(
            initial: 'm1',
            onChanged: changes.add,
            memberNames: const {},
          ),
        );
        await tester.pumpAndSettle();

        // No "none available" message: the currently-assigned id still gets
        // its own (fallback-labeled) row rather than an empty list.
        expect(find.byKey(const Key('todo-assignee-empty')), findsNothing);
        expect(
          find.byKey(const Key('todo-assignee-option-m1')),
          findsOneWidget,
        );

        await tester.tap(find.byKey(const Key('todo-assignee-option-none')));
        await tester.pumpAndSettle();

        expect(changes, [null]);
      },
    );

    testWidgets(
      'a currently-selected assignee id not (yet) in the roster renders its '
      'own short-id fallback row instead of a blank/missing selection',
      (tester) async {
        await tester.pumpWidget(
          _Harness(
            initial: 'abcdefgh12345678',
            onChanged: (_) {},
            memberNames: const {},
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('Member 12345678'), findsOneWidget);
        expect(
          _trailingIcon(
            tester,
            const Key('todo-assignee-option-abcdefgh12345678'),
          ).icon,
          Icons.radio_button_checked,
        );
      },
    );
  });

  // The picker is the ONE place the roster map's values are rendered
  // directly rather than through `todoAssigneeLabel`, so it needs the same
  // `sanitizedMemberName` filter every other render site applies — and its
  // own coverage for it (#582, NFR-SEC-1). A display name is authored outside
  // this app: seeded from the IdP claim (#572), then rewritable by the
  // account's owner through `PATCH /v1/profile`, which today only trims and
  // length-bounds it.
  group('a hostile roster name is sanitized before it becomes a row', () {
    testWidgets('a bidi override and a zero-width space are dropped', (
      tester,
    ) async {
      await tester.pumpWidget(
        _Harness(
          initial: null,
          onChanged: (_) {},
          // U+202E RIGHT-TO-LEFT OVERRIDE, U+200B ZERO WIDTH SPACE — written
          // as escapes on purpose: a literal here would be invisible in every
          // diff and code review of this file.
          memberNames: const {'m1': 'Ana\u202ESilva', 'm2': 'Jo\u200Bao'},
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('AnaSilva'), findsOneWidget);
      expect(find.text('Joao'), findsOneWidget);
      expect(find.text('Ana\u202ESilva'), findsNothing);
      expect(find.text('Jo\u200Bao'), findsNothing);
    });

    testWidgets('an embedded newline cannot paint a second line', (
      tester,
    ) async {
      await tester.pumpWidget(
        _Harness(
          initial: null,
          onChanged: (_) {},
          memberNames: const {'m1': 'Ana Silva\nAdmin'},
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Ana Silva Admin'), findsOneWidget);
    });

    testWidgets(
      'a name left with nothing readable takes the short-id label rather '
      'than vanishing from the picker and becoming unassignable',
      (tester) async {
        final changes = <String?>[];
        await tester.pumpWidget(
          _Harness(
            initial: null,
            onChanged: changes.add,
            memberNames: const {'abcdefgh12345678': '\u200B\u202E  '},
          ),
        );
        await tester.pumpAndSettle();

        final row = find.byKey(
          const Key('todo-assignee-option-abcdefgh12345678'),
        );
        expect(row, findsOneWidget);
        expect(find.text('Member 12345678'), findsOneWidget);
        expect(find.byKey(const Key('todo-assignee-empty')), findsNothing);

        // Still selectable — the whole point of labelling it rather than
        // dropping it from the list.
        await tester.tap(row);
        await tester.pumpAndSettle();
        expect(changes, ['abcdefgh12345678']);
      },
    );
  });
}
