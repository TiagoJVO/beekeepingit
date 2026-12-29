import 'dart:async';

import 'package:beekeepingit_client/core/l10n/locale_formatting.dart';
import 'package:beekeepingit_client/core/l10n/supported_locales.dart';
import 'package:beekeepingit_client/features/apiaries/apiaries_repository.dart';
import 'package:beekeepingit_client/features/organization/organization_repository.dart';
import 'package:beekeepingit_client/features/stock_declarations/stock_declarations_repository.dart';
import 'package:beekeepingit_client/features/stock_declarations/stock_declarations_screen.dart';
import 'package:beekeepingit_client/l10n/gen/app_localizations.dart';
import 'package:beekeepingit_client/theming/brand_widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import '../../support/a11y_matchers.dart';
import '../../support/bottom_chrome.dart';

/// FR-AP-10 (#298): the stock-declaration log screen.
///
/// The screen is mounted directly rather than through the app shell — it is a
/// leaf screen reached from Account, with no routing behaviour of its own worth
/// re-testing here, and mounting it directly keeps these tests hermetic (no
/// PowerSync, no router, no auth chain).
class _FakeOrganizationController extends OrganizationController {
  _FakeOrganizationController({
    this.registrationNumber = '',
    this.role = 'admin',
  });

  final String registrationNumber;
  final String role;

  @override
  Future<Organization?> build() async => Organization(
    id: 'org-1',
    name: 'Apiários do Montargil',
    address: '',
    registrationNumber: registrationNumber,
    createdBy: 'user-1',
    role: role,
    createdAt: DateTime.utc(2026, 1, 1),
    updatedAt: DateTime.utc(2026, 1, 1),
  );
}

Widget _buildScreen({
  String orgRegistrationNumber = '',
  String role = 'admin',
  List<Apiary> apiaries = const [],
  List<StockDeclaration> declarations = const [],
}) {
  return ProviderScope(
    overrides: [
      organizationProvider.overrideWith(
        () => _FakeOrganizationController(
          registrationNumber: orgRegistrationNumber,
          role: role,
        ),
      ),
      apiariesStreamProvider.overrideWith((ref) => Stream.value(apiaries)),
      stockDeclarationsStreamProvider.overrideWith(
        (ref) => Stream.value(declarations),
      ),
    ],
    child: const MaterialApp(
      localizationsDelegates: [
        AppLocalizations.delegate,
        ...GlobalMaterialLocalizations.delegates,
      ],
      supportedLocales: kSupportedLocales,
      home: StockDeclarationsScreen(),
    ),
  );
}

void main() {
  _recordFlowTests();

  testWidgets('Try again shows that it is loading again (#1077)', (
    tester,
  ) async {
    var reads = 0;
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          organizationProvider.overrideWith(
            () => _FakeOrganizationController(
              registrationNumber: '',
              role: 'admin',
            ),
          ),
          apiariesStreamProvider.overrideWith((ref) => Stream.value(const [])),
          stockDeclarationsStreamProvider.overrideWith(
            (ref) => reads++ == 0
                ? Stream<List<StockDeclaration>>.error(StateError('boom'))
                : StreamController<List<StockDeclaration>>().stream,
          ),
        ],
        child: const MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: kSupportedLocales,
          home: StockDeclarationsScreen(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('load-error-retry')));
    await tester.pump();
    await tester.pump();

    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    expect(find.text('Could not load the declarations.'), findsNothing);
  });

  // #1077: a failed load must not say nothing was ever declared.
  testWidgets('a failed load says so, not that there are none', (tester) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          organizationProvider.overrideWith(
            () => _FakeOrganizationController(
              registrationNumber: '',
              role: 'admin',
            ),
          ),
          apiariesStreamProvider.overrideWith((ref) => Stream.value(const [])),
          stockDeclarationsStreamProvider.overrideWith(
            (ref) => Stream<List<StockDeclaration>>.error(StateError('boom')),
          ),
        ],
        child: const MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: kSupportedLocales,
          home: StockDeclarationsScreen(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Could not load the declarations.'), findsOneWidget);
    expect(find.text('No declarations recorded yet.'), findsNothing);
    expect(find.textContaining('boom'), findsNothing);
  });

  testWidgets(
    "states up front that nothing is filed on the beekeeper's behalf — "
    'everything here is advisory (D-19 §7)',
    (tester) async {
      await tester.pumpWidget(_buildScreen());
      await tester.pumpAndSettle();

      expect(
        find.textContaining('never files anything for you'),
        findsOneWidget,
      );
    },
  );

  testWidgets(
    'holds the declaration log ONLY — the organization registration number is '
    'edited on its own screen, not here',
    (tester) async {
      await tester.pumpWidget(_buildScreen(orgRegistrationNumber: 'PT-123456'));
      await tester.pumpAndSettle();

      expect(find.byType(TextField), findsNothing);
      expect(find.byType(TextFormField), findsNothing);
    },
  );

  testWidgets(
    'groups declarations per registration number, so an organization covering '
    'several beekeepers files separately',
    (tester) async {
      await tester.pumpWidget(
        _buildScreen(
          orgRegistrationNumber: 'PT-111',
          apiaries: const [
            Apiary(id: 'a1', name: 'Serra Norte', hiveCount: 10),
            Apiary(
              id: 'a2',
              name: 'Monte Alto',
              hiveCount: 20,
              registrationNumber: 'PT-222',
            ),
          ],
        ),
      );
      await tester.pumpAndSettle();

      expect(
        find.byKey(const Key('stock-declarations-group-PT-111')),
        findsOneWidget,
      );
      expect(
        find.byKey(const Key('stock-declarations-group-PT-222')),
        findsOneWidget,
      );
    },
  );

  testWidgets(
    "a group's current hive count is the live total of its apiaries, shown "
    'alongside the declaration log so the two are visibly distinct '
    '(FR-AP-7 vs FR-AP-10)',
    (tester) async {
      await tester.pumpWidget(
        _buildScreen(
          orgRegistrationNumber: 'PT-111',
          apiaries: const [
            Apiary(id: 'a1', name: 'Serra Norte', hiveCount: 10),
            Apiary(id: 'a2', name: 'Monte Alto', hiveCount: 7),
          ],
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Current hive count: 17'), findsOneWidget);
    },
  );

  testWidgets(
    'lists a recorded declaration with its date, declared total and apiary '
    'count',
    (tester) async {
      await tester.pumpWidget(
        _buildScreen(
          orgRegistrationNumber: 'PT-111',
          declarations: [
            StockDeclaration(
              id: 'd1',
              registrationNumber: 'PT-111',
              declaredOn: DateTime(2026, 9, 12),
              totalHiveCount: 30,
              breakdown: const [
                StockDeclarationApiary(
                  apiaryId: 'a1',
                  name: 'Serra Norte',
                  hiveCount: 18,
                ),
                StockDeclarationApiary(
                  apiaryId: 'a2',
                  name: 'Monte Alto',
                  hiveCount: 12,
                ),
              ],
            ),
          ],
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('stock-declaration-d1')), findsOneWidget);
      // Localized via LocaleFormatting (DateFormat.yMMMd), not the raw stored
      // YYYY-MM-DD — the regression this assertion exists to catch.
      expect(find.text('12 Sept 2026 — 30 hives'), findsOneWidget);
      expect(find.text('2 apiaries'), findsOneWidget);
    },
  );

  // With one declaration the card must not turn into that row's button (#643,
  // FR-AX-1): the number and the record action stay apart from it.
  testWidgets('a single declaration row is a screen-reader node of its own', (
    tester,
  ) async {
    final handle = tester.ensureSemantics();
    await tester.pumpWidget(
      _buildScreen(
        orgRegistrationNumber: 'PT-111',
        declarations: [
          StockDeclaration(
            id: 'd1',
            registrationNumber: 'PT-111',
            declaredOn: DateTime(2026, 9, 12),
            totalHiveCount: 30,
          ),
        ],
      ),
    );
    await tester.pumpAndSettle();

    final row = tester.getSemantics(
      find.byKey(const Key('stock-declaration-d1')),
    );
    expect(row.label, contains('30 hives'));
    expect(row.label, isNot(contains('PT-111')));
    expect(row.label, isNot(contains('Current hive count')));
    handle.dispose();
  });

  testWidgets('offers a per-row delete so a mis-entered declaration can be '
      'removed', (tester) async {
    await tester.pumpWidget(
      _buildScreen(
        orgRegistrationNumber: 'PT-111',
        declarations: [
          StockDeclaration(
            id: 'd1',
            registrationNumber: 'PT-111',
            declaredOn: DateTime(2026, 9, 12),
            totalHiveCount: 30,
          ),
        ],
      ),
    );
    await tester.pumpAndSettle();

    expect(
      find.byKey(const Key('stock-declaration-delete-d1')),
      findsOneWidget,
    );
  });

  testWidgets('with no apiary, says to add one and offers it (#1081)', (
    tester,
  ) async {
    await tester.pumpWidget(_buildScreen());
    await tester.pumpAndSettle();

    expect(
      find.text('Add an apiary, so that you can record a declaration.'),
      findsOneWidget,
    );
    expect(
      find.byKey(const Key('stock-declarations-add-apiary-button')),
      findsOneWidget,
    );
  });

  testWidgets('shows the empty state when nothing has been declared yet', (
    tester,
  ) async {
    await tester.pumpWidget(
      _buildScreen(
        orgRegistrationNumber: 'PT-111',
        apiaries: const [Apiary(id: 'a1', name: 'Serra Norte', hiveCount: 3)],
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('No declarations recorded yet.'), findsOneWidget);
  });

  testWidgets('a non-admin can record declarations — only EDITING the '
      "organization's number is admin-only, and that lives elsewhere", (
    tester,
  ) async {
    await tester.pumpWidget(
      _buildScreen(
        orgRegistrationNumber: 'PT-111',
        role: 'user',
        apiaries: const [Apiary(id: 'a1', name: 'Serra Norte', hiveCount: 3)],
      ),
    );
    await tester.pumpAndSettle();

    expect(
      find.byKey(const Key('stock-declarations-record-PT-111')),
      findsOneWidget,
    );
  });

  // #639 (FR-AP-10, FR-UX-2, FR-AX-1): this route is declared OUTSIDE the app
  // shell, so it carries neither the shell's bottom navigation nor its back
  // action — and its own AppBar had no `leading`. The screen was a hard dead
  // end: once here, the only way out was the browser/OS back gesture.
  //
  // Mirrors the same guard the members and account screens already carry
  // (`members-back-button`, `account-back-button`). Where it LANDS is pinned
  // by the live-router sweep in test/routing/pushed_screen_exit_test.dart;
  // this harness has no GoRouter, so it only pins presence + a11y label.
  group('the app bar offers a way back (#639, FR-UX-2)', () {
    testWidgets('the app bar has a back button', (tester) async {
      await tester.pumpWidget(_buildScreen(orgRegistrationNumber: 'PT-111'));
      await tester.pumpAndSettle();

      expect(
        find.byKey(const Key('stock-declarations-back-button')),
        findsOneWidget,
      );
    });

    testWidgets('the back button has a tooltip/semantic label', (tester) async {
      await tester.pumpWidget(_buildScreen(orgRegistrationNumber: 'PT-111'));
      await tester.pumpAndSettle();

      final button = tester.widget<IconButton>(
        find.byKey(const Key('stock-declarations-back-button')),
      );
      expect(button.tooltip, isNotNull);
      expect(button.tooltip, isNotEmpty);
    });
  });
}

/// The record flow (#298): recording asks for the declaration date and an
/// optional note rather than writing silently at `DateTime.now()`.
void _recordFlowTests() {
  group('record-declaration dialog (FR-AP-10, #298)', () {
    testWidgets('the record action opens a dialog rather than writing '
        'immediately — a regulatory record should not appear from one '
        'unconfirmed tap', (tester) async {
      await tester.pumpWidget(
        _buildScreen(
          orgRegistrationNumber: 'PT-111',
          apiaries: const [
            Apiary(id: 'a1', name: 'Serra Norte', hiveCount: 12),
          ],
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(
        find.byKey(const Key('stock-declarations-record-PT-111')),
      );
      await tester.pumpAndSettle();

      expect(find.text('Record declaration'), findsWidgets);
      expect(
        find.byKey(const Key('stock-declaration-date-field')),
        findsOneWidget,
      );
      expect(
        find.byKey(const Key('stock-declaration-notes-field')),
        findsOneWidget,
      );
      // The declared total is shown, pre-filled from the live counters.
      expect(find.text('12 hives'), findsOneWidget);
    });

    testWidgets('the date defaults to today, rendered localized', (
      tester,
    ) async {
      await tester.pumpWidget(
        _buildScreen(
          orgRegistrationNumber: 'PT-111',
          apiaries: const [
            Apiary(id: 'a1', name: 'Serra Norte', hiveCount: 12),
          ],
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const Key('stock-declarations-record-PT-111')),
      );
      await tester.pumpAndSettle();

      final today = DateTime.now();
      final expected = const LocaleFormatting.forLocale('en_GB').date(today);
      expect(find.text(expected), findsOneWidget);
    });

    // #629 (FR-UX-1, FR-AX-1): the record dialog is a form like any other —
    // both its fields floated their labels while the screens around it wear
    // theirs above.
    group('one field-label pattern (#629, FR-UX-1)', () {
      Future<void> openDialog(WidgetTester tester) async {
        await tester.pumpWidget(
          _buildScreen(
            orgRegistrationNumber: 'PT-111',
            apiaries: const [
              Apiary(id: 'a1', name: 'Serra Norte', hiveCount: 12),
            ],
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const Key('stock-declarations-record-PT-111')),
        );
        await tester.pumpAndSettle();
      }

      testWidgets('neither field paints a floating Material label', (
        tester,
      ) async {
        await openDialog(tester);

        expectNoFloatingFieldLabels(tester, find.byType(AlertDialog));
      });

      testWidgets('every label sits above its field, via LabeledField', (
        tester,
      ) async {
        await openDialog(tester);

        for (final label in const ['Declaration date', 'Note (optional)']) {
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

      testWidgets(
        'both fields stay reachable on a short phone at a large OS text '
        'scale — a label above each field costs the dialog two more lines, '
        'and its body has a hard height budget (FR-AX-1, D-18)',
        (tester) async {
          tester.view.physicalSize = const Size(360, 640);
          tester.view.devicePixelRatio = 1.0;
          addTearDown(tester.view.resetPhysicalSize);
          addTearDown(tester.view.resetDevicePixelRatio);

          await tester.pumpWidget(
            MediaQuery(
              data: const MediaQueryData(textScaler: TextScaler.linear(1.5)),
              child: _buildScreen(
                orgRegistrationNumber: 'PT-111',
                apiaries: const [
                  Apiary(id: 'a1', name: 'Serra Norte', hiveCount: 12),
                ],
              ),
            ),
          );
          await tester.pumpAndSettle();
          await tester.tap(
            find.byKey(const Key('stock-declarations-record-PT-111')),
          );
          await tester.pumpAndSettle();

          // A RenderFlex overflow here is not cosmetic: the clipped part is
          // the Note field, and clipped content cannot be tapped.
          expect(tester.takeException(), isNull);
          expect(
            find.byKey(const Key('stock-declaration-notes-field')),
            findsOneWidget,
          );
        },
      );

      testWidgets(
        'the fields keep the accessible name their floating labels used to '
        'give them (FR-AX-1)',
        (tester) async {
          final handle = tester.ensureSemantics();
          await openDialog(tester);

          expectFieldAccessibleName(
            tester,
            const Key('stock-declaration-date-field'),
            'Declaration date',
          );
          expectFieldAccessibleName(
            tester,
            const Key('stock-declaration-notes-field'),
            'Note (optional)',
          );
          handle.dispose();
        },
      );
    });

    testWidgets('cancelling writes nothing', (tester) async {
      await tester.pumpWidget(
        _buildScreen(
          orgRegistrationNumber: 'PT-111',
          apiaries: const [
            Apiary(id: 'a1', name: 'Serra Norte', hiveCount: 12),
          ],
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const Key('stock-declarations-record-PT-111')),
      );
      await tester.pumpAndSettle();

      await tester.tap(
        find.byKey(const Key('stock-declaration-record-cancel')),
      );
      await tester.pumpAndSettle();

      // Still the empty state — the stream override never changes, so the only
      // observable effect of a write would be the snackbar, which must not appear.
      expect(find.text('Declaration recorded.'), findsNothing);
    });

    testWidgets("the dialog's actions meet the 44x44 gloves-friendly minimum "
        '(D-18)', (tester) async {
      await tester.pumpWidget(
        _buildScreen(
          orgRegistrationNumber: 'PT-111',
          apiaries: const [
            Apiary(id: 'a1', name: 'Serra Norte', hiveCount: 12),
          ],
        ),
      );
      await tester.pumpAndSettle();

      // The group's own record action first.
      final record = tester.getSize(
        find.byKey(const Key('stock-declarations-record-PT-111')),
      );
      expect(record.height, greaterThanOrEqualTo(44));

      await tester.tap(
        find.byKey(const Key('stock-declarations-record-PT-111')),
      );
      await tester.pumpAndSettle();

      for (final key in const [
        Key('stock-declaration-record-cancel'),
        Key('stock-declaration-record-confirm'),
        Key('stock-declaration-date-field'),
      ]) {
        final size = tester.getSize(find.byKey(key));
        expect(
          size.height,
          greaterThanOrEqualTo(44),
          reason: '$key must clear the 44px minimum tap target (D-18)',
        );
      }
    });
  });

  group('the note limit counts characters (#1030)', () {
    Future<void> openDialog(WidgetTester tester) async {
      await tester.pumpWidget(
        _buildScreen(
          orgRegistrationNumber: 'PT-111',
          apiaries: const [
            Apiary(id: 'a1', name: 'Serra Norte', hiveCount: 12),
          ],
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const Key('stock-declarations-record-PT-111')),
      );
      await tester.pumpAndSettle();
    }

    testWidgets('one over is not recorded and says why', (tester) async {
      await openDialog(tester);
      // Set directly: typing is already stopped at the limit.
      tester
              .widget<EditableText>(
                find.descendant(
                  of: find.byKey(const Key('stock-declaration-notes-field')),
                  matching: find.byType(EditableText),
                ),
              )
              .controller
              .text =
          '🐝' * 2001;
      await tester.tap(
        find.byKey(const Key('stock-declaration-record-confirm')),
      );
      await tester.pumpAndSettle();

      expect(
        find.byKey(const Key('stock-declaration-notes-field')),
        findsOneWidget,
      );
      expect(find.text('This text is too long.'), findsOneWidget);
    });

    testWidgets('exactly the limit closes the dialog', (tester) async {
      await openDialog(tester);
      await tester.enterText(
        find.byKey(const Key('stock-declaration-notes-field')),
        '🐝' * 2000,
      );
      await tester.tap(
        find.byKey(const Key('stock-declaration-record-confirm')),
      );
      await tester.pumpAndSettle();

      expect(
        find.byKey(const Key('stock-declaration-notes-field')),
        findsNothing,
      );
    });
  });

  // #773 (FR-UX-2, FR-AX-1): the log is a plain `ListView` that reserved
  // nothing at the bottom, so the "Declaration recorded." toast this screen
  // raises landed on the last registration-number card — the very block it
  // was confirming a save to. Outside the shell (no bottom navigation, no
  // FAB), so the band it needs is the toast's own height.
  group('the bottom chrome band (#773, FR-UX-2)', () {
    for (final textScale in [1.0, 2.0]) {
      testWidgets(
        'a toast does not cover the last registration-number card, at '
        '${textScale}x text',
        (tester) async {
          useFieldPhone(tester, textScale: textScale);
          await tester.pumpWidget(
            _buildScreen(
              apiaries: const [
                Apiary(
                  id: 'a1',
                  name: 'Serra Norte',
                  hiveCount: 10,
                  registrationNumber: 'PT-111',
                ),
                Apiary(
                  id: 'a2',
                  name: 'Monte Alto',
                  hiveCount: 20,
                  registrationNumber: 'PT-222',
                ),
                Apiary(
                  id: 'a3',
                  name: 'Vale Fundo',
                  hiveCount: 30,
                  registrationNumber: 'PT-333',
                ),
              ],
            ),
          );
          await tester.pumpAndSettle();

          await scrollToEnd(tester, find.byType(ListView));

          // `stockDeclarationSaved` — the copy this screen actually shows
          // once a declaration is recorded (app_en.arb).
          await showToast(tester, message: 'Declaration recorded.');

          expectToastClearsLastRow(
            tester,
            find.byKey(const Key('stock-declarations-group-PT-333')),
            reason:
                'the save toast must land in the band the log reserves, not '
                'on the declaration block it is reporting on',
          );
        },
      );
    }
  });
}
